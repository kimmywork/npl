/* Minimal C99 JSON parser, builder, and Content-Length frame I/O for DAP. */
#define _POSIX_C_SOURCE 200809L

#include "dap-json.h"
#include <ctype.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <io.h>
#else
#include <unistd.h>
#endif

static char *dup_range(const char *s, size_t n)
{
    char *p = (char *)malloc(n + 1);
    if (!p) return NULL;
    if (n > 0) memcpy(p, s, n);
    p[n] = '\0';
    return p;
}

typedef struct {
    const char *src;
    size_t len;
    size_t pos;
} JsonParser;

static void skip_ws(JsonParser *p)
{
    while (p->pos < p->len) {
        unsigned char c = (unsigned char)p->src[p->pos];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n')
            p->pos++;
        else
            break;
    }
}

static DapJson *new_json(DapJsonKind kind)
{
    DapJson *v = (DapJson *)calloc(1, sizeof(DapJson));
    if (v) v->kind = kind;
    return v;
}

static DapJson *parse_value(JsonParser *p);

static char *parse_raw_string(JsonParser *p)
{
    if (p->pos >= p->len || p->src[p->pos] != '"') return NULL;
    p->pos++;
    DapStrBuf sb;
    dap_sb_init(&sb);
    while (p->pos < p->len) {
        char c = p->src[p->pos++];
        if (c == '"') {
            char *res = sb.data ? sb.data : dup_range("", 0);
            return res;
        }
        if (c == '\\') {
            if (p->pos >= p->len) break;
            char esc = p->src[p->pos++];
            switch (esc) {
                case '"': dap_sb_char(&sb, '"'); break;
                case '\\': dap_sb_char(&sb, '\\'); break;
                case '/': dap_sb_char(&sb, '/'); break;
                case 'b': dap_sb_char(&sb, '\b'); break;
                case 'f': dap_sb_char(&sb, '\f'); break;
                case 'n': dap_sb_char(&sb, '\n'); break;
                case 'r': dap_sb_char(&sb, '\r'); break;
                case 't': dap_sb_char(&sb, '\t'); break;
                case 'u': {
                    if (p->pos + 4 <= p->len) {
                        unsigned code = 0;
                        for (int i = 0; i < 4; i++) {
                            char h = p->src[p->pos++];
                            code <<= 4;
                            if (h >= '0' && h <= '9') code |= (unsigned)(h - '0');
                            else if (h >= 'a' && h <= 'f') code |= (unsigned)(h - 'a' + 10);
                            else if (h >= 'A' && h <= 'F') code |= (unsigned)(h - 'A' + 10);
                        }
                        if (code < 0x80) dap_sb_char(&sb, (char)code);
                        else dap_sb_char(&sb, '?');
                    }
                    break;
                }
                default: dap_sb_char(&sb, esc); break;
            }
        } else {
            dap_sb_char(&sb, c);
        }
    }
    dap_sb_free(&sb);
    return NULL;
}

static DapJson *parse_array(JsonParser *p)
{
    p->pos++; /* '[' */
    DapJson *arr = new_json(DAP_JSON_ARRAY);
    if (!arr) return NULL;
    skip_ws(p);
    if (p->pos < p->len && p->src[p->pos] == ']') {
        p->pos++;
        return arr;
    }
    size_t cap = 0;
    while (p->pos < p->len) {
        DapJson *elem = parse_value(p);
        if (!elem) { dap_json_free(arr); return NULL; }
        if (arr->count == cap) {
            cap = cap ? cap * 2 : 8;
            DapJson **nitems = (DapJson **)realloc(arr->items, cap * sizeof(DapJson *));
            if (!nitems) { dap_json_free(elem); dap_json_free(arr); return NULL; }
            arr->items = nitems;
        }
        arr->items[arr->count++] = elem;
        skip_ws(p);
        if (p->pos < p->len && p->src[p->pos] == ',') {
            p->pos++;
            skip_ws(p);
            continue;
        }
        if (p->pos < p->len && p->src[p->pos] == ']') {
            p->pos++;
            return arr;
        }
        break;
    }
    dap_json_free(arr);
    return NULL;
}

