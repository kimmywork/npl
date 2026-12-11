/* Minimal C99 JSON parser, builder, and Content-Length frame I/O for DAP. */
#ifndef NPL_DAP_JSON_H
#define NPL_DAP_JSON_H

#include <stddef.h>
#include <stdint.h>

typedef enum {
    DAP_JSON_NULL = 0,
    DAP_JSON_BOOL,
    DAP_JSON_NUM,
    DAP_JSON_STR,
    DAP_JSON_ARRAY,
    DAP_JSON_OBJECT
} DapJsonKind;

typedef struct DapJson DapJson;

struct DapJson {
    DapJsonKind kind;
    int bool_val;
    int64_t int_val;
    double num_val;
    char *str_val;
    char **keys;
    DapJson **items;
    size_t count;
};

DapJson *dap_json_parse(const char *src, size_t len);
void dap_json_free(DapJson *val);

const DapJson *dap_json_get(const DapJson *obj, const char *key);
const char *dap_json_str(const DapJson *val);
int64_t dap_json_i64(const DapJson *val, int64_t def);
int dap_json_bool(const DapJson *val, int def);

typedef struct DapStrBuf {
    char *data;
    size_t len;
    size_t cap;
} DapStrBuf;

void dap_sb_init(DapStrBuf *sb);
void dap_sb_free(DapStrBuf *sb);
void dap_sb_append(DapStrBuf *sb, const char *s, size_t n);
void dap_sb_cstr(DapStrBuf *sb, const char *s);
void dap_sb_char(DapStrBuf *sb, char c);
void dap_sb_i64(DapStrBuf *sb, int64_t v);
void dap_sb_u64(DapStrBuf *sb, uint64_t v);
void dap_sb_json_str(DapStrBuf *sb, const char *s);

int dap_io_readable(int fd, int stop_fd);
int dap_io_read_frame(int fd, int stop_fd, char **out_body, size_t *out_len);
int dap_io_write_frame(int fd, int stop_fd, int socket_fd, const char *body, size_t len);

#endif /* NPL_DAP_JSON_H */
