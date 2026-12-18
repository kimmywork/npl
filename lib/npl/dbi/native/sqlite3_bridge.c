/*
 * sqlite3_bridge.c — Bundled SQLite3 C bridge for (npl dbi sqlite3).
 *
 * Compiled together with the official SQLite3 amalgamation (sqlite3.c) into
 * self-contained libnpl_sqlite3.{a,so} so users need zero external dependencies.
 */
#include "npl.h"
#include "sqlite3.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static sqlite3 *require_db(NplVal val, const char *who)
{
    void *ptr = npl_pointer_address(val, who);
    if (!ptr) npl_primitive_error(who, "closed or null SQLite3 database handle", val);
    return (sqlite3 *)ptr;
}

static sqlite3_stmt *require_stmt(NplVal val, const char *who)
{
    void *ptr = npl_pointer_address(val, who);
    if (!ptr) npl_primitive_error(who, "finalized or null SQLite3 statement handle", val);
    return (sqlite3_stmt *)ptr;
}

static void raise_sqlite_error(const char *who, sqlite3 *db, const char *fallback)
{
    const char *msg = (db && sqlite3_errmsg(db)) ? sqlite3_errmsg(db) : fallback;
    npl_primitive_error(who, msg ? msg : "SQLite3 error", npl_false());
}

NplVal npl_sqlite3_available(NplVal ignored)
{
    (void)ignored;
    return npl_true();
}

NplVal npl_sqlite3_version(NplVal ignored)
{
    (void)ignored;
    const char *v = sqlite3_libversion();
    return npl_string_from_utf8((const uint8_t *)v, strlen(v), BOX_STRING);
}

NplVal npl_sqlite3_open(NplVal path_val)
{
    npl_ffi_check_string(path_val, "sqlite3-open");
    char *path = npl_ffi_copy_string(path_val);
    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(
        path, &db,
        SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
        NULL);
    npl_ffi_free(path);
    if (rc != SQLITE_OK) {
        char msg[256];
        const char *err = db ? sqlite3_errmsg(db) : sqlite3_errstr(rc);
        snprintf(msg, sizeof(msg), "%s", err ? err : "sqlite3_open_v2 failed");
        if (db) sqlite3_close(db);
        npl_primitive_error("sqlite3-open", msg, path_val);
    }
    sqlite3_extended_result_codes(db, 1);
    return npl_pointer(db);
}

NplVal npl_sqlite3_close(NplVal db_val)
{
    void *ptr = npl_pointer_address(db_val, "sqlite3-close");
    if (!ptr) return npl_true();
    int rc = sqlite3_close_v2((sqlite3 *)ptr);
    if (rc != SQLITE_OK)
        npl_primitive_error("sqlite3-close", sqlite3_errstr(rc), db_val);
    return npl_true();
}

NplVal npl_sqlite3_exec(NplVal db_val, NplVal sql_val)
{
    sqlite3 *db = require_db(db_val, "sqlite3-exec");
    npl_ffi_check_string(sql_val, "sqlite3-exec");
    char *sql = npl_ffi_copy_string(sql_val);
    char *errmsg = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &errmsg);
    npl_ffi_free(sql);
    if (rc != SQLITE_OK) {
        char buf[512];
        snprintf(buf, sizeof(buf), "%s", errmsg ? errmsg : sqlite3_errmsg(db));
        if (errmsg) sqlite3_free(errmsg);
        npl_primitive_error("sqlite3-exec", buf, sql_val);
    }
    return npl_true();
}

NplVal npl_sqlite3_prepare(NplVal db_val, NplVal sql_val)
{
    sqlite3 *db = require_db(db_val, "sqlite3-prepare");
    npl_ffi_check_string(sql_val, "sqlite3-prepare");
    char *sql = npl_ffi_copy_string(sql_val);
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(db, sql, -1, &stmt, NULL);
    npl_ffi_free(sql);
    if (rc != SQLITE_OK)
        raise_sqlite_error("sqlite3-prepare", db, "sqlite3_prepare_v2 failed");
    if (!stmt)
        npl_primitive_error("sqlite3-prepare", "empty SQL statement", sql_val);
    return npl_pointer(stmt);
}

NplVal npl_sqlite3_finalize(NplVal stmt_val)
{
    void *ptr = npl_pointer_address(stmt_val, "sqlite3-finalize");
    if (!ptr) return npl_true();
    sqlite3_finalize((sqlite3_stmt *)ptr);
    return npl_true();
}

