/* (npl unix) native entry points: the POSIX file/process/database surface
 * of SRFI 170 that does not need a Scheme port.  Core package (mode A);
 * NPL wrappers turn the returned vectors into records and time values.
 */

#define _DARWIN_C_SOURCE
#define _GNU_SOURCE
#define _POSIX_C_SOURCE 200809L

#include "npl.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <grp.h>
#include <limits.h>
#include <pwd.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/time.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#if defined(__APPLE__)
#define STAT_ATIM(s) ((s).st_atimespec)
#define STAT_MTIM(s) ((s).st_mtimespec)
#define STAT_CTIM(s) ((s).st_ctimespec)
#else
#define STAT_ATIM(s) ((s).st_atim)
#define STAT_MTIM(s) ((s).st_mtim)
#define STAT_CTIM(s) ((s).st_ctim)
#endif

static char *unix_path(NplVal value, const char *who)
{
    return npl_c_string_internal(npl_require_bytes_internal(value, who));
}

static int64_t unix_require_fixnum(NplVal value, const char *who)
{
    if (!npl_is_fixnum(value))
        npl_primitive_error(who, "expected an exact integer", value);
    return npl_fixnum_value(value);
}

static void unix_cleanup_glob(void *argument)
{
    globfree((glob_t *)argument);
}

static void unix_cleanup_dir(void *argument)
{
    closedir((DIR *)argument);
}

/* Raise a posix error object; the runtime owns the layout and the symbolic
 * errno name (runtime/error.c). */
static void unix_raise(const char *who, int code, NplVal irritant)
{
    npl_primitive_posix_error(who, code, irritant);
}

static int unix_check_string_equals(NplVal value, const char *text,
                                    uint32_t length)
{
    const NplString *string;
    if (!npl_is_ptr(value) || npl_header(value)->tag != BOX_SYMBOL)
        return 0;
    string = (const NplString *)npl_header(value);
    return string->length == length &&
           memcmp(string->data, text, length) == 0;
}

/* glob(3): a POSIX pattern expanded by the host.  No matches is the empty
 * list, not an error. */
NplVal npl_unix_glob(NplVal pattern_value)
{
    char *pattern = unix_path(pattern_value, "glob");
    glob_t matches;
    int status = glob(pattern, 0, NULL, &matches);
    free(pattern);
    if (status == GLOB_NOMATCH) return npl_nil();
    if (status != 0)
        npl_primitive_error("glob", "pattern expansion failed",
                            pattern_value);
    {
        NplVal result = npl_nil();
        npl_cleanup_push(unix_cleanup_glob, &matches);
        npl_gc_root(&result);
        for (size_t index = matches.gl_pathc; index > 0; index--)
            result = npl_cons(
                npl_string(matches.gl_pathv[index - 1],
                           (uint32_t)strlen(matches.gl_pathv[index - 1])),
                result);
        npl_cleanup_pop();
        globfree(&matches);
        npl_gc_unroot(&result);
        return result;
    }
}

NplVal npl_unix_posix_error_p(NplVal value)
{
    NplVector *record;
    if (!npl_is_ptr(value) || npl_header(value)->tag != BOX_RECORD)
        return npl_false();
    record = (NplVector *)npl_header(value);
    if (record->length != 4) return npl_false();
    return unix_check_string_equals(record->data[0], "npl-error-object", 16) &&
           unix_check_string_equals(record->data[1], "posix", 5)
               ? npl_true() : npl_false();
}

NplVal npl_unix_posix_error_name(NplVal value)
{
    NplVector *record;
    if (npl_is_false(npl_unix_posix_error_p(value))) return npl_false();
    record = (NplVector *)npl_header(value);
    if (npl_is_nil(record->data[3]) || !npl_is_ptr(record->data[3]))
        return npl_false();
    return npl_car(record->data[3]);
}

