/*
 * fs.c — Thin cross-platform filesystem OS bindings for (npl fs).
 *
 * Uses POSIX syscalls on Linux/macOS and Win32 UTF-16 Wide (`W`) APIs on
 * Windows so Unicode paths work cleanly everywhere.
 */
#define _POSIX_C_SOURCE 200809L
#define _XOPEN_SOURCE 700

#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0602
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <winioctl.h>
#include <wchar.h>

/* REPARSE_DATA_BUFFER is a WDK type (ntifs.h); the user-mode SDK does not
 * define it, so mirror the documented layout here. Names live in PathBuffer
 * at the byte offsets the header records -- there is no separate
 * PrintNameBuffer field. */
typedef struct {
    ULONG ReparseTag;
    USHORT ReparseDataLength;
    USHORT Reserved;
    union {
        struct {
            USHORT SubstituteNameOffset;
            USHORT SubstituteNameLength;
            USHORT PrintNameOffset;
            USHORT PrintNameLength;
            ULONG Flags;
            WCHAR PathBuffer[1];
        } SymbolicLinkReparseBuffer;
        struct {
            USHORT SubstituteNameOffset;
            USHORT SubstituteNameLength;
            USHORT PrintNameOffset;
            USHORT PrintNameLength;
            WCHAR PathBuffer[1];
        } MountPointReparseBuffer;
    } Data;
} NplReparseDataBuffer;
#else
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#endif

#include "npl.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char *require_path(NplVal v, const char *who)
{
    const NplString *str = npl_require_bytes_internal(v, who);
    uint32_t n = npl_string_char_count_internal(str);
    for (uint32_t i = 0; i < n; i++) {
        if (npl_string_char_at_internal(str, i) == 0)
            npl_primitive_error(who, "embedded NUL byte in path", v);
    }
    return npl_c_string_internal(str);
}

static NplVal make_str(const char *s, size_t len)
{
    return npl_string_from_utf8((const uint8_t *)s, len, BOX_STRING);
}

#ifdef _WIN32
static wchar_t *utf8_to_wide(const char *text, const char *who)
{
    int needed = MultiByteToWideChar(CP_UTF8, 0, text, -1, NULL, 0);
    if (needed <= 0)
        npl_primitive_error(who, "invalid UTF-8 path",
                            make_str(text, strlen(text)));
    wchar_t *out = (wchar_t *)malloc((size_t)needed * sizeof(wchar_t));
    if (!out) npl_runtime_oom_internal();
    if (MultiByteToWideChar(CP_UTF8, 0, text, -1, out, needed) <= 0) {
        free(out);
        npl_primitive_error(who, "UTF-8 to UTF-16 conversion failed",
                            make_str(text, strlen(text)));
    }
    return out;
}

static NplVal wide_to_npl_string(const wchar_t *text, const char *who)
{
    int needed = WideCharToMultiByte(CP_UTF8, 0, text, -1, NULL, 0, NULL, NULL);
    if (needed <= 0)
        npl_primitive_error(who, "UTF-16 to UTF-8 conversion failed", npl_false());
    char *buf = (char *)malloc((size_t)needed);
    if (!buf) npl_runtime_oom_internal();
    if (WideCharToMultiByte(CP_UTF8, 0, text, -1, buf, needed, NULL, NULL) <= 0) {
        free(buf);
        npl_primitive_error(who, "UTF-16 to UTF-8 conversion failed", npl_false());
    }
    for (char *p = buf; *p; p++) {
        if (*p == '\\') *p = '/';
    }
    NplVal s = make_str(buf, strlen(buf));
    free(buf);
    return s;
}

static int64_t filetime_to_unix_sec(FILETIME ft)
{
    uint64_t ticks = ((uint64_t)ft.dwHighDateTime << 32) | (uint64_t)ft.dwLowDateTime;
    const uint64_t epoch_diff = 116444736000000000ULL;
    if (ticks < epoch_diff) return 0;
    return (int64_t)((ticks - epoch_diff) / 10000000ULL);
}
#endif

