#define _DARWIN_C_SOURCE

/* Process context and host services: program arguments, whole-file input,
 * child processes, environment, files and directories, executable path,
 * exit. See port.h for the module split. */

#include "port.h"
#include "thread.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <limits.h>
#include <sys/stat.h>
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include "os-win32.h"
#include <direct.h>
#include <io.h>
#ifndef F_OK
#define F_OK 0
#endif
#else
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif
extern char **environ;
#endif

static int g_argc_stored = 0;
static char **g_argv_stored = NULL;
static NplVal g_args_list = 2;
static NplVal g_command_line = 2;

void npl_port_init_internal(void);

void npl_io_init(void)
{
    g_args_list = npl_nil();
    g_command_line = npl_nil();
    npl_gc_root(&g_args_list);
    npl_gc_root(&g_command_line);
    npl_port_init_internal();
}


void npl_store_args(int argc, char **argv) {
#ifdef NPL_UNBUFFERED_STDOUT
    setvbuf(stdout, (char *)NULL, _IONBF, 0);
#endif
    g_argc_stored = argc;
    g_argv_stored = argv;
}

static NplVal argument_list(int first)
{
    NplVal acc = npl_nil();
    npl_gc_root(&acc);
    for (int i = g_argc_stored - 1; i >= first; i--) {
        NplVal s = npl_c_text_internal(g_argv_stored[i], strlen(g_argv_stored[i]));
        acc = npl_cons(s, acc);
    }
    npl_gc_unroot(&acc);
    return acc;
}

/* Arguments after the program name (argv[1..]); compiler/driver use. */
NplVal npl_program_arguments(void) {
    if (!npl_is_nil(g_args_list)) return g_args_list;
    g_args_list = argument_list(1);
    return g_args_list;
}

/* R7RS command-line: the command name followed by its arguments. A runner
 * such as npli replaces it with the script name and script arguments. */
NplVal npl_command_line(void) {
    if (npl_is_nil(g_command_line)) g_command_line = argument_list(0);
    return g_command_line;
}

NplVal npl_set_command_line(NplVal arguments) {
    g_command_line = arguments;
    return npl_nil();
}

NplVal npl_read_file(NplVal path) {
    char *buf = npl_c_string_internal(npl_require_bytes_internal(path, "read-file"));
#ifdef _WIN32
    FILE *fp = npl_win32_fopen(buf, "rb");
#else
    FILE *fp = fopen(buf, "rb");
#endif
    free(buf);
    if (!fp) npl_primitive_file_error("read-file", "cannot open file", path);
    /* fopen() accepts directories on Linux, where ftell() then reports a
     * bogus size.  Reject them before allocating a buffer: callers expect a
     * catchable file error on every platform. */
    struct stat info;
    if (fstat(fileno(fp), &info) != 0 || S_ISDIR(info.st_mode)) {
        fclose(fp);
        npl_primitive_file_error("read-file", "cannot read file", path);
    }
    fseek(fp, 0, SEEK_END);
    long size = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    if (size < 0) {
        fclose(fp);
        npl_primitive_file_error("read-file", "cannot read file", path);
    }
    char *data = (char *)malloc((size_t)size + 1);
    if (!data) {
        fclose(fp);
        npl_runtime_oom_internal();
    }
    size_t got = fread(data, 1, (size_t)size, fp);
    fclose(fp);
    if (got != (size_t)size) {
        free(data);
        npl_primitive_file_error("read-file", "short read", path);
    }
    data[got] = '\0';
    NplVal out = npl_c_text_internal(data, got);
    free(data);
    return out;
}

static const NplString *process_string(NplVal value, const char *who)
{
    if (!npl_is_ptr(value) || npl_header(value)->tag != BOX_STRING)
        npl_primitive_error(who, "expected a string", value);
    return (const NplString *)npl_header(value);
}

static size_t process_argument_count(NplVal arguments)
{
    size_t count = 0;
    while (!npl_is_nil(arguments)) {
        if (!npl_is_ptr(arguments) || npl_header(arguments)->tag != BOX_PAIR)
            npl_primitive_error("run-process", "expected a proper list",
                                arguments);
        (void)process_string(npl_car(arguments), "run-process");
        arguments = npl_cdr(arguments);
        count++;
    }
    if (count == 0)
        npl_primitive_error("run-process", "expected a program name",
                            npl_nil());
    return count;
}

/* A wall-clock deadline for programs this process spawns. It is exported as
 * NPL_TEST_DEADLINE_SECONDS in the child's environment and armed by the
 * child's own runtime init, so a hung test fails with a message in seconds
 * instead of stalling the whole job until the harness timeout. The runner
 * itself never arms it: it reads the variable at its own init, before this is
 * ever set. */