NplVal npl_unix_posix_error_message(NplVal value)
{
    NplVector *record;
    if (npl_is_false(npl_unix_posix_error_p(value))) return npl_false();
    record = (NplVector *)npl_header(value);
    return record->data[2];
}

static NplVal unix_stat_fields(const struct stat *info)
{
    NplVal fields[16];
    for (int i = 0; i < 16; i++) fields[i] = npl_nil();
    for (int i = 0; i < 16; i++) npl_gc_root(&fields[i]);
    fields[0] = npl_ffi_from_int64((int64_t)info->st_dev);
    fields[1] = npl_ffi_from_uint64((uint64_t)info->st_ino);
    fields[2] = npl_fixnum((int64_t)info->st_mode);
    fields[3] = npl_ffi_from_uint64((uint64_t)info->st_nlink);
    fields[4] = npl_ffi_from_uint64((uint64_t)info->st_uid);
    fields[5] = npl_ffi_from_uint64((uint64_t)info->st_gid);
    fields[6] = npl_ffi_from_int64((int64_t)info->st_rdev);
    fields[7] = npl_ffi_from_int64((int64_t)info->st_size);
    fields[8] = npl_ffi_from_int64((int64_t)info->st_blksize);
    fields[9] = npl_ffi_from_int64((int64_t)info->st_blocks);
    fields[10] = npl_ffi_from_int64((int64_t)STAT_ATIM(*info).tv_sec);
    fields[11] = npl_fixnum((int64_t)STAT_ATIM(*info).tv_nsec);
    fields[12] = npl_ffi_from_int64((int64_t)STAT_MTIM(*info).tv_sec);
    fields[13] = npl_fixnum((int64_t)STAT_MTIM(*info).tv_nsec);
    fields[14] = npl_ffi_from_int64((int64_t)STAT_CTIM(*info).tv_sec);
    fields[15] = npl_fixnum((int64_t)STAT_CTIM(*info).tv_nsec);
    NplVal result = npl_make_vector(16, fields);
    for (int i = 15; i >= 0; i--) npl_gc_unroot(&fields[i]);
    return result;
}

NplVal npl_unix_file_info(NplVal path_value, NplVal follow_value)
{
    char *path = unix_path(path_value, "file-info");
    struct stat info;
    int status = npl_is_true(follow_value) ? stat(path, &info)
                                           : lstat(path, &info);
    int code = errno;
    free(path);
    if (status != 0) unix_raise("file-info", code, path_value);
    return unix_stat_fields(&info);
}

NplVal npl_unix_file_info_port(NplVal port)
{
    NplVal fd = npl_port_fileno(port);
    struct stat info;
    if (npl_is_false(fd))
        npl_primitive_error("file-info", "expected a file port", port);
    if (fstat((int)npl_fixnum_value(fd), &info) != 0)
        unix_raise("file-info", errno, port);
    return unix_stat_fields(&info);
}

static int unix_dotfile(const char *name)
{
    return name[0] == '.' && name[1] != '\0';
}

typedef struct NplDirHandle {
    DIR *directory;
} NplDirHandle;

/* The handle is the pointer box created by open-directory; its address is
 * the malloc'd NplDirHandle.  Closing the directory clears the address, so
 * an old handle stays closed even if a later open-directory reuses the same
 * malloc address.  There is no process-global handle list.  (npl unix) wraps
 * the box in a private record, so only boxes made here reach this check. */
static NplDirHandle *find_directory(NplVal handle, const char *who)
{
    NplPointer *pointer;
    if (!npl_is_pointer(handle))
        npl_primitive_error(who, "expected a directory handle", handle);
    pointer = (NplPointer *)npl_header(handle);
    if (pointer->address == NULL)
        npl_primitive_error(who, "directory is closed", handle);
    return (NplDirHandle *)pointer->address;
}

