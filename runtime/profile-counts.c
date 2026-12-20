/* Execution counts, independent of diag.c's sampling profiler. */
#include "npl.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef _WIN32
#include <process.h>
#define getpid _getpid
#else
#include <unistd.h>
#endif

typedef struct ProfileSite {
    struct ProfileSite *next;
    char *path, *hash, *kind;
    int64_t line, column;
    uint64_t key;
    uint32_t handle;
    unsigned arms;
    uint64_t hits[];
} ProfileSite;

/* Cold registry operations only. Sites live until process exit so probes
   can operate on their counters without locking or allocating. */
static ProfileSite *sites;
static unsigned registry_lock;
static const char *backend;
enum { PROFILE_PAGE_SIZE = 1024, PROFILE_PAGE_COUNT = 65536 };
static ProfileSite ***site_pages;
static uint32_t site_count;
static ProfileSite ***native_site_pages;
static uint32_t native_site_count;
static ProfileSite **site_index;
static size_t index_capacity;

static void lock_registry(void)
{
    while (__atomic_exchange_n(&registry_lock, 1, __ATOMIC_ACQUIRE)) {}
}

static void unlock_registry(void)
{
    __atomic_store_n(&registry_lock, 0, __ATOMIC_RELEASE);
}

static void profile_json_string(FILE *out, const char *str)
{
    fputc('"', out);
    for (const unsigned char *p = (const unsigned char *)str; *p; ++p) {
        if (*p == '"' || *p == '\\') fprintf(out, "\\%c", *p);
        else if (*p < 32) fprintf(out, "\\u%04x", (unsigned)*p);
        else fputc(*p, out);
    }
    fputc('"', out);
}

static size_t render_path(char *dst, const char *pattern, const char *pid, const char *stamp)
{
    size_t size = 0;
    for (const char *p = pattern; *p; ++p) {
        const char *part = NULL;
        if (*p == '%' && p[1] == 'p') part = pid;
        if (*p == '%' && p[1] == 't') part = stamp;
        if (part) {
            size_t len = strlen(part);
            if (dst) memcpy(dst + size, part, len);
            size += len;
            ++p;
        } else {
            if (dst) dst[size] = *p;
            ++size;
        }
    }
    if (dst) dst[size] = 0;
    return size + 1;
}

static char *profile_output_path(void)
{
    const char *pattern = getenv("NPL_PROFILE_OUT");
    if (!pattern || !*pattern) pattern = "npl-%p.nplprofraw";
    char pid[32], stamp[32];
    snprintf(pid, sizeof pid, "%ld", (long)getpid());
    snprintf(stamp, sizeof stamp, "%lld", (long long)time(NULL));
    char *path = malloc(render_path(NULL, pattern, pid, stamp));
    if (path) render_path(path, pattern, pid, stamp);
    return path;
}

static int compare_sites(const void *left, const void *right)
{
    const ProfileSite *a = *(ProfileSite *const *)left;
    const ProfileSite *b = *(ProfileSite *const *)right;
    int order = strcmp(a->path, b->path);
    if (order) return order;
    if (a->line != b->line) return a->line < b->line ? -1 : 1;
    if (a->column != b->column) return a->column < b->column ? -1 : 1;
    return strcmp(a->kind, b->kind);
}

static uint64_t profile_hits(const ProfileSite *site, unsigned arm)
{
    return __atomic_load_n(&site->hits[arm], __ATOMIC_RELAXED);
}

static uint64_t key_part(uint64_t key, const char *part)
{
    for (const unsigned char *p = (const unsigned char *)part; *p; ++p)
        key = (key ^ *p) * UINT64_C(1099511628211);
    return key;
}

static void grow_index(uint32_t count)
{
    if (count < index_capacity / 2) return;
    size_t capacity = index_capacity ? index_capacity * 2 : 1024;
    ProfileSite **next = calloc(capacity, sizeof *next);
    if (!next) abort();
    for (size_t i = 0; i < index_capacity; ++i) {
        ProfileSite *site = site_index[i];
        if (!site) continue;
        size_t slot = site->key & (capacity - 1);
        while (next[slot]) slot = (slot + 1) & (capacity - 1);
        next[slot] = site;
    }
    free(site_index);
    site_index = next;
    index_capacity = capacity;
}

