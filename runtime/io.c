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
#include "os-win32.h"
#include <direct.h>
#include <io.h>
#ifndef F_OK
#define F_OK 0
#endif
#else
#include "process-wait.h"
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

static int file_status(NplVal *out, const char *who, const char *message,
                       NplVal path)
{
    *out = npl_make_error_object_internal("file", who, message, path);
    return 1;
}

int npl_read_file_status(NplVal path, NplVal *out)
{
    const NplString *text = NULL;
    if (npl_require_bytes_status_internal(path, "read-file", &text, out) != 0)
        return 1;
    char *buf = npl_c_string_internal(text);
#ifdef _WIN32
    FILE *fp = npl_win32_fopen(buf, "rb");
#else
    FILE *fp = fopen(buf, "rb");
#endif
    free(buf);
    if (!fp) return file_status(out, "read-file", "cannot open file", path);
    /* fopen() accepts directories on Linux, where ftell() then reports a
     * bogus size.  Reject them before allocating a buffer: callers expect a
     * catchable file error on every platform. */
    struct stat info;
    if (fstat(fileno(fp), &info) != 0 || S_ISDIR(info.st_mode) ||
        fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return file_status(out, "read-file", "cannot read file", path);
    }
    long size = ftell(fp);
    if (size < 0 || fseek(fp, 0, SEEK_SET) != 0) {
        fclose(fp);
        return file_status(out, "read-file", "cannot read file", path);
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
        return file_status(out, "read-file", "short read", path);
    }
    data[got] = '\0';
    npl_cleanup_push(free, data);
    *out = npl_c_text_internal(data, got);
    npl_cleanup_pop();
    free(data);
    return 0;
}

NplVal npl_read_file(NplVal path)
{
    NplVal out = npl_false();
    if (npl_read_file_status(path, &out) != 0) npl_raise_record(out);
    return out;
}

static int process_string_status(NplVal value, const char *who,
                                 const NplString **str_out, NplVal *err_out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_STRING) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "expected a string", value);
        return 1;
    }
    *str_out = (const NplString *)npl_header(value);
    return 0;
}

static int process_argument_count_status(NplVal arguments, size_t *count_out,
                                         NplVal *err_out)
{
    size_t count = 0;
    while (!npl_is_nil(arguments)) {
        if (!npl_is_pair(arguments)) {
            *err_out = npl_make_error_object_internal(
                "error", "run-process", "expected a proper list", arguments);
            return 1;
        }
        const NplString *ignored = NULL;
        if (process_string_status(npl_pair_ptr(arguments)->car, "run-process",
                                  &ignored, err_out) != 0)
            return 1;
        arguments = npl_pair_ptr(arguments)->cdr;
        count++;
    }
    if (count == 0) {
        *err_out = npl_make_error_object_internal(
            "error", "run-process", "expected a program name", npl_nil());
        return 1;
    }
    *count_out = count;
    return 0;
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
    (void)npl_win32_set_env("NPL_TEST_DEADLINE_SECONDS", text);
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
    (void)npl_win32_unset_env("NPL_TEST_DEADLINE_SECONDS");
#else
    (void)unsetenv("NPL_TEST_DEADLINE_SECONDS");
    tzset();
#endif
}

int npl_process_set_deadline_prim_status(NplVal seconds, NplVal *out)
{
    if (!npl_is_fixnum(seconds) || npl_fixnum_value(seconds) < 0 ||
        npl_fixnum_value(seconds) > 3600) {
        *out = npl_make_error_object_internal(
            "error", "child-process-deadline!",
            "expected seconds between 0 and 3600", seconds);
        return 1;
    }
    npl_process_set_child_deadline((int)npl_fixnum_value(seconds));
    *out = npl_unspecified();
    return 0;
}

NplVal npl_process_set_deadline_prim(NplVal seconds)
{
    NplVal out = npl_false();
    if (npl_process_set_deadline_prim_status(seconds, &out) != 0)
        npl_raise_record(out);
    return out;
}