NplVal npl_unix_directory_files(NplVal path_value, NplVal dotfiles_value)
{
    char *path = unix_path(path_value, "directory-files");
    DIR *directory = opendir(path);
    int open_code = errno;
    free(path);
    NplVal result = npl_nil();
    NplVal head;
    struct dirent *entry;
    int include_dotfiles = npl_is_true(dotfiles_value);
    if (!directory) unix_raise("directory-files", open_code, path_value);
    npl_cleanup_push(unix_cleanup_dir, directory);
    npl_gc_root(&result);
    while ((entry = readdir(directory)) != NULL) {
        if (strcmp(entry->d_name, ".") == 0 ||
            strcmp(entry->d_name, "..") == 0)
            continue;
        if (!include_dotfiles && unix_dotfile(entry->d_name))
            continue;
        result = npl_cons(npl_string(entry->d_name,
                                     (uint32_t)strlen(entry->d_name)),
                          result);
    }
    npl_cleanup_pop();
    closedir(directory);
    /* readdir returns reverse order; reverse the list for deterministic
     * output without exposing readdir's filesystem order. */
    {
        NplVal reversed = npl_nil();
        npl_gc_root(&reversed);
        while (!npl_is_nil(result)) {
            reversed = npl_cons(npl_car(result), reversed);
            result = npl_cdr(result);
        }
        head = reversed;
        npl_gc_unroot(&reversed);
    }
    npl_gc_unroot(&result);
    return head;
}

NplVal npl_unix_open_directory(NplVal path_value)
{
    NPL_SHARED_GUARD();
    char *path = unix_path(path_value, "open-directory");
    DIR *directory = opendir(path);
    NplDirHandle *handle;
    free(path);
    if (!directory) unix_raise("open-directory", errno, path_value);
    handle = (NplDirHandle *)malloc(sizeof(NplDirHandle));
    if (!handle) npl_runtime_oom_internal();
    handle->directory = directory;
    return npl_pointer(handle);
}

NplVal npl_unix_read_directory(NplVal handle, NplVal dotfiles_value)
{
    NPL_SHARED_GUARD();
    NplDirHandle *entry = find_directory(handle, "read-directory");
    struct dirent *item;
    int include_dotfiles = npl_is_true(dotfiles_value);
    while ((item = readdir(entry->directory)) != NULL) {
        if (strcmp(item->d_name, ".") == 0 ||
            strcmp(item->d_name, "..") == 0)
            continue;
        if (!include_dotfiles && unix_dotfile(item->d_name))
            continue;
        return npl_string(item->d_name, (uint32_t)strlen(item->d_name));
    }
    return npl_eof_object();
}

NplVal npl_unix_close_directory(NplVal handle)
{
    NPL_SHARED_GUARD();
    NplDirHandle *entry = find_directory(handle, "close-directory");
    closedir(entry->directory);
    free(entry);
    ((NplPointer *)npl_header(handle))->address = NULL;
    return npl_unspecified();
}

static NplVal unix_fixnum_result(const char *who, int status, int code,
                                 NplVal irritant)
{
    if (status != 0) unix_raise(who, code, irritant);
    return npl_unspecified();
}

NplVal npl_unix_create_directory(NplVal path, NplVal mode)
{
    mode_t mode_bits = (mode_t)unix_require_fixnum(mode, "create-directory");
    char *name = unix_path(path, "create-directory");
    int status = mkdir(name, mode_bits);
    int code = errno;
    free(name);
    return unix_fixnum_result("create-directory", status, code, path);
}

NplVal npl_unix_create_fifo(NplVal path, NplVal mode)
{
    mode_t mode_bits = (mode_t)unix_require_fixnum(mode, "create-fifo");
    char *name = unix_path(path, "create-fifo");
    int status = mkfifo(name, mode_bits);
    int code = errno;
    free(name);
    return unix_fixnum_result("create-fifo", status, code, path);
}

NplVal npl_unix_create_hard_link(NplVal old_path, NplVal new_path)
{
    char *old_name = unix_path(old_path, "create-hard-link");
    npl_cleanup_push(free, old_name);
    char *new_name = unix_path(new_path, "create-hard-link");
    npl_cleanup_pop();
    int status = link(old_name, new_name);
    int code = errno;
    free(old_name);
    free(new_name);
    return unix_fixnum_result("create-hard-link", status, code, old_path);
}

