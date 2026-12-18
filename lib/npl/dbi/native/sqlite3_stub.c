/* Zero-dependency stub when NPL_ENABLE_SQLITE3=OFF. */
#include "npl.h"

static NplVal unavailable(const char *who)
{
    npl_primitive_error(who, "SQLite3 support disabled at build time (NPL_ENABLE_SQLITE3=OFF)",
                        npl_false());
    return npl_false();
}

NplVal npl_sqlite3_available(NplVal ignored) { return npl_false(); }
NplVal npl_sqlite3_version(NplVal ignored) { return npl_string("disabled", 8); }
NplVal npl_sqlite3_open(NplVal path) { return unavailable("sqlite3-open"); }
NplVal npl_sqlite3_close(NplVal db) { return npl_true(); }
NplVal npl_sqlite3_exec(NplVal db, NplVal sql) { return unavailable("sqlite3-exec"); }
NplVal npl_sqlite3_prepare(NplVal db, NplVal sql) { return unavailable("sqlite3-prepare"); }
NplVal npl_sqlite3_finalize(NplVal stmt) { return npl_true(); }
NplVal npl_sqlite3_reset(NplVal stmt) { return unavailable("sqlite3-reset"); }
NplVal npl_sqlite3_bind(NplVal stmt, NplVal params) { return unavailable("sqlite3-bind"); }
NplVal npl_sqlite3_step(NplVal stmt) { return unavailable("sqlite3-step"); }
NplVal npl_sqlite3_column_names(NplVal stmt) { return unavailable("sqlite3-column-names"); }
NplVal npl_sqlite3_changes(NplVal db) { return unavailable("sqlite3-changes"); }
NplVal npl_sqlite3_last_insert_rowid(NplVal db) { return unavailable("sqlite3-last-insert-rowid"); }
NplVal npl_sqlite3_extended_errcode(NplVal db) { (void)db; return npl_fixnum(0); }
NplVal npl_sqlite3_errmsg(NplVal db) { (void)db; return npl_string_from_utf8((const uint8_t *)"", 0, BOX_STRING); }