static int g_child_deadline_seconds = 0;

void npl_process_set_child_deadline(int seconds)
{
    g_child_deadline_seconds = (seconds > 0) ? seconds : 0;
}

static void child_deadline_export(void)
{
    if (g_child_deadline_seconds <= 0) return;
    char text[16];
    int length = snprintf(text, sizeof(text), "%d", g_child_deadline_seconds);
    if (length <= 0) return;
#ifdef _WIN32
    (void)SetEnvironmentVariableA("NPL_TEST_DEADLINE_SECONDS", text);
#else
    (void)setenv("NPL_TEST_DEADLINE_SECONDS", text, 1);
    /* setenv may have changed TZ if a caller reused this path; libc caches
     * the zone, so re-read it. Cheap, and only on a spawn. */
    tzset();
#endif
}

static void child_deadline_clear(void)
{
    if (g_child_deadline_seconds <= 0) return;
#ifdef _WIN32
    (void)SetEnvironmentVariableA("NPL_TEST_DEADLINE_SECONDS", NULL);
#else
    (void)unsetenv("NPL_TEST_DEADLINE_SECONDS");
    tzset();
#endif
}

NplVal npl_process_set_deadline_prim(NplVal seconds)
{
    if (!npl_is_fixnum(seconds) || npl_fixnum_value(seconds) < 0 ||
        npl_fixnum_value(seconds) > 3600)
        npl_primitive_error("child-process-deadline!",
                            "expected seconds between 0 and 3600", seconds);
    npl_process_set_child_deadline((int)npl_fixnum_value(seconds));
    return npl_unspecified();
}

#ifdef _WIN32
static NplVal run_process_win32(NplVal arguments, const char *who,
                                NplVal input_path, NplVal output_path,
                                NplVal error_path)
{
    size_t count = process_argument_count(arguments);
    char **argv = (char **)malloc((count + 1) * sizeof(char *));
    if (!argv) npl_runtime_oom_internal();
    NplVal rest = arguments;
    for (size_t index = 0; index < count; index++) {
        argv[index] = npl_c_string_internal(process_string(npl_car(rest), who));
        rest = npl_cdr(rest);
    }
    argv[count] = NULL;
    char *in_file = (input_path != npl_false())
        ? npl_c_string_internal(process_string(input_path, who)) : NULL;
    char *out_file = (output_path != npl_false())
        ? npl_c_string_internal(process_string(output_path, who)) : NULL;
    char *err_file = (error_path != npl_false())
        ? npl_c_string_internal(process_string(error_path, who)) : NULL;

    int exit_code = 1;
    child_deadline_export();
    int status = npl_win32_spawn_wait(argv, in_file, out_file, err_file,
                                      &exit_code);
    child_deadline_clear();
    for (size_t index = 0; index < count; index++) free(argv[index]);
    free(argv);
    free(in_file);
    free(out_file);
    free(err_file);
    if (status == -2)
        npl_primitive_file_error(who, "cannot configure process", arguments);
    if (status == -1) return npl_fixnum(127);
    if (status < 0)
        npl_primitive_error(who, "wait failed", arguments);
    return npl_fixnum(exit_code);
}

NplVal npl_process_run(NplVal arguments, NplVal output_path)
{
    return run_process_win32(arguments, "run-process",
                             npl_false(), output_path, npl_false());
}