NplVal npl_unix_create_symlink(NplVal old_path, NplVal new_path)
{
    char *old_name = unix_path(old_path, "create-symlink");
    npl_cleanup_push(free, old_name);
    char *new_name = unix_path(new_path, "create-symlink");
    npl_cleanup_pop();
    int status = symlink(old_name, new_name);
    int code = errno;
    free(old_name);
    free(new_name);
    return unix_fixnum_result("create-symlink", status, code, old_path);
}

NplVal npl_unix_read_symlink(NplVal path_value)
{
    char *path = unix_path(path_value, "read-symlink");
    char buffer[PATH_MAX + 1];
    ssize_t length = readlink(path, buffer, PATH_MAX);
    int code = errno;
    free(path);
    if (length < 0) unix_raise("read-symlink", code, path_value);
    buffer[length] = '\0';
    return npl_string(buffer, (uint32_t)length);
}

NplVal npl_unix_rename_file(NplVal old_path, NplVal new_path)
{
    char *old_name = unix_path(old_path, "rename-file");
    npl_cleanup_push(free, old_name);
    char *new_name = unix_path(new_path, "rename-file");
    npl_cleanup_pop();
    int status = rename(old_name, new_name);
    int code = errno;
    free(old_name);
    free(new_name);
    return unix_fixnum_result("rename-file", status, code, old_path);
}

NplVal npl_unix_set_file_owner(NplVal path, NplVal uid, NplVal gid)
{
    uid_t owner = (uid_t)unix_require_fixnum(uid, "set-file-owner");
    gid_t group = (gid_t)unix_require_fixnum(gid, "set-file-owner");
    char *name = unix_path(path, "set-file-owner");
    int status = chown(name, owner, group);
    int code = errno;
    free(name);
    return unix_fixnum_result("set-file-owner", status, code, path);
}

NplVal npl_unix_set_file_mode(NplVal path, NplVal mode)
{
    mode_t mode_bits = (mode_t)unix_require_fixnum(mode, "set-file-mode");
    char *name = unix_path(path, "set-file-mode");
    int status = chmod(name, mode_bits);
    int code = errno;
    free(name);
    return unix_fixnum_result("set-file-mode", status, code, path);
}

/* (npl unix) time-parts: nanoseconds 0..999999999 are a real time; -1 is
 * time/now and -2 is time/unchanged.  The seconds slot carries no sentinel,
 * so -1 and -2 seconds are ordinary timestamps (R25). */
static long unix_time_nsec(NplVal value)
{
    int64_t nsec = npl_ffi_to_int64(value, -2, 999999999, "long",
                                    "set-file-times");
    if (nsec == -1) return UTIME_NOW;
    if (nsec == -2) return UTIME_OMIT;
    return (long)nsec;
}

NplVal npl_unix_set_file_times(NplVal path, NplVal access_sec,
                               NplVal access_nsec, NplVal modify_sec,
                               NplVal modify_nsec)
{
    struct timespec times[2];
    /* Decode before unix_path allocates, so a range error leaks nothing.
     * Seconds may be bignums above the 62-bit fixnum range (R24). */
    times[0].tv_sec = (time_t)npl_ffi_to_int64(access_sec, INT64_MIN,
                                               INT64_MAX, "time_t",
                                               "set-file-times");
    times[0].tv_nsec = unix_time_nsec(access_nsec);
    times[1].tv_sec = (time_t)npl_ffi_to_int64(modify_sec, INT64_MIN,
                                               INT64_MAX, "time_t",
                                               "set-file-times");
    times[1].tv_nsec = unix_time_nsec(modify_nsec);
    char *name = unix_path(path, "set-file-times");
    int status = utimensat(AT_FDCWD, name, times, 0);
    int code = errno;
    free(name);
    return unix_fixnum_result("set-file-times", status, code, path);
}