NplVal npl_sqlite3_reset(NplVal stmt_val)
{
    sqlite3_stmt *stmt = require_stmt(stmt_val, "sqlite3-reset");
    int rc = sqlite3_reset(stmt);
    sqlite3_clear_bindings(stmt);
    if (rc != SQLITE_OK)
        raise_sqlite_error("sqlite3-reset", sqlite3_db_handle(stmt), "sqlite3_reset failed");
    return npl_true();
}

static void bind_one_param(sqlite3_stmt *stmt, int idx, NplVal v)
{
    int rc = SQLITE_OK;
    if (v == npl_false() ||
        (npl_is_boxed(v) && npl_header(v)->tag == BOX_SYMBOL)) {
        if (v == npl_false()) {
            rc = sqlite3_bind_null(stmt, idx);
        } else {
            NplVal sym_str = npl_symbol_to_string(v);
            if (sym_str == npl_false() || npl_string_length(sym_str) != 4) {
                npl_primitive_error("sqlite3-bind", "unsupported symbol parameter", v);
            }
            size_t len = 0;
            int owned = 0;
            const char *s = npl_string_utf8(
                (const NplString *)npl_header(sym_str), &len, &owned);
            int is_null = (len == 4 && memcmp(s, "null", 4) == 0);
            if (owned) free((void *)s);
            if (is_null) {
                rc = sqlite3_bind_null(stmt, idx);
            } else {
                npl_primitive_error("sqlite3-bind", "unsupported symbol parameter", v);
            }
        }
    } else if (v == npl_true()) {
        rc = sqlite3_bind_int64(stmt, idx, 1);
    } else if (npl_is_fixnum(v)) {
        rc = sqlite3_bind_int64(stmt, idx, npl_fixnum_value(v));
    } else if (npl_is_inexact(v) && !npl_is_complex(v)) {
        rc = sqlite3_bind_double(stmt, idx, npl_real_double(v));
    } else if (npl_integer_p(v) == npl_true()) {
        int64_t n = npl_ffi_to_int64(v, INT64_MIN, INT64_MAX, "int64", "sqlite3-bind");
        rc = sqlite3_bind_int64(stmt, idx, n);
    } else if (npl_is_boxed(v) && npl_header(v)->tag == BOX_STRING) {
        size_t len = 0;
        int owned = 0;
        const char *s = npl_string_utf8((const NplString *)npl_header(v), &len, &owned);
        rc = sqlite3_bind_text(stmt, idx, s, (int)len, SQLITE_TRANSIENT);
        if (owned) free((void *)s);
    } else if (npl_is_boxed(v) && npl_header(v)->tag == BOX_BYTEVECTOR) {
        const NplString *bv = (const NplString *)npl_header(v);
        rc = sqlite3_bind_blob(stmt, idx, bv->data, (int)bv->length, SQLITE_TRANSIENT);
    } else {
        npl_primitive_error("sqlite3-bind", "unsupported SQL parameter type", v);
    }
    if (rc != SQLITE_OK)
        raise_sqlite_error("sqlite3-bind", sqlite3_db_handle(stmt), "sqlite3_bind failed");
}

NplVal npl_sqlite3_bind(NplVal stmt_val, NplVal params_val)
{
    sqlite3_stmt *stmt = require_stmt(stmt_val, "sqlite3-bind");
    sqlite3_reset(stmt);
    sqlite3_clear_bindings(stmt);
    if (npl_is_nil(params_val)) return npl_true();
    if (npl_is_pair(params_val)) {
        int idx = 1;
        NplVal cur = params_val;
        npl_gc_root(&params_val);
        npl_gc_root(&cur);
        for (; npl_is_pair(cur); cur = npl_cdr(cur), idx++) {
            bind_one_param(stmt, idx, npl_car(cur));
        }
        int proper = npl_is_nil(cur);
        npl_gc_unroot(&cur);
        npl_gc_unroot(&params_val);
        if (!proper)
            npl_primitive_error("sqlite3-bind", "expected proper list of parameters", params_val);
        return npl_true();
    }
    if (npl_is_boxed(params_val) && npl_header(params_val)->tag == BOX_VECTOR) {
        uint32_t len = ((NplVector *)npl_header(params_val))->length;
        npl_gc_root(&params_val);
        for (uint32_t i = 0; i < len; i++) {
            NplVal item = ((NplVector *)npl_header(params_val))->data[i];
            bind_one_param(stmt, (int)(i + 1), item);
        }
        npl_gc_unroot(&params_val);
        return npl_true();
    }
    npl_primitive_error("sqlite3-bind", "expected list or vector of parameters", params_val);
    return npl_false();
}