/* Returns #(type-sym size mode mtime atime ctime) or #f if not found. */
static NplVal stat_impl(NplVal path_val, int follow, const char *who)
{
    char *path = require_path(path_val, who);
#ifdef _WIN32
    npl_cleanup_push(free, path);
    wchar_t *wpath = utf8_to_wide(path, who);
    free(path);
    npl_cleanup_pop();
    WIN32_FILE_ATTRIBUTE_DATA data;
    npl_gc_block_begin();
    BOOL ok = GetFileAttributesExW(wpath, GetFileExInfoStandard, &data);
    npl_gc_block_end();
    free(wpath);
    if (!ok) {
        DWORD err = GetLastError();
        if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND ||
            err == ERROR_INVALID_NAME || err == ERROR_DELETE_PENDING)
            return npl_false();
        char msg[96];
        snprintf(msg, sizeof(msg), "GetFileAttributesExW failed (win32 error %lu)",
                 (unsigned long)err);
        npl_primitive_error(who, msg, path_val);
    }
    const char *kind = "file";
    if (!follow && (data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT))
        kind = "symlink";
    else if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
        kind = "directory";
    int64_t size = ((int64_t)data.nFileSizeHigh << 32) | (int64_t)data.nFileSizeLow;
    int64_t mode = (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? 0755 : 0644;
    if (data.dwFileAttributes & FILE_ATTRIBUTE_READONLY) mode &= ~0222;
    int64_t mtime = filetime_to_unix_sec(data.ftLastWriteTime);
    int64_t atime = filetime_to_unix_sec(data.ftLastAccessTime);
    int64_t ctime = filetime_to_unix_sec(data.ftCreationTime);
#else
    struct stat st;
    npl_gc_block_begin();
    int rc = follow ? stat(path, &st) : lstat(path, &st);
    npl_gc_block_end();
    free(path);
    if (rc != 0) {
        if (errno == ENOENT || errno == ENOTDIR) return npl_false();
        npl_primitive_error(who, strerror(errno), path_val);
    }
    const char *kind = "other";
    if (S_ISREG(st.st_mode)) kind = "file";
    else if (S_ISDIR(st.st_mode)) kind = "directory";
    else if (S_ISLNK(st.st_mode)) kind = "symlink";
    else if (S_ISFIFO(st.st_mode)) kind = "fifo";
    else if (S_ISSOCK(st.st_mode)) kind = "socket";
    int64_t size = (int64_t)st.st_size;
    int64_t mode = (int64_t)(st.st_mode & 07777);
    int64_t mtime = (int64_t)st.st_mtime;
    int64_t atime = (int64_t)st.st_atime;
    int64_t ctime = (int64_t)st.st_ctime;
#endif
    NplVal kind_sym = npl_symbol(kind, (uint32_t)strlen(kind));
    NplVal elems[6] = {
        kind_sym,
        npl_fixnum(size),
        npl_fixnum(mode),
        npl_fixnum(mtime),
        npl_fixnum(atime),
        npl_fixnum(ctime)
    };
    return npl_make_vector(6, elems);
}

NplVal npl_fs_stat(NplVal path_val)  { return stat_impl(path_val, 1, "fs-stat"); }
NplVal npl_fs_lstat(NplVal path_val) { return stat_impl(path_val, 0, "fs-lstat"); }

static void fs_cleanup_dir(void *arg)
{
#ifdef _WIN32
    FindClose((HANDLE)arg);
#else
    closedir((DIR *)arg);
#endif
}

NplVal npl_fs_listdir(NplVal path_val)
{
    char *path = require_path(path_val, "fs-list-directory");
    NplVal result = npl_nil();
    npl_gc_root(&result);
#ifdef _WIN32
    size_t plen = strlen(path);
    char *pattern = (char *)malloc(plen + 4);
    if (!pattern) { free(path); npl_gc_unroot(&result); npl_runtime_oom_internal(); }
    memcpy(pattern, path, plen);
    free(path);
    if (plen > 0 && pattern[plen - 1] != '/' && pattern[plen - 1] != '\\')
        pattern[plen++] = '/';
    pattern[plen++] = '*';
    pattern[plen] = '\0';
    npl_cleanup_push(free, pattern);
    wchar_t *wpat = utf8_to_wide(pattern, "fs-list-directory");
    free(pattern);
    npl_cleanup_pop();
    WIN32_FIND_DATAW fd;
    npl_gc_block_begin();
    HANDLE h = FindFirstFileW(wpat, &fd);
    npl_gc_block_end();
    free(wpat);
    if (h == INVALID_HANDLE_VALUE) {
        npl_gc_unroot(&result);
        npl_primitive_error("fs-list-directory", "cannot open directory", path_val);
    }
    npl_cleanup_push(fs_cleanup_dir, h);
    do {
        if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0)
            continue;
        NplVal name = wide_to_npl_string(fd.cFileName, "fs-list-directory");
        result = npl_cons(name, result);
        npl_safepoint_poll();
    } while (FindNextFileW(h, &fd));
    npl_cleanup_pop();
    FindClose(h);