NplVal npl_unix_truncate_file(NplVal path, NplVal length)
{
    off_t size = (off_t)npl_ffi_to_int64(length, 0, INT64_MAX, "off_t",
                                         "truncate-file");
    char *name = unix_path(path, "truncate-file");
    int status = truncate(name, size);
    int code = errno;
    free(name);
    return unix_fixnum_result("truncate-file", status, code, path);
}

NplVal npl_unix_truncate_port(NplVal port, NplVal length)
{
    off_t size = (off_t)npl_ffi_to_int64(length, 0, INT64_MAX, "off_t",
                                         "truncate-file");
    NplVal fd = npl_port_fileno(port);
    if (npl_is_false(fd))
        npl_primitive_error("truncate-file", "expected a file port", port);
    if (ftruncate((int)npl_fixnum_value(fd), size) != 0)
        unix_raise("truncate-file", errno, port);
    return npl_unspecified();
}

NplVal npl_unix_real_path(NplVal path_value)
{
    char *path = unix_path(path_value, "real-path");
    char *resolved = realpath(path, NULL);
    int code = errno;
    free(path);
    if (!resolved) unix_raise("real-path", code, path_value);
    {
        npl_cleanup_push(free, resolved);
        NplVal result = npl_string(resolved, (uint32_t)strlen(resolved));
        npl_cleanup_pop();
        free(resolved);
        return result;
    }
}

NplVal npl_unix_file_space_port(NplVal port)
{
    NplVal fd = npl_port_fileno(port);
    struct statvfs info;
    if (npl_is_false(fd))
        npl_primitive_error("file-space", "expected a file port", port);
    if (fstatvfs((int)npl_fixnum_value(fd), &info) != 0)
        unix_raise("file-space", errno, port);
    return npl_ffi_from_uint64((uint64_t)info.f_bavail *
                               (uint64_t)info.f_frsize);
}

NplVal npl_unix_file_space(NplVal path_value)
{
    char *path = unix_path(path_value, "file-space");
    struct statvfs info;
    int status = statvfs(path, &info);
    int code = errno;
    free(path);
    if (status != 0) unix_raise("file-space", code, path_value);
    return npl_ffi_from_uint64((uint64_t)info.f_bavail *
                               (uint64_t)info.f_frsize);
}

NplVal npl_unix_create_temp_file(NplVal prefix_value)
{
    char *prefix = unix_path(prefix_value, "create-temp-file");
    size_t length = strlen(prefix);
    char *template = (char *)malloc(length + 7);
    int descriptor;
    if (!template) npl_runtime_oom_internal();
    memcpy(template, prefix, length);
    memcpy(template + length, "XXXXXX", 7);
    free(prefix);
    descriptor = mkstemp(template);
    if (descriptor < 0) {
        int code = errno;
        free(template);
        unix_raise("create-temp-file", code, prefix_value);
    }
    close(descriptor);
    {
        npl_cleanup_push(free, template);
        NplVal result = npl_string(template, (uint32_t)strlen(template));
        npl_cleanup_pop();
        free(template);
        return result;
    }
}

NplVal npl_unix_umask(void)
{
    mode_t mask = umask(0);
    umask(mask);
    return npl_fixnum((int64_t)mask);
}

NplVal npl_unix_set_umask(NplVal mask)
{
    umask((mode_t)unix_require_fixnum(mask, "set-file-mode-creation-mask!"));
    return npl_unspecified();
}

NplVal npl_unix_current_directory(void)
{
    char buffer[PATH_MAX + 1];
    if (!getcwd(buffer, sizeof buffer))
        unix_raise("current-directory", errno, npl_nil());
    return npl_string(buffer, (uint32_t)strlen(buffer));
}

NplVal npl_unix_set_current_directory(NplVal path)
{
    char *name = unix_path(path, "set-current-directory!");
    int status = chdir(name);
    int code = errno;
    free(name);
    return unix_fixnum_result("set-current-directory!", status, code, path);
}