NplVal npl_process_run_full(NplVal arguments, NplVal input_path,
                           NplVal output_path, NplVal error_path)
{
    return run_process_win32(arguments, "run-process*",
                             input_path, output_path, error_path);
}
#else
NplVal npl_process_run(NplVal arguments, NplVal output_path)
{
    size_t count = process_argument_count(arguments);
    char **argv = (char **)malloc((count + 1) * sizeof(char *));
    if (!argv) npl_runtime_oom_internal();
    NplVal rest = arguments;
    for (size_t index = 0; index < count; index++) {
        argv[index] = npl_c_string_internal(process_string(npl_car(rest), "run-process"));
        rest = npl_cdr(rest);
    }
    argv[count] = NULL;
    char *output_file = NULL;

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_t *actions_pointer = NULL;
    int action_status = 0;
    if (output_path != npl_false()) {
        output_file = npl_c_string_internal(process_string(output_path, "run-process"));
        action_status = posix_spawn_file_actions_init(&actions);
        if (action_status == 0) {
            action_status = posix_spawn_file_actions_addopen(
                &actions, STDOUT_FILENO, output_file,
                O_WRONLY | O_CREAT | O_TRUNC, 0666);
            actions_pointer = &actions;
        }
    }
    if (action_status != 0) {
        for (size_t index = 0; index < count; index++) free(argv[index]);
        free(argv);
        free(output_file);
        npl_primitive_file_error("run-process", "cannot configure output",
                                 output_path);
    }

    pid_t child = 0;
    child_deadline_export();
    int spawn_status = posix_spawnp(
        &child, argv[0], actions_pointer, NULL, argv, environ);
    child_deadline_clear();
    if (actions_pointer) posix_spawn_file_actions_destroy(actions_pointer);
    for (size_t index = 0; index < count; index++) free(argv[index]);
    free(argv);
    free(output_file);
    if (spawn_status != 0) return npl_fixnum(127);

    int status = 0;
    /* waitpid blocks with no poll site. Publish the safe context and park so
     * a concurrent collection scans this thread's stack (including the
     * argument list) instead of waiting forever. The raise happens after
     * block_end so a longjmp cannot leave the blocked state set. */
    int wait_result;
    npl_gc_block_begin();
    do {
        wait_result = waitpid(child, &status, 0);
    } while (wait_result < 0 && errno == EINTR);
    npl_gc_block_end();
    if (wait_result < 0)
        npl_primitive_error("run-process", "wait failed", arguments);
    if (WIFEXITED(status)) return npl_fixnum(WEXITSTATUS(status));
    if (WIFSIGNALED(status)) return npl_fixnum(128 + WTERMSIG(status));
    return npl_fixnum(1);
}

NplVal npl_process_run_full(NplVal arguments, NplVal input_path,
                           NplVal output_path, NplVal error_path)
{
    size_t count = process_argument_count(arguments);
    char **argv = (char **)malloc((count + 1) * sizeof(char *));
    NplVal rest = arguments;
    posix_spawn_file_actions_t actions;
    int action_status;
    pid_t child = 0;
    int spawn_status;
    int status = 0;
    if (!argv) npl_runtime_oom_internal();
    for (size_t index = 0; index < count; index++) {
        argv[index] = npl_c_string_internal(
            process_string(npl_car(rest), "run-process*"));
        rest = npl_cdr(rest);
    }
    argv[count] = NULL;

    action_status = posix_spawn_file_actions_init(&actions);
    if (action_status == 0 && input_path != npl_false()) {
        char *path = npl_c_string_internal(
            process_string(input_path, "run-process*"));
        action_status = posix_spawn_file_actions_addopen(
            &actions, STDIN_FILENO, path, O_RDONLY, 0);
        free(path);
    }
    if (action_status == 0 && output_path != npl_false()) {
        char *path = npl_c_string_internal(
            process_string(output_path, "run-process*"));
        action_status = posix_spawn_file_actions_addopen(
            &actions, STDOUT_FILENO, path,
            O_WRONLY | O_CREAT | O_TRUNC, 0666);
        free(path);
    }
    if (action_status == 0 && error_path != npl_false()) {
        char *path = npl_c_string_internal(
            process_string(error_path, "run-process*"));
        action_status = posix_spawn_file_actions_addopen(
            &actions, STDERR_FILENO, path,
            O_WRONLY | O_CREAT | O_TRUNC, 0666);
        free(path);
    }
    if (action_status != 0) {
        for (size_t index = 0; index < count; index++) free(argv[index]);
        free(argv);
        npl_primitive_file_error("run-process*", "cannot configure process",
                                 arguments);
    }
    child_deadline_export();
    spawn_status = posix_spawnp(
        &child, argv[0], &actions, NULL, argv, environ);
    child_deadline_clear();
    posix_spawn_file_actions_destroy(&actions);
    for (size_t index = 0; index < count; index++) free(argv[index]);
    free(argv);
    if (spawn_status != 0) return npl_fixnum(127);
    /* waitpid is a blocking call with no poll site; publish the safe context
     * and park (see npl_process_run). */
    int wait_result;
    npl_gc_block_begin();
    do {
        wait_result = waitpid(child, &status, 0);
    } while (wait_result < 0 && errno == EINTR);
    npl_gc_block_end();
    if (wait_result < 0)
        npl_primitive_error("run-process*", "wait failed", arguments);
    if (WIFEXITED(status)) return npl_fixnum(WEXITSTATUS(status));
    if (WIFSIGNALED(status)) return npl_fixnum(128 + WTERMSIG(status));
    return npl_fixnum(1);
}
#endif /* _WIN32 */

NplVal npl_get_environment_variable(NplVal name_value)
{
    char *name = npl_c_string_internal(process_string(name_value,
                                         "get-environment-variable"));
    const char *value = getenv(name);
    free(name);
    return value ? npl_c_text_internal(value, strlen(value)) : npl_false();
}