static NplVal make_false_vector(int n)
{
    if (n <= 0) return npl_make_vector(0, NULL);
    NplVal stack_buf[32];
    NplVal *buf = (n <= 32) ? stack_buf : (NplVal *)malloc((size_t)n * sizeof(NplVal));
    if (!buf) npl_primitive_error("sqlite3", "out of memory allocating row vector", npl_fixnum(n));
    for (int i = 0; i < n; i++) buf[i] = npl_false();
    NplVal v = npl_make_vector(n, buf);
    if (buf != stack_buf) free(buf);
    return v;
}

NplVal npl_sqlite3_step(NplVal stmt_val)
{
    sqlite3_stmt *stmt = require_stmt(stmt_val, "sqlite3-step");
    int rc = sqlite3_step(stmt);
    if (rc == SQLITE_DONE) return npl_false();
    if (rc != SQLITE_ROW)
        raise_sqlite_error("sqlite3-step", sqlite3_db_handle(stmt), "sqlite3_step failed");

    int ncols = sqlite3_column_count(stmt);
    NplVal row = make_false_vector(ncols);
    npl_gc_root(&row);
    for (int i = 0; i < ncols; i++) {
        NplVal cell = npl_false();
        switch (sqlite3_column_type(stmt, i)) {
        case SQLITE_NULL:
            cell = npl_false();
            break;
        case SQLITE_INTEGER:
            cell = npl_ffi_from_int64(sqlite3_column_int64(stmt, i));
            break;
        case SQLITE_FLOAT:
            cell = npl_float(sqlite3_column_double(stmt, i));
            break;
        case SQLITE_TEXT: {
            const unsigned char *txt = sqlite3_column_text(stmt, i);
            int nbytes = sqlite3_column_bytes(stmt, i);
            cell = npl_string_from_utf8(
                txt ? (const uint8_t *)txt : (const uint8_t *)"",
                (size_t)(nbytes > 0 ? nbytes : 0), BOX_STRING);
            break;
        }
        case SQLITE_BLOB: {
            const void *blob = sqlite3_column_blob(stmt, i);
            int nbytes = sqlite3_column_bytes(stmt, i);
            cell = npl_box_bytes_internal(
                blob ? (const char *)blob : "",
                (uint32_t)(nbytes > 0 ? nbytes : 0), BOX_BYTEVECTOR);
            break;
        }
        default:
            cell = npl_false();
            break;
        }
        npl_vector_set(row, npl_fixnum(i), cell);
    }
    npl_gc_unroot(&row);
    return row;
}

NplVal npl_sqlite3_column_names(NplVal stmt_val)
{
    sqlite3_stmt *stmt = require_stmt(stmt_val, "sqlite3-column-names");
    int ncols = sqlite3_column_count(stmt);
    NplVal names = make_false_vector(ncols);
    npl_gc_root(&names);
    for (int i = 0; i < ncols; i++) {
        const char *cname = sqlite3_column_name(stmt, i);
        if (!cname) cname = "";
        NplVal s = npl_string_from_utf8((const uint8_t *)cname, strlen(cname), BOX_STRING);
        npl_vector_set(names, npl_fixnum(i), s);
    }
    npl_gc_unroot(&names);
    return names;
}

NplVal npl_sqlite3_changes(NplVal db_val)
{
    sqlite3 *db = require_db(db_val, "sqlite3-changes");
    return npl_ffi_from_int64((int64_t)sqlite3_changes(db));
}

NplVal npl_sqlite3_last_insert_rowid(NplVal db_val)
{
    sqlite3 *db = require_db(db_val, "sqlite3-last-insert-rowid");
    return npl_ffi_from_int64((int64_t)sqlite3_last_insert_rowid(db));
}

NplVal npl_sqlite3_extended_errcode(NplVal db_val)
{
    void *ptr = npl_pointer_address(db_val, "sqlite3-extended-errcode");
    if (!ptr) return npl_fixnum(0);
    return npl_fixnum((int64_t)sqlite3_extended_errcode((sqlite3 *)ptr));
}

NplVal npl_sqlite3_errmsg(NplVal db_val)
{
    void *ptr = npl_pointer_address(db_val, "sqlite3-errmsg");
    if (!ptr) return npl_string_from_utf8((const uint8_t *)"", 0, BOX_STRING);
    const char *m = sqlite3_errmsg((sqlite3 *)ptr);
    if (!m) m = "";
    return npl_string_from_utf8((const uint8_t *)m, strlen(m), BOX_STRING);
}