NplVal npl_unix_pid(void)
{
    return npl_fixnum((int64_t)getpid());
}

NplVal npl_unix_nice(NplVal delta)
{
    int adjust = (int)unix_require_fixnum(delta, "nice");
    int value;
    errno = 0;
    value = nice(adjust);
    if (value == -1 && errno != 0)
        unix_raise("nice", errno, delta);
    return npl_fixnum(value);
}

NplVal npl_unix_getuid(void) { return npl_fixnum((int64_t)getuid()); }
NplVal npl_unix_getgid(void) { return npl_fixnum((int64_t)getgid()); }
NplVal npl_unix_geteuid(void) { return npl_fixnum((int64_t)geteuid()); }
NplVal npl_unix_getegid(void) { return npl_fixnum((int64_t)getegid()); }

NplVal npl_unix_getgroups(void)
{
    int count = getgroups(0, NULL);
    gid_t *groups;
    NplVal result = npl_nil();
    if (count < 0) unix_raise("user-supplementary-gids", errno, npl_nil());
    if (count == 0) return npl_nil();
    groups = (gid_t *)malloc(sizeof(gid_t) * (size_t)count);
    if (!groups) npl_runtime_oom_internal();
    if (getgroups(count, groups) < 0) {
        int code = errno;
        free(groups);
        unix_raise("user-supplementary-gids", code, npl_nil());
    }
    npl_cleanup_push(free, groups);
    npl_gc_root(&result);
    while (count > 0) {
        count--;
        result = npl_cons(npl_fixnum((int64_t)groups[count]), result);
    }
    npl_cleanup_pop();
    free(groups);
    npl_gc_unroot(&result);
    return result;
}

static NplVal unix_string_or_empty(const char *text)
{
    if (!text) return npl_false();
    return npl_string(text, (uint32_t)strlen(text));
}

NplVal npl_unix_user_info(NplVal key)
{
    struct passwd pwd;
    struct passwd *entry = NULL;
    size_t bufsize = 1024;
    char *buffer = NULL;
    char *name = NULL;
    int is_uid = npl_is_fixnum(key);
    uid_t uid = is_uid ? (uid_t)npl_fixnum_value(key) : 0;
    if (!is_uid) name = unix_path(key, "user-info");
    for (;;) {
        char *next = (char *)realloc(buffer, bufsize);
        if (!next) {
            free(buffer);
            free(name);
            npl_runtime_oom_internal();
        }
        buffer = next;
        int rc = is_uid ? getpwuid_r(uid, &pwd, buffer, bufsize, &entry)
                        : getpwnam_r(name, &pwd, buffer, bufsize, &entry);
        if (rc == ERANGE && bufsize < (1u << 20)) {
            bufsize *= 2;
            continue;
        }
        if (rc != 0) entry = NULL;
        break;
    }
    free(name);
    if (!entry) {
        free(buffer);
        return npl_false();
    }
    npl_cleanup_push(free, buffer);
    NplVal fields[6];
    for (int i = 0; i < 6; i++) {
        fields[i] = npl_false();
        npl_gc_root(&fields[i]);
    }
    fields[0] = unix_string_or_empty(entry->pw_name);
    fields[1] = npl_fixnum((int64_t)entry->pw_uid);
    fields[2] = npl_fixnum((int64_t)entry->pw_gid);
    fields[3] = unix_string_or_empty(entry->pw_dir);
    fields[4] = unix_string_or_empty(entry->pw_shell);
    fields[5] = unix_string_or_empty(entry->pw_gecos);
    NplVal result = npl_make_vector(6, fields);
    for (int i = 5; i >= 0; i--) npl_gc_unroot(&fields[i]);
    npl_cleanup_pop();
    free(buffer);
    return result;
}