static void write_category(FILE *out, ProfileSite **rows, size_t count, int category)
{
    int first = 1;
    for (size_t i = 0; i < count; ++i) {
        const ProfileSite *s = rows[i];
        int c = strcmp(s->kind, "line") == 0 ? 0 : s->kind[0] == '?' ? 2 : 1;
        if (c != category) continue;
        if (!first) fputc(',', out);
        first = 0;
        if (c == 0) {
            fprintf(out, "\"%" PRId64 "\":%" PRIu64, s->line, profile_hits(s, 0));
        } else {
            fprintf(out, "\"%" PRId64 ":%" PRId64 ":%s\":{\"line\":%" PRId64
                         ",\"col\":%" PRId64 ",\"kind\":",
                    s->line, s->column, s->kind + (c == 2), s->line, s->column);
            profile_json_string(out, s->kind + (c == 2));
            if (c == 2) fprintf(out, ",\"true\":%" PRIu64 ",\"false\":%" PRIu64 "}",
                                profile_hits(s, 1), profile_hits(s, 0));
            else {
                fputs(",\"arms\":[", out);
                for (unsigned arm = 0; arm < s->arms; ++arm) {
                    if (arm) fputc(',', out);
                    fprintf(out, "%" PRIu64, profile_hits(s, arm));
                }
                fputs("]}", out);
            }
        }
    }
}

static void write_profile(FILE *out, ProfileSite **rows, size_t count)
{
    fprintf(out, "{\"version\":1,\"backend\":\"%s\",\"pid\":%ld,\"modules\":{",
            backend, (long)getpid());
    for (size_t i = 0, end; i < count; i = end) {
        for (end = i + 1; end < count && !strcmp(rows[i]->path, rows[end]->path); ++end) {
            if (strcmp(rows[i]->hash, rows[end]->hash)) {
                fprintf(stderr, "npl profiling: source changed during execution: %s\n", rows[i]->path);
                abort();
            }
        }
        if (i) fputc(',', out);
        profile_json_string(out, rows[i]->path);
        fputs(":{\"source_hash\":", out);
        profile_json_string(out, rows[i]->hash);
        fputs(",\"lines\":{", out);
        write_category(out, rows + i, end - i, 0);
        fputs("},\"branches\":{", out);
        write_category(out, rows + i, end - i, 1);
        fputs("},\"conditions\":{", out);
        write_category(out, rows + i, end - i, 2);
        fputs("}}", out);
    }
    fputs("}}\n", out);
}

void npl_profile_flush_on_exit(void)
{
    lock_registry();
    static int flushed;
    if (!backend || flushed) {
        unlock_registry();
        return;
    }
    flushed = 1;
    size_t count = 0, i = 0;
    for (ProfileSite *s = sites; s; s = s->next) ++count;
    ProfileSite **rows = malloc((count ? count : 1) * sizeof *rows);
    char *path = profile_output_path();
    FILE *out = rows && path ? fopen(path, "wb") : NULL;
    int failed = out == NULL;
    if (out) {
        for (ProfileSite *s = sites; s; s = s->next) rows[i++] = s;
        qsort(rows, count, sizeof *rows, compare_sites);
        write_profile(out, rows, count);
        failed = ferror(out);
        if (fclose(out) || failed) {
            failed = 1;
            fprintf(stderr, "npl profiling: could not finish %s\n", path);
            remove(path);
        }
    } else {
        fprintf(stderr, "npl profiling: could not open %s\n", path ? path : "output");
    }
    free(path);
    free(rows);
    unlock_registry();
    const char *required = getenv("NPL_PROFILE_REQUIRED");
    if (failed && required && !strcmp(required, "1")) {
        fflush(stdout);
        fflush(stderr);
        _Exit(EXIT_FAILURE);
    }
}

NplVal npl_profile_start(NplVal interpreted)
{
    const char *enabled = getenv("NPL_ENABLE_PROFILING");
    if (enabled ? strcmp(enabled, "1") != 0 : interpreted == npl_false())
        return npl_unspecified();
    lock_registry();
    if (!backend) {
        if (atexit(npl_profile_flush_on_exit)) abort();
        site_pages = calloc(PROFILE_PAGE_COUNT, sizeof *site_pages);
        if (!site_pages) abort();
        backend = interpreted == npl_false() ? "nplc" : "npli";
    }
    unlock_registry();
    return npl_unspecified();
}