#else
    npl_gc_block_begin();
    DIR *dir = opendir(path);
    npl_gc_block_end();
    free(path);
    if (!dir) {
        npl_gc_unroot(&result);
        npl_primitive_error("fs-list-directory", strerror(errno), path_val);
    }
    npl_cleanup_push(fs_cleanup_dir, dir);
    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0)
            continue;
        NplVal name = make_str(ent->d_name, strlen(ent->d_name));
        result = npl_cons(name, result);
        npl_safepoint_poll();
    }
    npl_cleanup_pop();
    closedir(dir);
#endif
    npl_gc_unroot(&result);
    return result;
}

NplVal npl_fs_mkdir(NplVal path_val, NplVal mode_val)
{
    char *path = require_path(path_val, "fs-make-directory");
    int mode = npl_is_fixnum(mode_val) ? (int)npl_fixnum_value(mode_val) : 0755;
#ifdef _WIN32
    (void)mode;
    npl_cleanup_push(free, path);
    wchar_t *wpath = utf8_to_wide(path, "fs-make-directory");
    free(path);
    npl_cleanup_pop();
    npl_gc_block_begin();
    BOOL ok = CreateDirectoryW(wpath, NULL);
    npl_gc_block_end();
    free(wpath);
    if (!ok)
        npl_primitive_error("fs-make-directory", "CreateDirectoryW failed", path_val);
#else
    npl_gc_block_begin();
    int rc = mkdir(path, (mode_t)mode);
    npl_gc_block_end();
    free(path);
    if (rc != 0)
        npl_primitive_error("fs-make-directory", strerror(errno), path_val);
#endif
    return npl_unspecified();
}

NplVal npl_fs_rmdir(NplVal path_val)
{
    char *path = require_path(path_val, "fs-remove-directory");
#ifdef _WIN32
    npl_cleanup_push(free, path);
    wchar_t *wpath = utf8_to_wide(path, "fs-remove-directory");
    free(path);
    npl_cleanup_pop();
    npl_gc_block_begin();
    BOOL ok = RemoveDirectoryW(wpath);
    npl_gc_block_end();
    free(wpath);
    if (!ok)
        npl_primitive_error("fs-remove-directory", "RemoveDirectoryW failed", path_val);
#else
    npl_gc_block_begin();
    int rc = rmdir(path);
    npl_gc_block_end();
    free(path);
    if (rc != 0)
        npl_primitive_error("fs-remove-directory", strerror(errno), path_val);
#endif
    return npl_unspecified();
}

NplVal npl_fs_unlink(NplVal path_val)
{
    char *path = require_path(path_val, "fs-delete-file");
#ifdef _WIN32
    npl_cleanup_push(free, path);
    wchar_t *wpath = utf8_to_wide(path, "fs-delete-file");
    free(path);
    npl_cleanup_pop();
    npl_gc_block_begin();
    BOOL ok = DeleteFileW(wpath);
    npl_gc_block_end();
    free(wpath);
    if (!ok)
        npl_primitive_error("fs-delete-file", "DeleteFileW failed", path_val);
#else
    npl_gc_block_begin();
    int rc = unlink(path);
    npl_gc_block_end();
    free(path);
    if (rc != 0)
        npl_primitive_error("fs-delete-file", strerror(errno), path_val);
#endif
    return npl_unspecified();
}