NplVal npl_unix_group_info(NplVal key)
{
    struct group grp;
    struct group *entry = NULL;
    size_t bufsize = 1024;
    char *buffer = NULL;
    char *name = NULL;
    int is_gid = npl_is_fixnum(key);
    gid_t gid = is_gid ? (gid_t)npl_fixnum_value(key) : 0;
    if (!is_gid) name = unix_path(key, "group-info");
    for (;;) {
        char *next = (char *)realloc(buffer, bufsize);
        if (!next) {
            free(buffer);
            free(name);
            npl_runtime_oom_internal();
        }
        buffer = next;
        int rc = is_gid ? getgrgid_r(gid, &grp, buffer, bufsize, &entry)
                        : getgrnam_r(name, &grp, buffer, bufsize, &entry);
        if (rc == ERANGE && bufsize < (1u << 20)) {
            bufsize *= 2;
            continue;
        }
        if (rc != 0) entry = NULL;
        break;
    }
    free(name);
    if (!entry) {
        free(buffer);
        return npl_false();
    }
    npl_cleanup_push(free, buffer);
    NplVal fields[2];
    for (int i = 0; i < 2; i++) {
        fields[i] = npl_false();
        npl_gc_root(&fields[i]);
    }
    fields[0] = unix_string_or_empty(entry->gr_name);
    fields[1] = npl_fixnum((int64_t)entry->gr_gid);
    NplVal result = npl_make_vector(2, fields);
    for (int i = 1; i >= 0; i--) npl_gc_unroot(&fields[i]);
    npl_cleanup_pop();
    free(buffer);
    return result;
}

NplVal npl_unix_time(NplVal kind)
{
    struct timespec value;
    clockid_t clock = unix_require_fixnum(kind, "time") ? CLOCK_MONOTONIC
                                                        : CLOCK_REALTIME;
    NplVal fields[2];
    if (clock_gettime(clock, &value) != 0)
        unix_raise("time", errno, kind);
    fields[0] = npl_fixnum((int64_t)value.tv_sec);
    fields[1] = npl_fixnum((int64_t)value.tv_nsec);
    return npl_make_vector(2, fields);
}

NplVal npl_unix_set_environment(NplVal name_value, NplVal value_value)
{
    char *name = unix_path(name_value, "set-environment-variable!");
    npl_cleanup_push(free, name);
    char *value = unix_path(value_value, "set-environment-variable!");
    npl_cleanup_pop();
    int status = setenv(name, value, 1);
    int code = errno;
    /* libc caches the TZ database; localtime/mktime do not pick up a new
     * value from setenv until tzset is called. */
    if (status == 0 && strcmp(name, "TZ") == 0) tzset();
    free(name);
    free(value);
    return unix_fixnum_result("set-environment-variable!", status, code,
                              name_value);
}

NplVal npl_unix_delete_environment(NplVal name_value)
{
    char *name = unix_path(name_value, "delete-environment-variable!");
    int status = unsetenv(name);
    int code = errno;
    if (status == 0 && strcmp(name, "TZ") == 0) tzset();
    free(name);
    return unix_fixnum_result("delete-environment-variable!", status, code,
                              name_value);
}

static int unix_symbol_is(NplVal value, const char *text)
{
    const NplString *string;
    if (!npl_is_ptr(value) ||
        (npl_header(value)->tag != BOX_SYMBOL &&
         npl_header(value)->tag != BOX_STRING))
        return 0;
    string = (const NplString *)npl_header(value);
    return string->length == (uint32_t)strlen(text) &&
           memcmp(string->data, text, string->length) == 0;
}