static char *profile_string(NplVal value)
{
    return npl_c_string_internal(npl_require_bytes_internal(value, "profile"));
}

NplVal npl_profile_register(NplVal path, NplVal hash, NplVal kind,
                            NplVal line, NplVal column, NplVal arm_count)
{
    lock_registry();
    int enabled = backend != NULL;
    unlock_registry();
    if (!enabled) return npl_fixnum(0);
    int64_t arms = npl_fixnum_value(arm_count);
    if (!npl_is_fixnum(arm_count) || arms < 1 || arms > 65536) abort();
    char *p = profile_string(path), *h = profile_string(hash), *k = profile_string(kind);
    int64_t l = npl_fixnum_value(line), c = npl_fixnum_value(column);
    lock_registry();
    uint64_t key = key_part(key_part(UINT64_C(14695981039346656037), p), k);
    key = ((key ^ (uint64_t)l) * UINT64_C(1099511628211) ^ (uint64_t)c)
        * UINT64_C(1099511628211);
    uint32_t id = site_count;
    grow_index(id);
    size_t slot = key & (index_capacity - 1);
    for (ProfileSite *s; (s = site_index[slot]); slot = (slot + 1) & (index_capacity - 1)) {
        if (s->key == key && s->line == l && s->column == c &&
            !strcmp(s->path, p) && !strcmp(s->kind, k)) {
            if (strcmp(s->hash, h) || s->arms != (unsigned)arms) {
                fprintf(stderr, "npl profiling: incompatible probe for %s:%" PRId64 "\n", p, l);
                abort();
            }
            free(p); free(h); free(k);
            unlock_registry();
            return npl_fixnum(s->handle);
        }
    }
    if (id == PROFILE_PAGE_SIZE * PROFILE_PAGE_COUNT) {
        fputs("npl profiling: too many registered probes\n", stderr);
        abort();
    }
    ProfileSite *s = calloc(1, sizeof *s + (size_t)arms * sizeof s->hits[0]);
    if (!s) abort();
    s->path = p; s->hash = h; s->kind = k;
    s->line = l; s->column = c;
    s->arms = (unsigned)arms;
    s->key = key;
    s->handle = id + 1;
    s->next = sites; sites = s;
    site_index[slot] = s;
    if (id % PROFILE_PAGE_SIZE == 0) {
        site_pages[id / PROFILE_PAGE_SIZE] = calloc(PROFILE_PAGE_SIZE, sizeof *site_pages[0]);
        if (!site_pages[id / PROFILE_PAGE_SIZE]) abort();
    }
    site_pages[id / PROFILE_PAGE_SIZE][id % PROFILE_PAGE_SIZE] = s;
    __atomic_store_n(&site_count, id + 1, __ATOMIC_RELEASE);
    unlock_registry();
    return npl_fixnum(id + 1);
}

static void register_native(int64_t index, NplVal handle)
{
    uint32_t site = (uint32_t)npl_fixnum_value(handle);
    if (!site) return;
    lock_registry();
    if (index != native_site_count || index >= PROFILE_PAGE_SIZE * PROFILE_PAGE_COUNT) {
        fputs("npl profiling: invalid native probe order\n", stderr);
        abort();
    }
    if (!native_site_pages) {
        native_site_pages = calloc(PROFILE_PAGE_COUNT, sizeof *native_site_pages);
        if (!native_site_pages) abort();
    }
    uint32_t page = (uint32_t)index / PROFILE_PAGE_SIZE;
    uint32_t slot = (uint32_t)index % PROFILE_PAGE_SIZE;
    if (slot == 0) {
        native_site_pages[page] = calloc(PROFILE_PAGE_SIZE, sizeof *native_site_pages[0]);
        if (!native_site_pages[page]) abort();
    }
    --site;
    native_site_pages[page][slot] = site_pages[site / PROFILE_PAGE_SIZE][site % PROFILE_PAGE_SIZE];
    __atomic_store_n(&native_site_count, (uint32_t)index + 1, __ATOMIC_RELEASE);
    unlock_registry();
}