NplVal npl_fs_rename(NplVal old_val, NplVal new_val)
{
    char *old_p = require_path(old_val, "fs-rename");
    npl_cleanup_push(free, old_p);
    char *new_p = require_path(new_val, "fs-rename");
    npl_cleanup_push(free, new_p);
#ifdef _WIN32
    wchar_t *wold = utf8_to_wide(old_p, "fs-rename");
    npl_cleanup_push(free, wold);
    wchar_t *wnew = utf8_to_wide(new_p, "fs-rename");
    npl_cleanup_pop(); /* wold */
    npl_cleanup_pop(); /* new_p */
    npl_cleanup_pop(); /* old_p */
    free(old_p);
    free(new_p);
    npl_gc_block_begin();
    BOOL ok = MoveFileExW(wold, wnew, MOVEFILE_REPLACE_EXISTING);
    npl_gc_block_end();
    free(wold);
    free(wnew);
    if (!ok)
        npl_primitive_error("fs-rename", "MoveFileExW failed", old_val);
#else
    npl_gc_block_begin();
    int rc = rename(old_p, new_p);
    npl_gc_block_end();
    npl_cleanup_pop(); /* new_p */
    npl_cleanup_pop(); /* old_p */
    free(old_p);
    free(new_p);
    if (rc != 0)
        npl_primitive_error("fs-rename", strerror(errno), old_val);
#endif
    return npl_unspecified();
}

NplVal npl_fs_symlink(NplVal target_val, NplVal link_val)
{
    char *target = require_path(target_val, "fs-symlink");
    npl_cleanup_push(free, target);
    char *linkp = require_path(link_val, "fs-symlink");
    npl_cleanup_push(free, linkp);
#ifdef _WIN32
    wchar_t *wt = utf8_to_wide(target, "fs-symlink");
    npl_cleanup_push(free, wt);
    wchar_t *wl = utf8_to_wide(linkp, "fs-symlink");
    npl_cleanup_pop(); /* wt */
    npl_cleanup_pop(); /* linkp */
    npl_cleanup_pop(); /* target */
    free(target);
    free(linkp);
    DWORD attrs = GetFileAttributesW(wt);
    DWORD flags = SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE;
    if (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY))
        flags |= SYMBOLIC_LINK_FLAG_DIRECTORY;
    npl_gc_block_begin();
    BOOLEAN ok = CreateSymbolicLinkW(wl, wt, flags);
    npl_gc_block_end();
    free(wt);
    free(wl);
    if (!ok)
        npl_primitive_error("fs-symlink", "CreateSymbolicLinkW failed", link_val);
#else
    npl_gc_block_begin();
    int rc = symlink(target, linkp);
    npl_gc_block_end();
    npl_cleanup_pop(); /* linkp */
    npl_cleanup_pop(); /* target */
    free(target);
    free(linkp);
    if (rc != 0)
        npl_primitive_error("fs-symlink", strerror(errno), link_val);
#endif
    return npl_unspecified();
}