#ifdef _WIN32
static int run_process_win32_status(NplVal arguments, const char *who,
                                    NplVal input_path, NplVal output_path,
                                    NplVal error_path, NplVal *out)
{
    size_t count = 0;
    if (process_argument_count_status(arguments, &count, out) != 0) return 1;
    const NplString *in_s = NULL, *out_s = NULL, *err_s = NULL;
    if (input_path != npl_false() &&
        process_string_status(input_path, who, &in_s, out) != 0) return 1;
    if (output_path != npl_false() &&
        process_string_status(output_path, who, &out_s, out) != 0) return 1;
    if (error_path != npl_false() &&
        process_string_status(error_path, who, &err_s, out) != 0) return 1;

    char **argv = (char **)malloc((count + 1) * sizeof(char *));
    if (!argv) npl_runtime_oom_internal();
    NplVal rest = arguments;
    for (size_t index = 0; index < count; index++) {
        argv[index] = npl_c_string_internal(
            (const NplString *)npl_header(npl_pair_ptr(rest)->car));
        rest = npl_pair_ptr(rest)->cdr;
    }
    argv[count] = NULL;
    char *in_file = in_s ? npl_c_string_internal(in_s) : NULL;
    char *out_file = out_s ? npl_c_string_internal(out_s) : NULL;
    char *err_file = err_s ? npl_c_string_internal(err_s) : NULL;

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
    if (status == -2) {
        *out = npl_make_error_object_internal("file", who,
                                              "cannot configure process",
                                              arguments);
        return 1;
    }
    if (status == -1) { *out = npl_fixnum(127); return 0; }
    if (status < 0) {
        *out = npl_make_error_object_internal("error", who, "wait failed",
                                              arguments);
        return 1;
    }
    *out = npl_fixnum(exit_code);
    return 0;
}

int npl_process_run_status(NplVal arguments, NplVal output_path, NplVal *out)
{
    return run_process_win32_status(arguments, "run-process",
                                    npl_false(), output_path, npl_false(), out);
}

int npl_process_run_full_status(NplVal arguments, NplVal input_path,
                                NplVal output_path, NplVal error_path,
                                NplVal *out)
{
    return run_process_win32_status(arguments, "run-process*",
                                    input_path, output_path, error_path, out);
}