static DapJson *parse_object(JsonParser *p)
{
    p->pos++; /* '{' */
    DapJson *obj = new_json(DAP_JSON_OBJECT);
    if (!obj) return NULL;
    skip_ws(p);
    if (p->pos < p->len && p->src[p->pos] == '}') {
        p->pos++;
        return obj;
    }
    size_t cap = 0;
    while (p->pos < p->len) {
        skip_ws(p);
        char *key = parse_raw_string(p);
        if (!key) { dap_json_free(obj); return NULL; }
        skip_ws(p);
        if (p->pos >= p->len || p->src[p->pos] != ':') {
            free(key);
            dap_json_free(obj);
            return NULL;
        }
        p->pos++;
        DapJson *val = parse_value(p);
        if (!val) {
            free(key);
            dap_json_free(obj);
            return NULL;
        }
        if (obj->count == cap) {
            cap = cap ? cap * 2 : 8;
            char **nkeys = (char **)realloc(obj->keys, cap * sizeof(char *));
            DapJson **nitems = (DapJson **)realloc(obj->items, cap * sizeof(DapJson *));
            if (!nkeys || !nitems) {
                free(key);
                dap_json_free(val);
                if (nkeys) obj->keys = nkeys;
                if (nitems) obj->items = nitems;
                dap_json_free(obj);
                return NULL;
            }
            obj->keys = nkeys;
            obj->items = nitems;
        }
        obj->keys[obj->count] = key;
        obj->items[obj->count] = val;
        obj->count++;
        skip_ws(p);
        if (p->pos < p->len && p->src[p->pos] == ',') {
            p->pos++;
            continue;
        }
        if (p->pos < p->len && p->src[p->pos] == '}') {
            p->pos++;
            return obj;
        }
        break;
    }
    dap_json_free(obj);
    return NULL;
}

static DapJson *parse_value(JsonParser *p)
{
    skip_ws(p);
    if (p->pos >= p->len) return NULL;
    char c = p->src[p->pos];
    if (c == '{') return parse_object(p);
    if (c == '[') return parse_array(p);
    if (c == '"') {
        char *s = parse_raw_string(p);
        if (!s) return NULL;
        DapJson *v = new_json(DAP_JSON_STR);
        if (!v) { free(s); return NULL; }
        v->str_val = s;
        return v;
    }
    if (c == 't' && p->pos + 4 <= p->len && memcmp(p->src + p->pos, "true", 4) == 0) {
        p->pos += 4;
        DapJson *v = new_json(DAP_JSON_BOOL);
        if (v) v->bool_val = 1;
        return v;
    }
    if (c == 'f' && p->pos + 5 <= p->len && memcmp(p->src + p->pos, "false", 5) == 0) {
        p->pos += 5;
        DapJson *v = new_json(DAP_JSON_BOOL);
        if (v) v->bool_val = 0;
        return v;
    }
    if (c == 'n' && p->pos + 4 <= p->len && memcmp(p->src + p->pos, "null", 4) == 0) {
        p->pos += 4;
        return new_json(DAP_JSON_NULL);
    }
    if (c == '-' || isdigit((unsigned char)c)) {
        size_t start = p->pos;
        if (p->src[p->pos] == '-') p->pos++;
        while (p->pos < p->len && (isdigit((unsigned char)p->src[p->pos]) ||
               p->src[p->pos] == '.' || p->src[p->pos] == 'e' ||
               p->src[p->pos] == 'E' || p->src[p->pos] == '+' ||
               p->src[p->pos] == '-')) {
            p->pos++;
        }
        char *num_str = dup_range(p->src + start, p->pos - start);
        if (!num_str) return NULL;
        DapJson *v = new_json(DAP_JSON_NUM);
        if (v) {
            char *end = NULL;
            errno = 0;
            long long iv = strtoll(num_str, &end, 10);
            if (errno == ERANGE || end == num_str) iv = 0;
            v->int_val = (int64_t)iv;
            errno = 0;
            v->num_val = strtod(num_str, NULL);
        }
        free(num_str);
        return v;
    }
    return NULL;
}

DapJson *dap_json_parse(const char *src, size_t len)
{
    if (!src) return NULL;
    JsonParser p = { src, len, 0 };
    return parse_value(&p);
}

void dap_json_free(DapJson *val)
{
    if (!val) return;
    free(val->str_val);
    if (val->keys) {
        for (size_t i = 0; i < val->count; i++) free(val->keys[i]);
        free(val->keys);
    }
    if (val->items) {
        for (size_t i = 0; i < val->count; i++) dap_json_free(val->items[i]);
        free(val->items);
    }
    free(val);
}

const DapJson *dap_json_get(const DapJson *obj, const char *key)
{
    if (!obj || obj->kind != DAP_JSON_OBJECT || !key) return NULL;
    for (size_t i = 0; i < obj->count; i++) {
        if (strcmp(obj->keys[i], key) == 0) return obj->items[i];
    }
    return NULL;
}

const char *dap_json_str(const DapJson *val)
{
    if (!val || val->kind != DAP_JSON_STR) return NULL;
    return val->str_val;
}

int64_t dap_json_i64(const DapJson *val, int64_t def)
{
    if (!val || val->kind != DAP_JSON_NUM) return def;
    return val->int_val;
}

int dap_json_bool(const DapJson *val, int def)
{
    if (!val || val->kind != DAP_JSON_BOOL) return def;
    return val->bool_val;
}

void dap_sb_init(DapStrBuf *sb)
{
    sb->data = NULL;
    sb->len = 0;
    sb->cap = 0;
}