NplVal npl_fs_readlink(NplVal path_val)
{
    char *path = require_path(path_val, "fs-readlink");
#ifdef _WIN32
    npl_cleanup_push(free, path);
    wchar_t *wpath = utf8_to_wide(path, "fs-readlink");
    free(path);
    npl_cleanup_pop();
    /* GetFinalPathNameByHandleW resolves the link, so it fails on a dangling
     * target and otherwise reports the destination rather than what the link
     * stores. Ask the filesystem for the reparse point itself, the way
     * readlink() does on POSIX. */
    npl_gc_block_begin();
    HANDLE h = CreateFileW(wpath, 0, FILE_SHARE_READ | FILE_SHARE_WRITE |
                           FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                           FILE_FLAG_BACKUP_SEMANTICS |
                               FILE_FLAG_OPEN_REPARSE_POINT,
                           NULL);
    npl_gc_block_end();
    free(wpath);
    if (h == INVALID_HANDLE_VALUE)
        npl_primitive_error("fs-readlink", "CreateFileW failed", path_val);
    char buf[16 * 1024];
    DWORD returned = 0;
    npl_gc_block_begin();
    BOOL ok = DeviceIoControl(h, FSCTL_GET_REPARSE_POINT, NULL, 0, buf,
                              (DWORD)sizeof(buf), &returned, NULL);
    npl_gc_block_end();
    CloseHandle(h);
    if (!ok)
        npl_primitive_error("fs-readlink", "not a symbolic link", path_val);
    {
        NplReparseDataBuffer *reparse = (NplReparseDataBuffer *)(void *)buf;
        WCHAR *base;
        USHORT print_offset, print_length;
        if (reparse->ReparseTag == IO_REPARSE_TAG_SYMLINK) {
            base = reparse->Data.SymbolicLinkReparseBuffer.PathBuffer;
            print_offset = reparse->Data.SymbolicLinkReparseBuffer.PrintNameOffset;
            print_length = reparse->Data.SymbolicLinkReparseBuffer.PrintNameLength;
        } else if (reparse->ReparseTag == IO_REPARSE_TAG_MOUNT_POINT) {
            base = reparse->Data.MountPointReparseBuffer.PathBuffer;
            print_offset = reparse->Data.MountPointReparseBuffer.PrintNameOffset;
            print_length = reparse->Data.MountPointReparseBuffer.PrintNameLength;
        } else {
            npl_primitive_error("fs-readlink", "not a symbolic link", path_val);
            return npl_false();
        }
        /* The print name is what a user sees; a junction may carry only the
         * substitute name. Both are byte offsets into PathBuffer. */
        if (print_length == 0) {
            if (reparse->ReparseTag == IO_REPARSE_TAG_SYMLINK) {
                print_offset =
                    reparse->Data.SymbolicLinkReparseBuffer.SubstituteNameOffset;
                print_length =
                    reparse->Data.SymbolicLinkReparseBuffer.SubstituteNameLength;
            } else {
                print_offset =
                    reparse->Data.MountPointReparseBuffer.SubstituteNameOffset;
                print_length =
                    reparse->Data.MountPointReparseBuffer.SubstituteNameLength;
            }
        }
        {
            WCHAR *target = base + print_offset / (USHORT)sizeof(WCHAR);
            USHORT chars = (USHORT)(print_length / sizeof(WCHAR));
            /* A reparse point stores its target with a \??\ prefix; POSIX
             * callers expect the stored target. */
            if (chars > 4 && target[0] == L'\\' && target[1] == L'?' &&
                target[2] == L'?' && target[3] == L'\\') {
                target += 4;
                chars = (USHORT)(chars - 4);
            }
            wchar_t *copy = (wchar_t *)malloc(((size_t)chars + 1) *
                                              sizeof(wchar_t));
            if (!copy) npl_runtime_oom_internal();
            npl_cleanup_push(free, copy);
            memcpy(copy, target, (size_t)chars * sizeof(wchar_t));
            copy[chars] = L'\0';
            NplVal s = wide_to_npl_string(copy, "fs-readlink");
            npl_cleanup_pop();
            free(copy);
            return s;
        }
    }
#else
    /* readlink truncates silently when the buffer is too small, so a target
     * longer than the initial size came back cut off and looked complete. A
     * full buffer means "ask again with a bigger one". */
    npl_cleanup_push(free, path);
    size_t capacity = 256;
    for (;;) {
        char *buf = (char *)malloc(capacity);
        if (!buf) {
            npl_cleanup_pop();
            free(path);
            npl_runtime_oom_internal();
        }
        npl_cleanup_push(free, buf);
        npl_gc_block_begin();
        ssize_t n = readlink(path, buf, capacity);
        int saved = errno;
        npl_gc_block_end();
        if (n < 0) {
            /* Pop only this frame. release_to(0) would also run every cleanup
             * an outer C caller is holding, turning "not a symlink" into a
             * use-after-free in that caller. */
            npl_cleanup_pop();
            free(buf);
            npl_cleanup_pop();
            free(path);
            errno = saved;
            npl_primitive_error("fs-readlink", strerror(errno), path_val);
        }
        if ((size_t)n < capacity) {
            NplVal s = make_str(buf, (size_t)n);
            npl_cleanup_pop();
            free(buf);
            npl_cleanup_pop();
            free(path);
            return s;
        }
        npl_cleanup_pop();
        free(buf);
        if (capacity >= ((size_t)1 << 20)) {
            npl_cleanup_pop();
            free(path);
            npl_primitive_error("fs-readlink", "link target is too long",
                                path_val);
        }
        capacity *= 2;
    }
#endif
}