NplVal npl_get_environment_variables(void)
{
    NplVal variables = npl_nil();
    NplVal name = npl_nil();
    NplVal value = npl_nil();
    npl_gc_root(&variables);
    npl_gc_root(&name);
    npl_gc_root(&value);
    for (size_t index = 0;
#ifdef _WIN32
         _environ && _environ[index];
#else
         environ[index];
#endif
         index++) {
#ifdef _WIN32
        const char *entry = _environ[index];
#else
        const char *entry = environ[index];
#endif
        const char *separator = strchr(entry, '=');
        if (!separator) continue;
        name = npl_c_text_internal(entry, (size_t)(separator - entry));
        value = npl_c_text_internal(separator + 1, strlen(separator + 1));
        value = npl_cons(name, value);
        variables = npl_cons(value, variables);
    }
    npl_gc_unroot(&value);
    npl_gc_unroot(&name);
    npl_gc_unroot(&variables);
    return variables;
}

NplVal npl_file_exists(NplVal path_value)
{
    char *path = npl_c_string_internal(process_string(path_value, "file-exists?"));
#ifdef _WIN32
    int exists = npl_win32_file_exists(path);
#else
    int exists = access(path, F_OK) == 0;
#endif
    free(path);
    return exists ? npl_true() : npl_false();
}

NplVal npl_delete_file(NplVal path_value)
{
    char *path = npl_c_string_internal(process_string(path_value, "delete-file"));
#ifdef _WIN32
    int failed = npl_win32_unlink(path) != 0;
#else
    int failed = unlink(path) != 0;
#endif
    free(path);
    if (failed)
        npl_primitive_file_error("delete-file", "cannot delete file",
                                 path_value);
    return npl_unspecified();
}

NplVal npl_make_temporary_directory(void)
{
#ifdef _WIN32
    char root[512];
    root[0] = '.';
    root[1] = '\0';
    char *path = npl_win32_make_temp_dir(root, sizeof(root));
    if (!path) {
        npl_primitive_file_error("make-temporary-directory",
                                 "cannot create directory",
                                 npl_c_text_internal(root, strlen(root)));
    }
    NplVal value = npl_c_text_internal(path, strlen(path));
    free(path);
    return value;
#else
    const char *root = getenv("TMPDIR");
    if (!root || root[0] == '\0') root = "/tmp";
    size_t length = strlen(root) + sizeof("/npl-driver.XXXXXX");
    char *path = (char *)malloc(length);
    if (!path) npl_runtime_oom_internal();
    (void)snprintf(path, length, "%s/npl-driver.XXXXXX", root);
    if (!mkdtemp(path)) {
        free(path);
        npl_primitive_file_error("make-temporary-directory",
                                 "cannot create directory",
                                 npl_c_text_internal(root, strlen(root)));
    }
    NplVal value = npl_c_text_internal(path, strlen(path));
    free(path);
    return value;
#endif
}

NplVal npl_delete_directory(NplVal path_value)
{
    char *path = npl_c_string_internal(process_string(path_value, "delete-directory"));
#ifdef _WIN32
    int failed = npl_win32_rmdir(path) != 0;
#else
    int failed = rmdir(path) != 0;
#endif
    int code = errno;
    free(path);
    if (failed)
        npl_primitive_posix_error("delete-directory", code, path_value);
    return npl_unspecified();
}

/* Absolute path of the running executable, or #f when the OS cannot say.
 * Tool and library lookup policy built on it lives in NPL. */
NplVal npl_executable_path(void)
{
#ifdef _WIN32
    char *resolved = npl_win32_executable_path();
    if (!resolved) return npl_false();
    NplVal value = npl_c_text_internal(resolved, strlen(resolved));
    free(resolved);
    return value;
#else
    char raw[PATH_MAX];
    char resolved[PATH_MAX];
#ifdef __APPLE__
    uint32_t size = (uint32_t)sizeof(raw);
    if (_NSGetExecutablePath(raw, &size) != 0) return npl_false();
#else
    ssize_t length = readlink("/proc/self/exe", raw, sizeof(raw) - 1);
    if (length < 0) return npl_false();
    raw[length] = '\0';
#endif
    if (!realpath(raw, resolved)) return npl_false();
    return npl_c_text_internal(resolved, strlen(resolved));
#endif
}

/* R7RS 6.14: #t (and no argument, which the compiler passes as #t) is
 * success, #f failure, an exact integer its low byte; anything else fails. */
void npl_exit(NplVal code) {
    int status = 1;
    if (code == npl_true()) status = 0;
    else if (npl_is_fixnum(code)) status = (int)(npl_fixnum_value(code) & 255);
    fflush(stdout);
    _Exit(status);
}
