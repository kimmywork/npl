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
    return npl_vector_ref(port->buffer, npl_fixnum(slot));
}

/* Custom-port callbacks run arbitrary Scheme code that may block on network
 * I/O or operate on another port hashing to the same lock stripe. Release
 * this port's stripe lock(s) across the callback and re-acquire them on
 * normal return so outer NPL_PORT_GUARD cleanups remain balanced. */
static NplVal apply_custom_cb_unlocked(NplPort *port, NplVal proc,
                                       int64_t argc, NplVal *argv)
{
    NplVal port_val = (NplVal)(uintptr_t)port | TAG_BOXED;
    int released = npl_port_unlock_all(port_val);
    NplVal result = npl_apply_sync(proc, argc, argv);
    for (int i = 0; i < released; i++)
        npl_port_lock(port_val);
    return result;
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

NplVal npl_make_custom_port(NplVal mode_val, NplVal callbacks)
{
    if (!npl_is_fixnum(mode_val))
        npl_primitive_error("make-custom-port", "expected fixnum mode", mode_val);
    if (!npl_is_boxed(callbacks) || npl_header(callbacks)->tag != BOX_VECTOR ||
        npl_fixnum_value(npl_vector_length(callbacks)) < 6)
        npl_primitive_error("make-custom-port", "expected callback vector", callbacks);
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
    return (NplVal)(uintptr_t)port | TAG_BOXED;
}

size_t npl_custom_port_read_bytes_internal(NplPort *port, uint8_t *output,
                                           size_t count)
{
    size_t taken = 0;
    while (port->pushed && taken < count) {
        output[taken++] = port->pushback[0];
        memmove(port->pushback, port->pushback + 1, --port->pushed);
    }
    if (taken == count) return taken;

    NplVal read_proc = custom_cb(port, CB_IO);
    if (read_proc == npl_false()) return taken;

    if ((port->mode & NPL_PORT_TEXTUAL) != 0) {
        /* Read one character from the textual custom port and UTF-8 encode it. */
        NplVal str = npl_make_string(npl_fixnum(1), npl_char(0));
        NplVal args[3] = { str, npl_fixnum(0), npl_fixnum(1) };
        NplVal res = apply_custom_cb_unlocked(port, read_proc, 3, args);
        if ((port->mode & NPL_PORT_CLOSED) != 0)
            npl_primitive_error("read", "port closed during read",
                                (NplVal)(uintptr_t)port | TAG_BOXED);
        if (!npl_is_fixnum(res)) return taken;
        int64_t got = npl_fixnum_value(res);
        if (got <= 0) return taken;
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
        return taken;
    }

    size_t want = count - taken;
    NplVal bv_val = alloc_bytevector(want);
    NplVal args[3] = { bv_val, npl_fixnum(0), npl_fixnum((int64_t)want) };
    NplVal res = apply_custom_cb_unlocked(port, read_proc, 3, args);
    if ((port->mode & NPL_PORT_CLOSED) != 0)
        npl_primitive_error("read", "port closed during read",
                            (NplVal)(uintptr_t)port | TAG_BOXED);
    if (!npl_is_fixnum(res)) return taken;
    int64_t got = npl_fixnum_value(res);
    if (got <= 0) return taken;
    if ((size_t)got > want) got = (int64_t)want;
    NplBytevector *bv = (NplBytevector *)npl_header(bv_val);
    memcpy(output + taken, bv->data, (size_t)got);
    return taken + (size_t)got;
}

void npl_custom_port_write_bytes_internal(NplPort *port, const uint8_t *bytes,
                                          size_t count, const char *who)
{
    if (count == 0) return;
    int64_t cb_len = npl_fixnum_value(npl_vector_length(port->buffer));
    NplVal write_proc = (cb_len > CB_WRITE)
        ? custom_cb(port, CB_WRITE)
        : custom_cb(port, CB_IO);
    if (write_proc == npl_false()) return;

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
            NplVal res = apply_custom_cb_unlocked(port, write_proc, 3, args);
            if (!npl_is_fixnum(res) || npl_fixnum_value(res) <= 0)
                npl_primitive_file_error(who, "custom textual write failed",
                                         (NplVal)(uintptr_t)port | TAG_BOXED);
            uint32_t rem = nchars - offset;
            int64_t wrote = npl_fixnum_value(res);
            offset += (wrote > (int64_t)rem) ? rem : (uint32_t)wrote;
        }
        return;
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
        NplVal res = apply_custom_cb_unlocked(port, write_proc, 3, args);
        if (!npl_is_fixnum(res) || npl_fixnum_value(res) <= 0)
            npl_primitive_file_error(who, "custom binary write failed",
                                     (NplVal)(uintptr_t)port | TAG_BOXED);
        size_t rem = count - offset;
        int64_t wrote = npl_fixnum_value(res);
        offset += ((size_t)wrote > rem) ? rem : (size_t)wrote;
    }
}