NplVal npl_profile_register_native_table(NplVal first, NplVal table)
{
    enum { PROFILE_ROW_WIDTH = 6 };
    lock_registry();
    int enabled = backend != NULL;
    unlock_registry();
    if (!enabled) return npl_unspecified();
    int64_t length = npl_fixnum_value(npl_vector_length(table));
    if (length % PROFILE_ROW_WIDTH || !npl_is_fixnum(first) || npl_fixnum_value(first) < 1)
        abort();
    int64_t id = npl_fixnum_value(first) - 1;
    for (int64_t base = 0; base < length; base += PROFILE_ROW_WIDTH) {
        NplVal fields[PROFILE_ROW_WIDTH];
        for (int i = 0; i < PROFILE_ROW_WIDTH; ++i)
            fields[i] = npl_vector_ref(table, npl_fixnum(base + i));
        register_native(id++, npl_profile_register(fields[0], fields[1], fields[2],
                                                   fields[3], fields[4], fields[5]));
    }
    return npl_unspecified();
}

static void profile_increment(NplVal handle, unsigned arm)
{
    if (!npl_is_fixnum(handle)) return;
    int64_t id = npl_fixnum_value(handle);
    if (!id) return;
    int native = id < 0;
    uint64_t index = native ? (uint64_t)(-id - 1) : (uint64_t)(id - 1);
    uint32_t count = native ? __atomic_load_n(&native_site_count, __ATOMIC_ACQUIRE)
                            : __atomic_load_n(&site_count, __ATOMIC_ACQUIRE);
    if (index >= count) return;
    ProfileSite ***pages = native ? native_site_pages : site_pages;
    ProfileSite *site = pages[index / PROFILE_PAGE_SIZE][index % PROFILE_PAGE_SIZE];
    if (arm >= site->arms) return;
    uint64_t old = profile_hits(site, arm);
    while (old != UINT64_MAX &&
           !__atomic_compare_exchange_n(&site->hits[arm], &old, old + 1, 1,
                                        __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {}
}

NplVal npl_profile_hit(NplVal handle)
{
    profile_increment(handle, 0);
    return npl_unspecified();
}

NplVal npl_profile_test(NplVal handle, NplVal value)
{
    profile_increment(handle, value != npl_false());
    return value;
}

NplVal npl_profile_arm(NplVal handle, NplVal arm)
{
    if (npl_is_fixnum(arm) && npl_fixnum_value(arm) >= 0 && npl_fixnum_value(arm) <= 65536)
        profile_increment(handle, (unsigned)npl_fixnum_value(arm));
    return npl_unspecified();
}

NplVal npl_profile_choice(NplVal handle, NplVal yes, NplVal no, NplVal value)
{
    npl_profile_arm(handle, value != npl_false() ? yes : no);
    return value;
}

NplVal npl_profile_source_hash(NplVal text)
{
    char out[32];
    int size = snprintf(out, sizeof out, "fnv64:%016" PRIx64,
                        npl_string_hash_internal(npl_require_bytes_internal(text, "profile")));
    return npl_string_from_utf8((const uint8_t *)out, size, BOX_STRING);
}

NplVal npl_profile_relative(NplVal path)
{
    const char *root_name = getenv("NPL_PROFILE_ROOT");
    if (!root_name || !*root_name) root_name = ".";
    char *name = profile_string(path);
#ifdef _WIN32
    char *root = _fullpath(NULL, root_name, 0), *file = _fullpath(NULL, name, 0);
    if (root) for (char *p = root; *p; ++p) if (*p == '\\') *p = '/';
    if (file) for (char *p = file; *p; ++p) if (*p == '\\') *p = '/';
#else
    char *root = realpath(root_name, NULL), *file = realpath(name, NULL);
#endif
    free(name);
    NplVal result = npl_false();
    if (root && file) {
        size_t len = strlen(root);
        while (len && root[len - 1] == '/') --len;
        if (!strncmp(root, file, len) && file[len] == '/' && file[len + 1])
            result = npl_string_from_utf8((const uint8_t *)file + len + 1,
                                          strlen(file + len + 1), BOX_STRING);
    }
    free(file);
    free(root);
    return result;
}