NplVal npl_unix_open_file(NplVal path_value, NplVal kind_value,
                          NplVal flags_value, NplVal mode_value,
                          NplVal buffering_value)
{
    char *path = unix_path(path_value, "open-file");
    int input = 0, output = 0, textual = 0;
    int flags = 0;
    int descriptor;
    if (unix_symbol_is(kind_value, "binary-input") ||
        unix_symbol_is(kind_value, "textual-input")) {
        input = 1;
        flags |= O_RDONLY;
        textual = unix_symbol_is(kind_value, "textual-input");
    } else if (unix_symbol_is(kind_value, "binary-output") ||
               unix_symbol_is(kind_value, "textual-output")) {
        output = 1;
        flags |= O_WRONLY;
        textual = unix_symbol_is(kind_value, "textual-output");
    } else if (unix_symbol_is(kind_value, "binary-input/output") ||
               unix_symbol_is(kind_value, "textual-input/output")) {
        input = 1;
        output = 1;
        flags |= O_RDWR;
        textual = unix_symbol_is(kind_value, "textual-input/output");
    } else {
        free(path);
        npl_primitive_error("open-file", "invalid port type", kind_value);
    }
    if (!npl_is_fixnum(flags_value)) {
        free(path);
        npl_primitive_error("open-file", "expected integer flags", flags_value);
    }
    {
        int bits = (int)npl_fixnum_value(flags_value);
        if (bits < 0 || (bits & ~31) != 0) {
            free(path);
            npl_primitive_error("open-file", "flags out of range", flags_value);
        }
        if (bits & 1) flags |= O_APPEND;
        if (bits & 2) flags |= O_CREAT;
        if (bits & 4) flags |= O_EXCL;
        if (bits & 8) flags |= O_NOFOLLOW;
        if (bits & 16) flags |= O_TRUNC;
    }
    if (!npl_is_fixnum(mode_value)) {
        free(path);
        npl_primitive_error("open-file", "expected integer mode", mode_value);
    }
    int vbuf_mode;
    if (unix_symbol_is(buffering_value, "buffer-none"))
        vbuf_mode = _IONBF;
    else if (unix_symbol_is(buffering_value, "buffer-line"))
        vbuf_mode = _IOLBF;
    else if (unix_symbol_is(buffering_value, "buffer-block"))
        vbuf_mode = _IOFBF;
    else {
        free(path);
        npl_primitive_error("open-file", "invalid buffer mode",
                            buffering_value);
    }
    descriptor = open(path, flags, (mode_t)npl_fixnum_value(mode_value));
    {
        int code = errno;
        free(path);
        if (descriptor < 0) unix_raise("open-file", code, path_value);
    }
    NplVal port = npl_port_from_fd(descriptor, input, output, textual);
    NplPort *port_box = (NplPort *)npl_header(port);
    if (port_box->stream) setvbuf(port_box->stream, NULL, vbuf_mode, 0);
    return port;
}

NplVal npl_unix_fd_port(NplVal fd_value, NplVal kind_value)
{
    int input = 0, output = 0, textual = 0;
    if (unix_symbol_is(kind_value, "binary-input") ||
        unix_symbol_is(kind_value, "textual-input")) {
        input = 1;
        textual = unix_symbol_is(kind_value, "textual-input");
    } else if (unix_symbol_is(kind_value, "binary-output") ||
               unix_symbol_is(kind_value, "textual-output")) {
        output = 1;
        textual = unix_symbol_is(kind_value, "textual-output");
    } else if (unix_symbol_is(kind_value, "binary-input/output") ||
               unix_symbol_is(kind_value, "textual-input/output")) {
        input = 1;
        output = 1;
        textual = unix_symbol_is(kind_value, "textual-input/output");
    } else {
        npl_primitive_error("fd->port", "invalid port type", kind_value);
    }
    if (!npl_is_fixnum(fd_value))
        npl_primitive_error("fd->port", "expected a file descriptor", fd_value);
    return npl_port_from_fd((int)npl_fixnum_value(fd_value), input, output,
                            textual);
}

NplVal npl_unix_terminal_p(NplVal port)
{
    NplVal fd = npl_port_fileno(port);
    int status;
    if (npl_is_false(fd)) return npl_false();
    status = isatty((int)npl_fixnum_value(fd));
    if (status == 0 && errno != ENOTTY)
        unix_raise("terminal?", errno, port);
    return status ? npl_true() : npl_false();
}
