/* Custom ports (SRFI 181) and port positioning (SRFI 192).
 *
 * Custom ports set NPL_PORT_CUSTOM in port->mode and store a GC-traced
 * 7-element Scheme vector in port->buffer:
 *   #(id read-or-io-proc get-position set-position! close-proc flush-proc write-proc)
 * (6-element vectors are also accepted for single-direction ports.)
 */

#include "port.h"
#include "thread.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    CB_ID = 0,
    CB_IO = 1,
    CB_GET_POS = 2,
    CB_SET_POS = 3,
    CB_CLOSE = 4,
    CB_FLUSH = 5,
    CB_WRITE = 6
};

static NplVal custom_cb(NplPort *port, int64_t slot)
{
    NplVector *v = (NplVector *)npl_header(port->buffer);
    return v->data[slot];
}

/* Custom-port callbacks run arbitrary Scheme code that may block on network
 * I/O or operate on another port hashing to the same lock stripe. Release
 * this port's stripe lock(s) across the callback and always re-acquire them
 * before returning (both on normal return and on raised error) so outer
 * NPL_PORT_GUARD cleanups remain strictly balanced without longjmp. */
static int apply_custom_cb_unlocked_status(NplPort *port, NplVal proc,
                                           int64_t argc, NplVal *argv,
                                           NplVal *out)
{
    NplVal port_val = (NplVal)(uintptr_t)port | TAG_BOXED;
    int released = npl_port_unlock_all(port_val);
    int status = npl_apply_sync_status(proc, argc, argv, out);
    for (int i = 0; i < released; i++)
        npl_port_lock(port_val);
    return status;
}

static NplVal alloc_bytevector(size_t size)
{
    NplBytevector *bv = (NplBytevector *)npl_alloc_object(
        sizeof(NplBytevector) + size);
    bv->header.tag = BOX_BYTEVECTOR;
    bv->header.flags = 0;
    bv->length = (uint32_t)size;
    bv->capacity = (uint32_t)size;
    if (size) memset(bv->data, 0, size);
    return (NplVal)(uintptr_t)bv | TAG_BOXED;
}

int npl_make_custom_port_status(NplVal mode_val, NplVal callbacks, NplVal *out)
{
    if (!npl_is_fixnum(mode_val)) {
        *out = npl_make_error_object_internal("error", "make-custom-port",
                                              "expected fixnum mode", mode_val);
        return 1;
    }
    if (!npl_is_boxed(callbacks) || npl_header(callbacks)->tag != BOX_VECTOR ||
        ((NplVector *)npl_header(callbacks))->length < 6u) {
        *out = npl_make_error_object_internal("error", "make-custom-port",
                                              "expected callback vector",
                                              callbacks);
        return 1;
    }
    uint32_t mode = (uint32_t)npl_fixnum_value(mode_val) | NPL_PORT_CUSTOM;
    NplPort *port = (NplPort *)npl_alloc_object(sizeof(NplPort));
    port->header.tag = BOX_PORT;
    port->stream = NULL;
    port->buffer = callbacks;
    port->reader_state = npl_false();
    port->mode = mode;
    port->position = 0;
    port->length = 0;
    port->pushed = 0;
    npl_gc_write_barrier(port, callbacks);
    *out = (NplVal)(uintptr_t)port | TAG_BOXED;
    return 0;
}