NplVal npl_fs_realpath(NplVal path_val)
{
    char *path = require_path(path_val, "fs-realpath");
#ifdef _WIN32
    npl_cleanup_push(free, path);
    wchar_t *wpath = utf8_to_wide(path, "fs-realpath");
    free(path);
    npl_cleanup_pop();
    /* GetFullPathNameW only joins the components; it neither requires the
     * path to exist nor follows a reparse point, so it answered a path that
     * stat cannot see. Open the file and ask for its final path, which is
     * what realpath(3) guarantees. */
    HANDLE h = CreateFileW(wpath, 0, FILE_SHARE_READ | FILE_SHARE_WRITE |
                           FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                           FILE_FLAG_BACKUP_SEMANTICS, NULL);
    free(wpath);
    if (h == INVALID_HANDLE_VALUE)
        npl_primitive_error("fs-realpath", "path does not exist", path_val);
    wchar_t buf[32 * 1024];
    DWORD len = GetFinalPathNameByHandleW(h, buf,
                                          (DWORD)(sizeof(buf) / sizeof(buf[0])),
                                          FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    CloseHandle(h);
    if (len == 0 || len >= sizeof(buf) / sizeof(buf[0]))
        npl_primitive_error("fs-realpath", "GetFinalPathNameByHandleW failed",
                            path_val);
    {
        const wchar_t *p = buf;
        if (wcsncmp(p, L"\\\\?\\", 4) == 0) p += 4;
        return wide_to_npl_string(p, "fs-realpath");
    }
#else
    char *resolved = realpath(path, NULL);
    free(path);
    if (!resolved)
        npl_primitive_error("fs-realpath", strerror(errno), path_val);
    NplVal s = make_str(resolved, strlen(resolved));
    free(resolved);
    return s;
#endif
}

NplVal npl_fs_chmod(NplVal path_val, NplVal mode_val)
{
    char *path = require_path(path_val, "fs-chmod");
    if (!npl_is_fixnum(mode_val)) {
        free(path);
        npl_primitive_error("fs-chmod", "expected integer mode", mode_val);
    }
    int mode = (int)npl_fixnum_value(mode_val);
#ifdef _WIN32
    npl_cleanup_push(free, path);
    wchar_t *wpath = utf8_to_wide(path, "fs-chmod");
    free(path);
    npl_cleanup_pop();
    DWORD attrs = GetFileAttributesW(wpath);
    if (attrs == INVALID_FILE_ATTRIBUTES) {
        free(wpath);
        npl_primitive_error("fs-chmod", "GetFileAttributesW failed", path_val);
    }
    if ((mode & 0200) == 0) attrs |= FILE_ATTRIBUTE_READONLY;
    else attrs &= ~(DWORD)FILE_ATTRIBUTE_READONLY;
    npl_gc_block_begin();
    BOOL ok = SetFileAttributesW(wpath, attrs);
    npl_gc_block_end();
    free(wpath);
    if (!ok)
        npl_primitive_error("fs-chmod", "SetFileAttributesW failed", path_val);
#else
    npl_gc_block_begin();
    int rc = chmod(path, (mode_t)mode);
    npl_gc_block_end();
    free(path);
    if (rc != 0)
        npl_primitive_error("fs-chmod", strerror(errno), path_val);
#endif
    return npl_unspecified();
}

NplVal npl_fs_cwd(void)
{
#ifdef _WIN32
    DWORD len = GetCurrentDirectoryW(0, NULL);
    if (len == 0)
        npl_primitive_error("fs-current-directory", "GetCurrentDirectoryW failed",
                            npl_false());
    wchar_t *buf = (wchar_t *)malloc((size_t)(len + 1) * sizeof(wchar_t));
    if (!buf) npl_runtime_oom_internal();
    if (GetCurrentDirectoryW(len + 1, buf) == 0) {
        free(buf);
        npl_primitive_error("fs-current-directory", "GetCurrentDirectoryW failed",
                            npl_false());
    }
    NplVal s = wide_to_npl_string(buf, "fs-current-directory");
    free(buf);
    return s;
#else
    char buf[4096];
    if (!getcwd(buf, sizeof(buf)))
        npl_primitive_error("fs-current-directory", strerror(errno), npl_false());
    return make_str(buf, strlen(buf));
#endif
}

NplVal npl_fs_chdir(NplVal path_val)
{
    char *path = require_path(path_val, "fs-change-directory!");
#ifdef _WIN32
    npl_cleanup_push(free, path);
    wchar_t *wpath = utf8_to_wide(path, "fs-change-directory!");
    free(path);
    npl_cleanup_pop();
    npl_gc_block_begin();
    BOOL ok = SetCurrentDirectoryW(wpath);
    npl_gc_block_end();
    free(wpath);
    if (!ok)
        npl_primitive_error("fs-change-directory!", "SetCurrentDirectoryW failed",
                            path_val);
#else
    npl_gc_block_begin();
    int rc = chdir(path);
    npl_gc_block_end();
    free(path);
    if (rc != 0)
        npl_primitive_error("fs-change-directory!", strerror(errno), path_val);
#endif
    return npl_unspecified();
}