NplVal npl_process_run(NplVal arguments, NplVal output_path)
{
    NplVal out = npl_false();
    if (npl_process_run_status(arguments, output_path, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_process_run_full(NplVal arguments, NplVal input_path,
                           NplVal output_path, NplVal error_path)
{
    NplVal out = npl_false();
    if (npl_process_run_full_status(arguments, input_path, output_path,
                                    error_path, &out) != 0)
        npl_raise_record(out);
    return out;
}
#else
static int redirect_stream(posix_spawn_file_actions_t *actions, int fd, NplVal path)
{
    if (path == npl_false()) return 0;
    char *filename = npl_c_string_internal((const NplString *)npl_header(path));
    int flags = fd == STDIN_FILENO ? O_RDONLY : O_WRONLY | O_CREAT | O_TRUNC;
    int rc = posix_spawn_file_actions_addopen(actions, fd, filename, flags, 0666);
    free(filename);
    return rc;
}

static int run_posix_status(NplVal arguments, NplVal input, NplVal output,
                            NplVal error, int timeout_ms, int64_t *cpu_us,
                            NplVal *out)
{
    size_t count = 0;
    if (process_argument_count_status(arguments, &count, out) != 0) return 1;
    NplVal paths[] = {input, output, error};
    for (int fd = 0; fd < 3; ++fd) {
        if (paths[fd] != npl_false()) {
            const NplString *ignored = NULL;
            if (process_string_status(paths[fd], "run-process*", &ignored, out) != 0)
                return 1;
        }
    }

    posix_spawn_file_actions_t actions;
    int config = posix_spawn_file_actions_init(&actions);
    if (config) {
        *out = npl_make_error_object_internal("file", "run-process*",
                                              "cannot configure process",
                                              arguments);
        return 1;
    }
    for (int fd = 0; fd < 3 && !config; ++fd)
        config = redirect_stream(&actions, fd, paths[fd]);

    posix_spawnattr_t attr;
    int have_attr = 0;
    if (!config && cpu_us) {
        config = posix_spawnattr_init(&attr);
        have_attr = !config;
        if (!config) config = posix_spawnattr_setpgroup(&attr, 0);
        if (!config) config = posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);
    }
    pid_t child = 0;
    int spawn_status = 0;
    if (!config) {
        char **argv = calloc(count + 1, sizeof(*argv));
        if (!argv) npl_runtime_oom_internal();
        NplVal rest = arguments;
        for (size_t i = 0; i < count; i++, rest = npl_pair_ptr(rest)->cdr)
            argv[i] = npl_c_string_internal(
                (const NplString *)npl_header(npl_pair_ptr(rest)->car));
        child_deadline_export();
        spawn_status = posix_spawnp(&child, argv[0], &actions, have_attr ? &attr : NULL, argv, environ);
        child_deadline_clear();
        for (size_t i = 0; i < count; i++) free(argv[i]);
        free(argv);
    }
    posix_spawn_file_actions_destroy(&actions);
    if (have_attr) posix_spawnattr_destroy(&attr);
    if (config) {
        *out = npl_make_error_object_internal("file", "run-process*",
                                              "cannot configure process",
                                              arguments);
        return 1;
    }
    if (spawn_status) { *out = npl_fixnum(127); return 0; }
    int code;
    npl_gc_block_begin();
    if (cpu_us) {
        code = npl_wait_measured(child, timeout_ms, cpu_us);
    } else {
        int status;
        pid_t waited;
        do { waited = waitpid(child, &status, 0); } while (waited < 0 && errno == EINTR);
        code = waited < 0 ? -1 : WIFEXITED(status) ? WEXITSTATUS(status) :
            WIFSIGNALED(status) ? 128 + WTERMSIG(status) : 1;
    }
    npl_gc_block_end();
    if (code < 0) {
        *out = npl_make_error_object_internal("error", "run-process*",
                                              "wait failed", arguments);
        return 1;
    }
    *out = npl_fixnum(code);
    return 0;
}

int npl_process_run_status(NplVal arguments, NplVal output, NplVal *out)
{
    return run_posix_status(arguments, npl_false(), output, npl_false(), 0, NULL, out);
}

int npl_process_run_full_status(NplVal arguments, NplVal input, NplVal output,
                                NplVal error, NplVal *out)
{
    return run_posix_status(arguments, input, output, error, 0, NULL, out);
}

int npl_process_run_measured_status(NplVal arguments, NplVal input, NplVal output,
                                    NplVal error, NplVal timeout, NplVal *out)
{
    if (!npl_is_fixnum(timeout) || npl_fixnum_value(timeout) <= 0 || npl_fixnum_value(timeout) > INT_MAX) {
        *out = npl_make_error_object_internal(
            "error", "run-process/measured",
            "expected positive timeout in milliseconds (up to INT_MAX)", timeout);
        return 1;
    }
    int64_t cpu = 0;
    NplVal status = npl_false();
    if (run_posix_status(arguments, input, output, error,
                         (int)npl_fixnum_value(timeout), &cpu, &status) != 0) {
        *out = status;
        return 1;
    }
    *out = npl_cons(status, npl_fixnum(cpu));
    return 0;
}

NplVal npl_process_run(NplVal arguments, NplVal output)
{
    NplVal out = npl_false();
    if (npl_process_run_status(arguments, output, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_process_run_full(NplVal arguments, NplVal input, NplVal output, NplVal error)
{
    NplVal out = npl_false();
    if (npl_process_run_full_status(arguments, input, output, error, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_process_run_measured(NplVal arguments, NplVal input, NplVal output,
                                NplVal error, NplVal timeout)
{
    NplVal out = npl_false();
    if (npl_process_run_measured_status(arguments, input, output, error, timeout, &out) != 0)
        npl_raise_record(out);
    return out;
}
#endif /* _WIN32 */

int npl_get_environment_variable_status(NplVal name_value, NplVal *out)
{
    const NplString *s = NULL;
    if (process_string_status(name_value, "get-environment-variable", &s, out) != 0)
        return 1;
    char *name = npl_c_string_internal(s);
    const char *value = getenv(name);
    free(name);
    *out = value ? npl_c_text_internal(value, strlen(value)) : npl_false();
    return 0;
}

NplVal npl_get_environment_variable(NplVal name_value)
{
    NplVal out = npl_false();
    if (npl_get_environment_variable_status(name_value, &out) != 0)
        npl_raise_record(out);
    return out;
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

int npl_set_environment_variable_status(NplVal name_value, NplVal value_value,
                                        NplVal *out)
{
    const NplString *ns = NULL, *vs = NULL;
    if (process_string_status(name_value, "set-environment-variable!", &ns, out) != 0)
        return 1;
    if (process_string_status(value_value, "set-environment-variable!", &vs, out) != 0)
        return 1;
    char *name = npl_c_string_internal(ns);
    char *value = npl_c_string_internal(vs);
#ifdef _WIN32
    int status = npl_win32_set_env(name, value);
    int code = errno;
#else
    int status = setenv(name, value, 1);
    int code = errno;
    if (status == 0 && strcmp(name, "TZ") == 0) tzset();
#endif
    free(name);
    free(value);
    if (status != 0) {
        *out = npl_make_posix_error_object_internal(
            "set-environment-variable!", code, name_value);
        return 1;
    }
    *out = npl_unspecified();
    return 0;
}

NplVal npl_set_environment_variable(NplVal name_value, NplVal value_value)
{
    NplVal out = npl_false();
    if (npl_set_environment_variable_status(name_value, value_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_delete_environment_variable_status(NplVal name_value, NplVal *out)
{
    const NplString *ns = NULL;
    if (process_string_status(name_value, "delete-environment-variable!", &ns, out) != 0)
        return 1;
    char *name = npl_c_string_internal(ns);
#ifdef _WIN32
    int status = npl_win32_unset_env(name);
    int code = errno;
#else
    int status = unsetenv(name);
    int code = errno;
    if (status == 0 && strcmp(name, "TZ") == 0) tzset();
#endif
    free(name);
    if (status != 0) {
        *out = npl_make_posix_error_object_internal(
            "delete-environment-variable!", code, name_value);
        return 1;
    }
    *out = npl_unspecified();
    return 0;
}

NplVal npl_delete_environment_variable(NplVal name_value)
{
    NplVal out = npl_false();
    if (npl_delete_environment_variable_status(name_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_file_exists_status(NplVal path_value, NplVal *out)
{
    const NplString *ps = NULL;
    if (process_string_status(path_value, "file-exists?", &ps, out) != 0)
        return 1;
    char *path = npl_c_string_internal(ps);
#ifdef _WIN32
    int exists = npl_win32_file_exists(path);
#else
    int exists = access(path, F_OK) == 0;
#endif
    free(path);
    *out = exists ? npl_true() : npl_false();
    return 0;
}

NplVal npl_file_exists(NplVal path_value)
{
    NplVal out = npl_false();
    if (npl_file_exists_status(path_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_delete_file_status(NplVal path_value, NplVal *out)
{
    const NplString *ps = NULL;
    if (process_string_status(path_value, "delete-file", &ps, out) != 0)
        return 1;
    char *path = npl_c_string_internal(ps);
#ifdef _WIN32
    int failed = npl_win32_unlink(path) != 0;
#else
    int failed = unlink(path) != 0;
#endif
    free(path);
    if (failed) {
        *out = npl_make_error_object_internal("file", "delete-file",
                                              "cannot delete file", path_value);
        return 1;
    }
    *out = npl_unspecified();
    return 0;
}

NplVal npl_delete_file(NplVal path_value)
{
    NplVal out = npl_false();
    if (npl_delete_file_status(path_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

static void discard_temporary_directory(void *path)
{
#ifdef _WIN32
    (void)npl_win32_rmdir(path);
#else
    (void)rmdir(path);
#endif
    free(path);
}

int npl_make_temporary_directory_status(NplVal *out)
{
#ifdef _WIN32
    char root[512];
    root[0] = '.';
    root[1] = '\0';
    char *path = npl_win32_make_temp_dir(root, sizeof(root));
    if (!path)
        return file_status(out, "make-temporary-directory", "cannot create directory",
                           npl_c_text_internal(root, strlen(root)));
#else
    const char *root = getenv("TMPDIR");
    if (!root || root[0] == '\0') root = "/tmp";
    size_t length = strlen(root) + sizeof("/npl-driver.XXXXXX");
    char *path = (char *)malloc(length);
    if (!path) npl_runtime_oom_internal();
    (void)snprintf(path, length, "%s/npl-driver.XXXXXX", root);
    if (!mkdtemp(path)) {
        free(path);
        return file_status(out, "make-temporary-directory", "cannot create directory",
                           npl_c_text_internal(root, strlen(root)));
    }
#endif
    npl_cleanup_push(discard_temporary_directory, path);
    *out = npl_c_text_internal(path, strlen(path));
    npl_cleanup_pop();
    free(path);
    return 0;
}

NplVal npl_make_temporary_directory(void)
{
    NplVal out = npl_false();
    if (npl_make_temporary_directory_status(&out) != 0) npl_raise_record(out);
    return out;
}

int npl_delete_directory_status(NplVal path_value, NplVal *out)
{
    const NplString *ps = NULL;
    if (process_string_status(path_value, "delete-directory", &ps, out) != 0)
        return 1;
    char *path = npl_c_string_internal(ps);
#ifdef _WIN32
    int failed = npl_win32_rmdir(path) != 0;
#else
    int failed = rmdir(path) != 0;
#endif
    int code = errno;
    free(path);
    if (failed) {
        *out = npl_make_posix_error_object_internal(
            "delete-directory", code, path_value);
        return 1;
    }
    *out = npl_unspecified();
    return 0;
}

NplVal npl_delete_directory(NplVal path_value)
{
    NplVal out = npl_false();
    if (npl_delete_directory_status(path_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* Absolute path of the running executable, or #f when the OS cannot say.
 * Tool and library lookup policy built on it lives in NPL. */
static int npl_mkdir_one(const char *path)
{
#ifdef _WIN32
    if (npl_win32_mkdir(path) == 0) return 0;
    if (errno == EEXIST && npl_win32_is_directory(path)) return 0;
    return -1;
#else
    if (mkdir(path, 0755) == 0) return 0;
    if (errno == EEXIST) {
        struct stat st;
        if (stat(path, &st) == 0 && S_ISDIR(st.st_mode)) return 0;
    }
    return -1;
#endif
}

int npl_ensure_directory_status(NplVal path_value, NplVal *out)
{
    const NplString *ps = NULL;
    if (process_string_status(path_value, "ensure-directory", &ps, out) != 0)
        return 1;
    char *path = npl_c_string_internal(ps);
    size_t len = strlen(path);
    if (len == 0) {
        free(path);
        *out = npl_false();
        return 0;
    }
    char *buf = (char *)malloc(len + 1);
    if (!buf) {
        free(path);
        *out = npl_false();
        return 0;
    }
    memcpy(buf, path, len + 1);
    free(path);
    for (size_t i = 1; i < len; i++) {
#ifdef _WIN32
        if (buf[i] == '/' || buf[i] == '\\') {
#else
        if (buf[i] == '/') {
#endif
            char saved = buf[i];
            buf[i] = '\0';
            if (buf[0] != '\0' && !(i == 2 && buf[1] == ':')) {
                (void)npl_mkdir_one(buf);
            }
            buf[i] = saved;
        }
    }
    int ok = (npl_mkdir_one(buf) == 0);
    free(buf);
    *out = ok ? npl_true() : npl_false();
    return 0;
}

NplVal npl_ensure_directory(NplVal path_value)
{
    NplVal out = npl_false();
    if (npl_ensure_directory_status(path_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_rename_file_status(NplVal src_value, NplVal dst_value, NplVal *out)
{
    const NplString *ss = NULL, *ds = NULL;
    if (process_string_status(src_value, "atomic-rename-file", &ss, out) != 0)
        return 1;
    if (process_string_status(dst_value, "atomic-rename-file", &ds, out) != 0)
        return 1;
    char *src = npl_c_string_internal(ss);
    char *dst = npl_c_string_internal(ds);
#ifdef _WIN32
    int ok = npl_win32_atomic_rename(src, dst);
#else
    int ok = (rename(src, dst) == 0);
#endif
    free(src);
    free(dst);
    *out = ok ? npl_true() : npl_false();
    return 0;
}

NplVal npl_atomic_rename_file(NplVal src_value, NplVal dst_value)
{
    NplVal out = npl_false();
    if (npl_atomic_rename_file_status(src_value, dst_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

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
    npl_profile_flush_on_exit();
    fflush(stdout);
    _Exit(status);
}