NplVal npl_make_custom_port(NplVal mode_val, NplVal callbacks)
{
    NplVal out = npl_false();
    if (npl_make_custom_port_status(mode_val, callbacks, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_custom_port_read_bytes_status_internal(NplPort *port, uint8_t *output,
                                               size_t count, size_t *got_out,
                                               NplVal *err_out)
{
    size_t taken = 0;
    while (port->pushed && taken < count) {
        output[taken++] = port->pushback[0];
        memmove(port->pushback, port->pushback + 1, --port->pushed);
    }
    if (taken == count) {
        *got_out = taken;
        return 0;
    }

    NplVal read_proc = custom_cb(port, CB_IO);
    if (read_proc == npl_false()) {
        *got_out = taken;
        return 0;
    }

    if ((port->mode & NPL_PORT_TEXTUAL) != 0) {
        /* Read one character from the textual custom port and UTF-8 encode it. */
        NplVal str = npl_false();
        if (npl_make_string_status(npl_fixnum(1), npl_char(0), &str) != 0) {
            *err_out = str;
            return 1;
        }
        NplVal args[3] = { str, npl_fixnum(0), npl_fixnum(1) };
        NplVal res = npl_false();
        if (apply_custom_cb_unlocked_status(port, read_proc, 3, args, &res) != 0) {
            *err_out = res;
            return 1;
        }
        if ((port->mode & NPL_PORT_CLOSED) != 0) {
            *err_out = npl_make_error_object_internal(
                "error", "read", "port closed during read",
                (NplVal)(uintptr_t)port | TAG_BOXED);
            return 1;
        }
        if (!npl_is_fixnum(res)) { *got_out = taken; return 0; }
        int64_t got = npl_fixnum_value(res);
        if (got <= 0) { *got_out = taken; return 0; }
        const NplString *s = (const NplString *)npl_header(str);
        uint32_t cp = npl_string_char_at_internal(s, 0);
        uint8_t enc[4];
        size_t enc_len = npl_utf8_encode_internal(cp, enc);
        size_t give = count - taken;
        if (give > enc_len) give = enc_len;
        memcpy(output + taken, enc, give);
        taken += give;
        if (enc_len > give)
            npl_port_unread_bytes_internal(port, enc + give, enc_len - give);
        *got_out = taken;
        return 0;
    }

    size_t want = count - taken;
    NplVal bv_val = alloc_bytevector(want);
    NplVal args[3] = { bv_val, npl_fixnum(0), npl_fixnum((int64_t)want) };
    NplVal res = npl_false();
    if (apply_custom_cb_unlocked_status(port, read_proc, 3, args, &res) != 0) {
        *err_out = res;
        return 1;
    }
    if ((port->mode & NPL_PORT_CLOSED) != 0) {
        *err_out = npl_make_error_object_internal(
            "error", "read", "port closed during read",
            (NplVal)(uintptr_t)port | TAG_BOXED);
        return 1;
    }
    if (!npl_is_fixnum(res)) { *got_out = taken; return 0; }
    int64_t got = npl_fixnum_value(res);
    if (got <= 0) { *got_out = taken; return 0; }
    if ((size_t)got > want) got = (int64_t)want;
    NplBytevector *bv = (NplBytevector *)npl_header(bv_val);
    memcpy(output + taken, bv->data, (size_t)got);
    *got_out = taken + (size_t)got;
    return 0;
}

size_t npl_custom_port_read_bytes_internal(NplPort *port, uint8_t *output,
                                           size_t count)
{
    size_t got = 0;
    NplVal err = npl_false();
    if (npl_custom_port_read_bytes_status_internal(port, output, count,
                                                   &got, &err) != 0)
        npl_raise_record(err);
    return got;
}

static int check_write_retry_status(NplPort *port, const char *who,
                                    NplVal *err_out)
{
    if ((port->mode & NPL_PORT_CLOSED) == 0) return 0;
    *err_out = npl_make_error_object_internal(
        "file", who, "port closed during write", (NplVal)(uintptr_t)port | TAG_BOXED);
    return 1;
}

int npl_custom_port_write_bytes_status_internal(NplPort *port,
                                                const uint8_t *bytes,
                                                size_t count, const char *who,
                                                NplVal *err_out)
{
    if (count == 0) return 0;
    int64_t cb_len = (int64_t)((NplVector *)npl_header(port->buffer))->length;
    NplVal write_proc = (cb_len > CB_WRITE)
        ? custom_cb(port, CB_WRITE)
        : custom_cb(port, CB_IO);
    if (write_proc == npl_false()) return 0;

    if ((port->mode & NPL_PORT_TEXTUAL) != 0) {
        NplVal str = npl_string_from_utf8(bytes, count, BOX_STRING);
        uint32_t nchars = npl_string_char_count_internal(
            (const NplString *)npl_header(str));
        uint32_t offset = 0;
        while (offset < nchars) {
            NplVal args[3] = {
                str,
                npl_fixnum((int64_t)offset),
                npl_fixnum((int64_t)(nchars - offset))
            };
            NplVal res = npl_false();
            if (apply_custom_cb_unlocked_status(port, write_proc, 3, args, &res) != 0) {
                *err_out = res;
                return 1;
            }
            if (!npl_is_fixnum(res) || npl_fixnum_value(res) <= 0) {
                *err_out = npl_make_error_object_internal(
                    "file", who, "custom textual write failed",
                    (NplVal)(uintptr_t)port | TAG_BOXED);
                return 1;
            }
            uint32_t rem = nchars - offset;
            int64_t wrote = npl_fixnum_value(res);
            offset += (wrote > (int64_t)rem) ? rem : (uint32_t)wrote;
            if (offset < nchars && check_write_retry_status(port, who, err_out))
                return 1;
        }
        return 0;
    }

    NplVal bv_val = alloc_bytevector(count);
    NplBytevector *bv = (NplBytevector *)npl_header(bv_val);
    memcpy(bv->data, bytes, count);
    size_t offset = 0;
    while (offset < count) {
        NplVal args[3] = {
            bv_val,
            npl_fixnum((int64_t)offset),
            npl_fixnum((int64_t)(count - offset))
        };
        NplVal res = npl_false();
        if (apply_custom_cb_unlocked_status(port, write_proc, 3, args, &res) != 0) {
            *err_out = res;
            return 1;
        }
        if (!npl_is_fixnum(res) || npl_fixnum_value(res) <= 0) {
            *err_out = npl_make_error_object_internal(
                "file", who, "custom binary write failed",
                (NplVal)(uintptr_t)port | TAG_BOXED);
            return 1;
        }
        size_t rem = count - offset;
        int64_t wrote = npl_fixnum_value(res);
        offset += ((size_t)wrote > rem) ? rem : (size_t)wrote;
        if (offset < count && check_write_retry_status(port, who, err_out))
            return 1;
    }
    return 0;
}

void npl_custom_port_write_bytes_internal(NplPort *port, const uint8_t *bytes,
                                          size_t count, const char *who)
{
    NplVal err = npl_false();
    if (npl_custom_port_write_bytes_status_internal(port, bytes, count, who,
                                                    &err) != 0)
        npl_raise_record(err);
}

int npl_custom_port_flush_status_internal(NplPort *port, NplVal *err_out)
{
    NplVal flush_proc = custom_cb(port, CB_FLUSH);
    if (flush_proc != npl_false()) {
        NplVal res = npl_false();
        if (apply_custom_cb_unlocked_status(port, flush_proc, 0, NULL, &res) != 0) {
            *err_out = res;
            return 1;
        }
    }
    return 0;
}

void npl_custom_port_flush_internal(NplPort *port)
{
    NplVal err = npl_false();
    if (npl_custom_port_flush_status_internal(port, &err) != 0)
        npl_raise_record(err);
}

int npl_custom_port_close_status_internal(NplPort *port, NplVal *err_out)
{
    NplVal close_proc = custom_cb(port, CB_CLOSE);
    if (close_proc != npl_false()) {
        NplVal res = npl_false();
        if (apply_custom_cb_unlocked_status(port, close_proc, 0, NULL, &res) != 0) {
            *err_out = res;
            return 1;
        }
    }
    return 0;
}

void npl_custom_port_close_internal(NplPort *port)
{
    NplVal err = npl_false();
    if (npl_custom_port_close_status_internal(port, &err) != 0)
        npl_raise_record(err);
}

/* ---- SRFI 192: Port Positioning ---- */

static int file_port_seekable(NplPort *port)
{
    if (!port->stream || (port->mode & NPL_PORT_CLOSED) != 0) return 0;
    return fseeko(port->stream, 0, SEEK_CUR) == 0;
}

int npl_port_has_position_p_status(NplVal value, NplVal *out)
{
    NplPort *port = NULL;
    if (npl_port_value_status_internal(value, "port-has-port-position?",
                                       &port, out) != 0)
        return 1;
    if ((port->mode & NPL_PORT_CLOSED) != 0) { *out = npl_false(); return 0; }
    if ((port->mode & NPL_PORT_CUSTOM) != 0) {
        *out = custom_cb(port, CB_GET_POS) != npl_false()
            ? npl_true() : npl_false();
        return 0;
    }
    if ((port->mode & NPL_PORT_MEMORY) != 0) { *out = npl_true(); return 0; }
    *out = file_port_seekable(port) ? npl_true() : npl_false();
    return 0;
}

NplVal npl_port_has_position_p(NplVal value)
{
    NplVal out = npl_false();
    if (npl_port_has_position_p_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_port_position_status(NplVal value, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (npl_port_value_status_internal(value, "port-position", &port, out) != 0)
        return 1;
    if ((port->mode & NPL_PORT_CLOSED) != 0) {
        *out = npl_make_error_object_internal("error", "port-position",
                                              "port is closed", value);
        return 1;
    }
    if ((port->mode & NPL_PORT_CUSTOM) != 0) {
        NplVal fn = custom_cb(port, CB_GET_POS);
        if (fn == npl_false()) {
            *out = npl_make_error_object_internal(
                "error", "port-position",
                "port does not support positioning", value);
            return 1;
        }
        return apply_custom_cb_unlocked_status(port, fn, 0, NULL, out);
    }
    if ((port->mode & NPL_PORT_MEMORY) != 0) {
        *out = npl_fixnum((int64_t)port->position);
        return 0;
    }
    if (!port->stream) {
        *out = npl_make_error_object_internal(
            "error", "port-position",
            "port does not support positioning", value);
        return 1;
    }
    off_t pos = ftello(port->stream);
    if (pos < 0) {
        *out = npl_make_error_object_internal(
            "error", "port-position",
            "port does not support positioning", value);
        return 1;
    }
    *out = npl_fixnum((int64_t)pos - (int64_t)port->pushed);
    return 0;
}

NplVal npl_port_position(NplVal value)
{
    NplVal out = npl_false();
    if (npl_port_position_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_port_has_set_position_p_status(NplVal value, NplVal *out)
{
    NplPort *port = NULL;
    if (npl_port_value_status_internal(value, "port-has-set-port-position!?",
                                       &port, out) != 0)
        return 1;
    if ((port->mode & NPL_PORT_CLOSED) != 0) { *out = npl_false(); return 0; }
    if ((port->mode & NPL_PORT_CUSTOM) != 0) {
        *out = custom_cb(port, CB_SET_POS) != npl_false()
            ? npl_true() : npl_false();
        return 0;
    }
    if ((port->mode & NPL_PORT_MEMORY) != 0) { *out = npl_true(); return 0; }
    *out = file_port_seekable(port) ? npl_true() : npl_false();
    return 0;
}

NplVal npl_port_has_set_position_p(NplVal value)
{
    NplVal out = npl_false();
    if (npl_port_has_set_position_p_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_set_port_position_status(NplVal value, NplVal pos_val, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (npl_port_value_status_internal(value, "set-port-position!",
                                       &port, out) != 0)
        return 1;
    if ((port->mode & NPL_PORT_CLOSED) != 0) {
        *out = npl_make_error_object_internal("error", "set-port-position!",
                                              "port is closed", value);
        return 1;
    }
    if ((port->mode & NPL_PORT_CUSTOM) != 0) {
        NplVal fn = custom_cb(port, CB_SET_POS);
        if (fn == npl_false()) {
            *out = npl_make_error_object_internal(
                "error", "set-port-position!",
                "port does not support set-port-position!", value);
            return 1;
        }
        NplVal args[1] = { pos_val };
        NplVal res = npl_false();
        if (apply_custom_cb_unlocked_status(port, fn, 1, args, &res) != 0) {
            *out = res;
            return 1;
        }
        if (res == npl_false()) { *out = npl_false(); return 0; }
        port->pushed = 0;
        if (npl_is_fixnum(pos_val) && npl_fixnum_value(pos_val) >= 0)
            port->position = (uint32_t)npl_fixnum_value(pos_val);
        *out = npl_true();
        return 0;
    }
    if (!npl_is_fixnum(pos_val) || npl_fixnum_value(pos_val) < 0) {
        *out = npl_false(); /* signaled by Scheme wrapper as i/o-invalid-position-error */
        return 0;
    }
    int64_t pos = npl_fixnum_value(pos_val);
    if ((port->mode & NPL_PORT_MEMORY) != 0) {
        if ((uint64_t)pos > (uint64_t)port->length) { *out = npl_false(); return 0; }
        port->position = (uint32_t)pos;
        port->pushed = 0;
        *out = npl_true();
        return 0;
    }
    if (!port->stream || fseeko(port->stream, (off_t)pos, SEEK_SET) != 0) {
        *out = npl_false();
        return 0;
    }
    port->pushed = 0;
    *out = npl_true();
    return 0;
}

NplVal npl_set_port_position(NplVal value, NplVal pos_val)
{
    NplVal out = npl_false();
    if (npl_set_port_position_status(value, pos_val, &out) != 0)
        npl_raise_record(out);
    return out;
}