void dap_sb_free(DapStrBuf *sb)
{
    free(sb->data);
    sb->data = NULL;
    sb->len = 0;
    sb->cap = 0;
}

static void sb_grow(DapStrBuf *sb, size_t extra)
{
    if (sb->len + extra + 1 <= sb->cap) return;
    size_t ncap = sb->cap ? sb->cap * 2 : 128;
    while (ncap < sb->len + extra + 1) ncap *= 2;
    char *ndata = (char *)realloc(sb->data, ncap);
    if (!ndata) return;
    sb->data = ndata;
    sb->cap = ncap;
}

void dap_sb_append(DapStrBuf *sb, const char *s, size_t n)
{
    if (!s || n == 0) return;
    sb_grow(sb, n);
    if (sb->len + n + 1 > sb->cap) return;
    memcpy(sb->data + sb->len, s, n);
    sb->len += n;
    sb->data[sb->len] = '\0';
}

void dap_sb_cstr(DapStrBuf *sb, const char *s)
{
    if (s) dap_sb_append(sb, s, strlen(s));
}

void dap_sb_char(DapStrBuf *sb, char c)
{
    sb_grow(sb, 1);
    if (sb->len + 2 > sb->cap) return;
    sb->data[sb->len++] = c;
    sb->data[sb->len] = '\0';
}

void dap_sb_i64(DapStrBuf *sb, int64_t v)
{
    char buf[32];
    int n = snprintf(buf, sizeof(buf), "%lld", (long long)v);
    if (n > 0) dap_sb_append(sb, buf, (size_t)n);
}

void dap_sb_u64(DapStrBuf *sb, uint64_t v)
{
    char buf[32];
    int n = snprintf(buf, sizeof(buf), "%llu", (unsigned long long)v);
    if (n > 0) dap_sb_append(sb, buf, (size_t)n);
}

void dap_sb_json_str(DapStrBuf *sb, const char *s)
{
    dap_sb_char(sb, '"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
            unsigned char c = *p;
            if (c == '"') dap_sb_cstr(sb, "\\\"");
            else if (c == '\\') dap_sb_cstr(sb, "\\\\");
            else if (c == '\n') dap_sb_cstr(sb, "\\n");
            else if (c == '\r') dap_sb_cstr(sb, "\\r");
            else if (c == '\t') dap_sb_cstr(sb, "\\t");
            else if (c < 0x20) {
                char buf[8];
                snprintf(buf, sizeof(buf), "\\u%04x", (unsigned)c);
                dap_sb_cstr(sb, buf);
            } else {
                dap_sb_char(sb, (char)c);
            }
        }
    }
    dap_sb_char(sb, '"');
}

static int read_exact(int fd, char *buf, size_t n)
{
    size_t got = 0;
    while (got < n) {
        ssize_t r = read(fd, buf + got, n - got);
        if (r < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (r == 0) return -1;
        got += (size_t)r;
    }
    return 0;
}

int dap_io_read_frame(int fd, char **out_body, size_t *out_len)
{
    char hdr[4096];
    size_t hlen = 0;
    size_t content_len = 0;
    int found_cl = 0;

    while (hlen + 1 < sizeof(hdr)) {
        char c;
        ssize_t r = read(fd, &c, 1);
        if (r < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (r == 0) return -1;
        hdr[hlen++] = c;
        hdr[hlen] = '\0';
        if (hlen >= 4 && memcmp(hdr + hlen - 4, "\r\n\r\n", 4) == 0)
            break;
        if (hlen >= 2 && memcmp(hdr + hlen - 2, "\n\n", 2) == 0)
            break;
    }
    const char *p = hdr;
    while (*p) {
        if ((p == hdr || p[-1] == '\n') &&
            (strncmp(p, "Content-Length:", 15) == 0 || strncmp(p, "content-length:", 15) == 0)) {
            content_len = (size_t)strtoul(p + 15, NULL, 10);
            found_cl = 1;
        }
        p++;
    }
    if (!found_cl || content_len > (16u << 20)) return -1;
    char *body = (char *)malloc(content_len + 1);
    if (!body) return -1;
    if (read_exact(fd, body, content_len) != 0) {
        free(body);
        return -1;
    }
    body[content_len] = '\0';
    *out_body = body;
    *out_len = content_len;
    return 0;
}

int dap_io_write_frame(int fd, const char *body, size_t len)
{
    char hdr[64];
    int hlen = snprintf(hdr, sizeof(hdr), "Content-Length: %zu\r\n\r\n", len);
    if (hlen <= 0) return -1;
    size_t sent = 0;
    while (sent < (size_t)hlen) {
        ssize_t w = write(fd, hdr + sent, (size_t)hlen - sent);
        if (w < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        sent += (size_t)w;
    }
    sent = 0;
    while (sent < len) {
        ssize_t w = write(fd, body + sent, len - sent);
        if (w < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        sent += (size_t)w;
    }
    return 0;
}