void npl_custom_port_flush_internal(NplPort *port)
{
    NplVal flush_proc = custom_cb(port, CB_FLUSH);
    if (flush_proc != npl_false())
        apply_custom_cb_unlocked(port, flush_proc, 0, NULL);
}

void npl_custom_port_close_internal(NplPort *port)
{
    NplVal close_proc = custom_cb(port, CB_CLOSE);
    if (close_proc != npl_false())
        apply_custom_cb_unlocked(port, close_proc, 0, NULL);
}

/* ---- SRFI 192: Port Positioning ---- */

static int file_port_seekable(NplPort *port)
{
    if (!port->stream || (port->mode & NPL_PORT_CLOSED) != 0) return 0;
    return fseeko(port->stream, 0, SEEK_CUR) == 0;
}

NplVal npl_port_has_position_p(NplVal value)
{
    NplPort *port = npl_port_value_internal(value, "port-has-port-position?");
    if ((port->mode & NPL_PORT_CLOSED) != 0) return npl_false();
    if ((port->mode & NPL_PORT_CUSTOM) != 0)
        return custom_cb(port, CB_GET_POS) != npl_false()
            ? npl_true() : npl_false();
    if ((port->mode & NPL_PORT_MEMORY) != 0) return npl_true();
    return file_port_seekable(port) ? npl_true() : npl_false();
}

NplVal npl_port_position(NplVal value)
{
    NPL_PORT_GUARD(value);
    NplPort *port = npl_port_value_internal(value, "port-position");
    if ((port->mode & NPL_PORT_CLOSED) != 0)
        npl_primitive_error("port-position", "port is closed", value);
    if ((port->mode & NPL_PORT_CUSTOM) != 0) {
        NplVal fn = custom_cb(port, CB_GET_POS);
        if (fn == npl_false())
            npl_primitive_error("port-position", "port does not support positioning", value);
        return apply_custom_cb_unlocked(port, fn, 0, NULL);
    }
    if ((port->mode & NPL_PORT_MEMORY) != 0)
        return npl_fixnum((int64_t)port->position);
    if (!port->stream)
        npl_primitive_error("port-position", "port does not support positioning", value);
    off_t pos = ftello(port->stream);
    if (pos < 0)
        npl_primitive_error("port-position", "port does not support positioning", value);
    return npl_fixnum((int64_t)pos - (int64_t)port->pushed);
}

NplVal npl_port_has_set_position_p(NplVal value)
{
    NplPort *port = npl_port_value_internal(value, "port-has-set-port-position!?");
    if ((port->mode & NPL_PORT_CLOSED) != 0) return npl_false();
    if ((port->mode & NPL_PORT_CUSTOM) != 0)
        return custom_cb(port, CB_SET_POS) != npl_false()
            ? npl_true() : npl_false();
    if ((port->mode & NPL_PORT_MEMORY) != 0) return npl_true();
    return file_port_seekable(port) ? npl_true() : npl_false();
}

NplVal npl_set_port_position(NplVal value, NplVal pos_val)
{
    NPL_PORT_GUARD(value);
    NplPort *port = npl_port_value_internal(value, "set-port-position!");
    if ((port->mode & NPL_PORT_CLOSED) != 0)
        npl_primitive_error("set-port-position!", "port is closed", value);
    if ((port->mode & NPL_PORT_CUSTOM) != 0) {
        NplVal fn = custom_cb(port, CB_SET_POS);
        if (fn == npl_false())
            npl_primitive_error("set-port-position!", "port does not support set-port-position!", value);
        NplVal args[1] = { pos_val };
        NplVal res = apply_custom_cb_unlocked(port, fn, 1, args);
        if (res == npl_false())
            return npl_false();
        port->pushed = 0;
        if (npl_is_fixnum(pos_val) && npl_fixnum_value(pos_val) >= 0)
            port->position = (uint32_t)npl_fixnum_value(pos_val);
        return npl_true();
    }
    if (!npl_is_fixnum(pos_val) || npl_fixnum_value(pos_val) < 0)
        return npl_false(); /* signaled by Scheme wrapper as i/o-invalid-position-error */
    int64_t pos = npl_fixnum_value(pos_val);
    if ((port->mode & NPL_PORT_MEMORY) != 0) {
        if ((uint64_t)pos > (uint64_t)port->length) return npl_false();
        port->position = (uint32_t)pos;
        port->pushed = 0;
        return npl_true();
    }
    if (!port->stream || fseeko(port->stream, (off_t)pos, SEEK_SET) != 0)
        return npl_false();
    port->pushed = 0;
    return npl_true();
}
