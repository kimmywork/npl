#define _DARWIN_C_SOURCE

/* Runtime ports: port objects, byte and UTF-8 character I/O, memory and
 * file ports, and the current-port parameters. See port.h for the module
 * split. */

#include "port.h"
#include "thread.h"
#ifdef _WIN32
#include "os-win32.h"
#endif
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static NplVal g_current_input_port = 2;
static NplVal g_current_output_port = 2;
static NplVal g_current_error_port = 2;
static NplVal g_eof_object = 2;

static NplVal make_port(FILE *stream, uint32_t mode)
{
#ifdef _WIN32
    if (stream && (mode & NPL_PORT_INPUT) != 0)
        npl_win32_prepare_input_stream(stream);
#endif
    NplPort *port = (NplPort *)npl_alloc_object(sizeof(NplPort));
    port->header.tag = BOX_PORT;
    port->stream = stream;
    port->buffer = npl_nil();
    port->reader_state = npl_false();
    port->mode = mode;
    port->position = 0;
    port->length = 0;
    port->pushed = 0;
    return (NplVal)(uintptr_t)port | TAG_BOXED;
}

static NplVal make_memory_port(NplVal buffer, uint32_t mode,
                               uint32_t length)
{
    NplVal value = make_port(NULL, mode | NPL_PORT_MEMORY);
    NplPort *port = (NplPort *)npl_header(value);
    port->buffer = buffer;
    port->length = length;
    return value;
}

static NplVal make_byte_buffer(uint32_t capacity)
{
    NplBytevector *buffer = (NplBytevector *)npl_alloc_object(
        sizeof(NplBytevector) + (size_t)capacity);
    buffer->header.tag = BOX_BYTEVECTOR;
    buffer->header.flags = 0;
    buffer->length = capacity;
    buffer->capacity = capacity;
    return (NplVal)(uintptr_t)buffer | TAG_BOXED;
}

static int require_bytevector_status(NplVal value, const char *who,
                                     NplBytevector **bv_out, NplVal *err_out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_BYTEVECTOR) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "expected a bytevector",
                                                  value);
        return 1;
    }
    *bv_out = (NplBytevector *)npl_header(value);
    return 0;
}

static NplVal copy_bytevector_range(const uint8_t *bytes, uint32_t length)
{
    NplVal value = make_byte_buffer(length);
    NplBytevector *buffer = (NplBytevector *)npl_header(value);
    if (length) memcpy(buffer->data, bytes, length);
    return value;
}

static int require_string_status(NplVal value, const char *who,
                                 NplString **str_out, NplVal *err_out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_STRING) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "expected a string", value);
        return 1;
    }
    *str_out = (NplString *)npl_header(value);
    return 0;
}

/* A malloc'd NUL-terminated UTF-8 copy of a string, for C APIs (paths,
 * environment, process arguments); the caller frees it. */
char *npl_c_string_internal(const NplString *string)
{
    size_t length;
    int owned;
    const char *bytes = npl_string_utf8(string, &length, &owned);
    if (owned) return (char *)bytes;
    char *copy = (char *)malloc(length + 1);
    if (!copy) npl_runtime_oom_internal();
    memcpy(copy, bytes, length);
    copy[length] = '\0';
    return copy;
}

/* Text from C (UTF-8) as a string. */
NplVal npl_c_text_internal(const char *text, size_t length)
{
    return npl_string_from_utf8((const uint8_t *)text, length, BOX_STRING);
}

/* Textual ports are UTF-8 byte streams: memory string ports keep their text
 * as UTF-8 in a bytevector buffer, like binary memory ports. */
static NplVal utf8_bytevector(const NplString *string)
{
    size_t length;
    int owned;
    const char *bytes = npl_string_utf8(string, &length, &owned);
    if (length > UINT32_MAX) npl_runtime_oom_internal();
    NplVal value = copy_bytevector_range((const uint8_t *)bytes,
                                         (uint32_t)length);
    if (owned) free((void *)bytes);
    return value;
}

static NplVal make_eof_object(void)
{
    NplEof *eof = (NplEof *)npl_alloc_object(sizeof(NplEof));
    eof->header.tag = BOX_EOF;
    return (NplVal)(uintptr_t)eof | TAG_BOXED;
}

void npl_port_init_internal(void)
{
    /* The current ports are parameter objects (R7RS 6.13.1); the globals
     * hold the parameters, and parameterize rebinds their values. */
    npl_gc_root(&g_current_input_port);
    npl_gc_root(&g_current_output_port);
    npl_gc_root(&g_current_error_port);
    g_current_input_port = npl_make_parameter(npl_nil(), make_port(stdin,
        NPL_PORT_INPUT | NPL_PORT_TEXTUAL | NPL_PORT_BINARY));
    g_current_output_port = npl_make_parameter(npl_nil(), make_port(stdout,
        NPL_PORT_OUTPUT | NPL_PORT_TEXTUAL | NPL_PORT_BINARY));
    g_current_error_port = npl_make_parameter(npl_nil(), make_port(stderr,
        NPL_PORT_OUTPUT | NPL_PORT_TEXTUAL | NPL_PORT_BINARY));
    g_eof_object = make_eof_object();
    npl_gc_root(&g_eof_object);
}

/* ---- standard port substrate ---- */

static int port_value_status(NplVal value, const char *who,
                             NplPort **port_out, NplVal *err_out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_PORT) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "expected a port", value);
        return 1;
    }
    *port_out = (NplPort *)npl_header(value);
    return 0;
}

static int require_port_status(NplVal value, uint32_t access,
                               const char *who, NplPort **port_out,
                               NplVal *err_out)
{
    NplPort *port = NULL;
    if (port_value_status(value, who, &port, err_out) != 0) return 1;
    if ((port->mode & NPL_PORT_CLOSED) != 0) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "port is closed", value);
        return 1;
    }
    if ((port->mode & access) == 0) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "wrong port direction", value);
        return 1;
    }
    *port_out = port;
    return 0;
}

static int require_port_mode_status(NplVal value, uint32_t access,
                                    uint32_t kind, const char *who,
                                    NplPort **port_out, NplVal *err_out)
{
    NplPort *port = NULL;
    if (require_port_status(value, access, who, &port, err_out) != 0) return 1;
    if ((port->mode & kind) == 0) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "wrong port type", value);
        return 1;
    }
    *port_out = port;
    return 0;
}

static void cleanup_fclose(void *pointer);

/* Open a file port, or return #f when the OS refuses (missing file,
 * permission). (scheme file) turns #f into a file-error object. */
static int try_open_file_port_status(NplVal path, const char *mode,
                                     uint32_t port_mode, const char *who,
                                     NplVal *out)
{
    const NplString *ps = NULL;
    if (npl_require_bytes_status_internal(path, who, &ps, out) != 0) return 1;
    char *buffer = npl_c_string_internal(ps);
    /* A FIFO or remote filesystem can wait indefinitely. Publish the
     * blocked region before entering libc, not just on subsequent I/O. */
    npl_gc_block_begin();
#ifdef _WIN32
    FILE *stream = npl_win32_fopen(buffer, mode);
#else
    FILE *stream = fopen(buffer, mode);
#endif
    free(buffer);
    /* block_end can collect. Keep the stream owned by the unwind stack
     * until make_port has transferred ownership. */
    if (stream) npl_cleanup_push(cleanup_fclose, stream);
    npl_gc_block_end();
    *out = stream ? make_port(stream, port_mode | NPL_PORT_OWNED) : npl_false();
    if (stream) npl_cleanup_pop();
    return 0;
}

static uint64_t g_exclusive_tmp_seq = 0;

/* Exclusively create a unique temporary output file `<prefix>.<pid>.<seq>` with
 * restrictive permissions (0600 on POSIX, owner-only on Win32) and O_EXCL/O_NOFOLLOW
 * so concurrent writers never collide and pre-existing symlinks are never followed.
 * Returns `(cons actual-path output-port)` or `#f` on failure. */
NplVal npl_open_exclusive_temp_file(NplVal prefix_val)
{
    char *prefix = npl_c_string_internal(
        npl_require_bytes_internal(prefix_val, "open-exclusive-temp-file"));
    size_t plen = strlen(prefix);
    size_t cap = plen + 64;
    char *cand = (char *)malloc(cap);
    if (!cand) {
        free(prefix);
        return npl_false();
    }
#ifdef _WIN32
    uint64_t pid = npl_win32_pid();
#else
    uint64_t pid = (uint64_t)getpid();
#endif
    FILE *stream = NULL;
    for (int attempt = 0; attempt < 64; attempt++) {
        uint64_t seq = __atomic_add_fetch(&g_exclusive_tmp_seq, 1, __ATOMIC_RELAXED);
        int n = snprintf(cand, cap, "%s.%llu.%llu",
                         prefix,
                         (unsigned long long)pid,
                         (unsigned long long)seq);
        if (n < 0 || (size_t)n >= cap) {
            break;
        }
#ifdef _WIN32
        int exists = 0;
        stream = npl_win32_fopen_excl(cand, &exists);
        if (stream) break;
        if (!exists) break;
#else
        int flags = O_WRONLY | O_CREAT | O_EXCL;
#ifdef O_NOFOLLOW
        flags |= O_NOFOLLOW;
#endif
#ifdef O_CLOEXEC
        flags |= O_CLOEXEC;
#endif
        int fd = open(cand, flags, 0600);
        if (fd >= 0) {
            stream = fdopen(fd, "wb");
            if (!stream) {
                close(fd);
                unlink(cand);
                break;
            }
            break;
        }
        if (errno != EEXIST) break;
#endif
    }
    free(prefix);
    if (!stream) {
        free(cand);
        return npl_false();
    }
    NplVal path_obj = npl_string(cand, (uint32_t)strlen(cand));
    free(cand);
    npl_gc_root(&path_obj);
    NplVal port_obj = make_port(stream, NPL_PORT_OUTPUT | NPL_PORT_TEXTUAL | NPL_PORT_OWNED);
    npl_gc_root(&port_obj);
    NplVal result = npl_cons(path_obj, port_obj);
    npl_gc_unroot(&port_obj);
    npl_gc_unroot(&path_obj);
    return result;
}

/* kind: 0 text input, 1 text output, 2 binary input, 3 binary output. */
int npl_try_open_file_status(NplVal path, NplVal kind, NplVal *out)
{
    switch (npl_is_fixnum(kind) ? npl_fixnum_value(kind) : -1) {
    case 0: return try_open_file_port_status(path, "rb",
                NPL_PORT_INPUT | NPL_PORT_TEXTUAL, "open-input-file", out);
    case 1: return try_open_file_port_status(path, "wb",
                NPL_PORT_OUTPUT | NPL_PORT_TEXTUAL, "open-output-file", out);
    case 2: return try_open_file_port_status(path, "rb",
                NPL_PORT_INPUT | NPL_PORT_BINARY, "open-binary-input-file", out);
    case 3: return try_open_file_port_status(path, "wb",
                NPL_PORT_OUTPUT | NPL_PORT_BINARY, "open-binary-output-file", out);
    default:
        *out = npl_make_error_object_internal("error", "open file",
                                              "invalid port kind", kind);
        return 1;
    }
}

NplVal npl_try_open_file(NplVal path, NplVal kind)
{
    NplVal out = npl_false();
    if (npl_try_open_file_status(path, kind, &out) != 0)
        npl_raise_record(out);
    return out;
}

static int open_file_port_status(NplVal path, const char *mode,
                                 uint32_t port_mode, const char *who,
                                 NplVal *out)
{
    if (try_open_file_port_status(path, mode, port_mode, who, out) != 0)
        return 1;
    if (npl_is_false(*out)) {
        *out = npl_make_error_object_internal("file", who,
                                              "cannot open file", path);
        return 1;
    }
    return 0;
}

static NplVal open_file_port(NplVal path, const char *mode,
                             uint32_t port_mode, const char *who)
{
    NplVal out = npl_false();
    if (open_file_port_status(path, mode, port_mode, who, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* File descriptor behind a port, or #f for memory ports.  Core native
 * packages use this for isatty()/fd-level operations without reaching into
 * the port layout. */
NplVal npl_port_fileno(NplVal value)
{
    NPL_PORT_GUARD(value);  /* validate and use port->stream under one lock */
    NplPort *port;
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_PORT)
        return npl_false();
    port = (NplPort *)npl_header(value);
    if (!port->stream) return npl_false();
    return npl_fixnum((int64_t)fileno(port->stream));
}

NplVal npl_port_reader_state(NplVal value)
{
    NPL_PORT_GUARD(value);
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_PORT)
        return npl_false();
    return ((NplPort *)npl_header(value))->reader_state;
}

int npl_port_reader_state_set_status(NplVal value, NplVal state, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (port_value_status(value, "port-reader-state", &port, out) != 0)
        return 1;
    port->reader_state = state;
    npl_gc_write_barrier(port, state);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_port_reader_state_set(NplVal value, NplVal state)
{
    NplVal out = npl_false();
    if (npl_port_reader_state_set_status(value, state, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_port_reader_state_init_status(NplVal value, NplVal fresh, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (port_value_status(value, "port-reader-state", &port, out) != 0)
        return 1;
    if (port->reader_state != npl_false()) {
        *out = port->reader_state;
        return 0;
    }
    port->reader_state = fresh;
    npl_gc_write_barrier(port, fresh);
    *out = fresh;
    return 0;
}

NplVal npl_port_reader_state_init(NplVal value, NplVal fresh)
{
    NplVal out = npl_false();
    if (npl_port_reader_state_init_status(value, fresh, &out) != 0)
        npl_raise_record(out);
    return out;
}

static void cleanup_fclose(void *pointer)
{
    fclose((FILE *)pointer);
}

int npl_port_from_fd_status(int fd, int input, int output, int textual,
                            NplVal *out)
{
    const char *mode = output ? (input ? "r+" : "w") : "r";
    uint32_t flags = NPL_PORT_OWNED |
        (input ? NPL_PORT_INPUT : 0) | (output ? NPL_PORT_OUTPUT : 0) |
        (textual ? NPL_PORT_TEXTUAL : NPL_PORT_BINARY);
    FILE *stream = fdopen(fd, mode);
    if (!stream) {
        close(fd);
        *out = npl_make_error_object_internal(
            "error", "fd->port", "cannot wrap file descriptor", npl_fixnum(fd));
        return 1;
    }
    npl_cleanup_push(cleanup_fclose, stream);
    NplVal port = make_port(stream, flags);
    npl_cleanup_pop();
    *out = port;
    return 0;
}

/* Wrap an already open file descriptor as a port.  The port owns the
 * descriptor.  input/output select the access mode; textual selects UTF-8
 * text rather than binary. */
NplVal npl_port_from_fd(int fd, int input, int output, int textual)
{
    NplVal out = npl_false();
    if (npl_port_from_fd_status(fd, input, output, textual, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_current_input_port(void)
{
    return npl_parameter_ref(g_current_input_port);
}
NplVal npl_current_output_port(void)
{
    return npl_parameter_ref(g_current_output_port);
}
NplVal npl_current_error_port(void)
{
    return npl_parameter_ref(g_current_error_port);
}

/* kind: 0 input, 1 output, 2 error; the parameter object itself. */
int npl_port_parameter_status(NplVal kind, NplVal *out)
{
    switch (npl_is_fixnum(kind) ? npl_fixnum_value(kind) : -1) {
    case 0: *out = g_current_input_port; return 0;
    case 1: *out = g_current_output_port; return 0;
    case 2: *out = g_current_error_port; return 0;
    default:
        *out = npl_make_error_object_internal("error", "port parameter",
                                              "invalid port kind", kind);
        return 1;
    }
}

NplVal npl_port_parameter(NplVal kind)
{
    NplVal out = npl_false();
    if (npl_port_parameter_status(kind, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_open_input_file(NplVal path)
{
    return open_file_port(path, "rb", NPL_PORT_INPUT | NPL_PORT_TEXTUAL,
        "open-input-file");
}

NplVal npl_open_output_file(NplVal path)
{
    return open_file_port(path, "wb", NPL_PORT_OUTPUT | NPL_PORT_TEXTUAL,
        "open-output-file");
}

NplVal npl_open_binary_input_file(NplVal path)
{
    return open_file_port(path, "rb", NPL_PORT_INPUT | NPL_PORT_BINARY,
                          "open-binary-input-file");
}

NplVal npl_open_binary_output_file(NplVal path)
{
    return open_file_port(path, "wb", NPL_PORT_OUTPUT | NPL_PORT_BINARY,
                          "open-binary-output-file");
}

int npl_open_input_bytevector_status(NplVal value, NplVal *out)
{
    NplBytevector *bytes = NULL;
    if (require_bytevector_status(value, "open-input-bytevector", &bytes, out) != 0)
        return 1;
    *out = make_memory_port(value, NPL_PORT_INPUT | NPL_PORT_BINARY,
                            bytes->length);
    return 0;
}

NplVal npl_open_input_bytevector(NplVal value)
{
    NplVal out = npl_false();
    if (npl_open_input_bytevector_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_open_output_bytevector(void)
{
    return make_memory_port(make_byte_buffer(64),
                            NPL_PORT_OUTPUT | NPL_PORT_BINARY, 0);
}

int npl_get_output_bytevector_status(NplVal value, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (require_port_status(value, NPL_PORT_OUTPUT, "get-output-bytevector",
                            &port, out) != 0)
        return 1;
    if ((port->mode & (NPL_PORT_MEMORY | NPL_PORT_BINARY)) !=
        (NPL_PORT_MEMORY | NPL_PORT_BINARY)) {
        *out = npl_make_error_object_internal(
            "error", "get-output-bytevector",
            "expected a bytevector output port", value);
        return 1;
    }
    NplBytevector *buffer = NULL;
    if (require_bytevector_status(port->buffer, "get-output-bytevector",
                                  &buffer, out) != 0)
        return 1;
    *out = copy_bytevector_range(buffer->data, port->length);
    return 0;
}

NplVal npl_get_output_bytevector(NplVal value)
{
    NplVal out = npl_false();
    if (npl_get_output_bytevector_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_open_input_string_status(NplVal value, NplVal *out)
{
    NplString *string = NULL;
    if (require_string_status(value, "open-input-string", &string, out) != 0)
        return 1;
    NplVal bytes = utf8_bytevector(string);
    *out = make_memory_port(bytes, NPL_PORT_INPUT | NPL_PORT_TEXTUAL,
                            ((NplBytevector *)npl_header(bytes))->length);
    return 0;
}

NplVal npl_open_input_string(NplVal value)
{
    NplVal out = npl_false();
    if (npl_open_input_string_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_open_output_string(void)
{
    return make_memory_port(make_byte_buffer(64),
                            NPL_PORT_OUTPUT | NPL_PORT_TEXTUAL, 0);
}

int npl_get_output_string_status(NplVal value, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (require_port_status(value, NPL_PORT_OUTPUT, "get-output-string",
                            &port, out) != 0)
        return 1;
    if ((port->mode & (NPL_PORT_MEMORY | NPL_PORT_TEXTUAL)) !=
        (NPL_PORT_MEMORY | NPL_PORT_TEXTUAL)) {
        *out = npl_make_error_object_internal(
            "error", "get-output-string",
            "expected a string output port", value);
        return 1;
    }
    NplBytevector *buffer = NULL;
    if (require_bytevector_status(port->buffer, "get-output-string",
                                  &buffer, out) != 0)
        return 1;
    *out = npl_string_from_utf8(buffer->data, port->length, BOX_STRING);
    return 0;
}

NplVal npl_get_output_string(NplVal value)
{
    NplVal out = npl_false();
    if (npl_get_output_string_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

static int close_port_direction_status(NplVal value, uint32_t access,
                                       const char *who, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (port_value_status(value, who, &port, out) != 0) return 1;
    if ((port->mode & access) == 0) {
        *out = npl_make_error_object_internal("error", who,
                                              "wrong port direction", value);
        return 1;
    }
    if ((port->mode & NPL_PORT_CLOSED) != 0) {
        *out = npl_unspecified();
        return 0;
    }
    port->mode |= NPL_PORT_CLOSED;
    FILE *stream = ((port->mode & NPL_PORT_OWNED) != 0) ? port->stream : NULL;
    port->stream = NULL;
    if ((port->mode & NPL_PORT_CUSTOM) != 0) {
        if (npl_custom_port_close_status_internal(port, out) != 0) return 1;
    }
    if (stream) {
        int failed;
        npl_gc_block_begin();
        failed = fclose(stream) != 0;
        npl_gc_block_end();
        if (failed) {
            *out = npl_make_error_object_internal("file", who,
                                                  "close failed", value);
            return 1;
        }
    }
    *out = npl_unspecified();
    return 0;
}

int npl_close_input_port_status(NplVal port, NplVal *out)
{
    return close_port_direction_status(port, NPL_PORT_INPUT, "close-input-port", out);
}

int npl_close_output_port_status(NplVal port, NplVal *out)
{
    return close_port_direction_status(port, NPL_PORT_OUTPUT, "close-output-port", out);
}

int npl_close_port_status(NplVal value, NplVal *out)
{
    NplPort *port = NULL;
    if (port_value_status(value, "close-port", &port, out) != 0) return 1;
    uint32_t direction = port->mode & (NPL_PORT_INPUT | NPL_PORT_OUTPUT);
    return close_port_direction_status(value, direction, "close-port", out);
}

NplVal npl_close_input_port(NplVal port)
{
    NplVal out = npl_false();
    if (npl_close_input_port_status(port, &out) != 0) npl_raise_record(out);
    return out;
}

NplVal npl_close_output_port(NplVal port)
{
    NplVal out = npl_false();
    if (npl_close_output_port_status(port, &out) != 0) npl_raise_record(out);
    return out;
}

NplVal npl_close_port(NplVal value)
{
    NplVal out = npl_false();
    if (npl_close_port_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_flush_output_port_status(NplVal value, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (require_port_status(value, NPL_PORT_OUTPUT, "flush-output-port",
                            &port, out) != 0)
        return 1;
    if ((port->mode & NPL_PORT_CUSTOM) != 0) {
        if (npl_custom_port_flush_status_internal(port, out) != 0) return 1;
        *out = npl_unspecified();
        return 0;
    }
    if ((port->mode & NPL_PORT_MEMORY) == 0) {
        int status;
        npl_gc_block_begin();
        status = fflush(port->stream);
        npl_gc_block_end();
        if (status != 0) {
            *out = npl_make_error_object_internal("file", "flush-output-port",
                                                  "flush failed", value);
            return 1;
        }
    }
    *out = npl_unspecified();
    return 0;
}

NplVal npl_flush_output_port(NplVal value)
{
    NplVal out = npl_false();
    if (npl_flush_output_port_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

static int port_read_bytes_status(NplPort *port, uint8_t *output, size_t count,
                                  size_t *got_out, NplVal *err_out)
{
    NPL_PORT_GUARD((NplVal)(uintptr_t)port);
    if ((port->mode & NPL_PORT_CUSTOM) != 0)
        return npl_custom_port_read_bytes_status_internal(
            port, output, count, got_out, err_out);
    if ((port->mode & NPL_PORT_MEMORY) == 0) {
        size_t taken = 0;
        while (port->pushed && taken < count) {
            output[taken++] = port->pushback[0];
            memmove(port->pushback, port->pushback + 1, --port->pushed);
        }
        if (taken == count) { *got_out = taken; return 0; }
        size_t got;
        npl_gc_block_begin();
        got = fread(output + taken, 1, count - taken, port->stream);
        npl_gc_block_end();
        *got_out = taken + got;
        return 0;
    }
    NplBytevector *bv = NULL;
    if (require_bytevector_status(port->buffer, "read", &bv, err_out) != 0)
        return 1;
    uint32_t available = port->position < port->length
        ? port->length - port->position : 0;
    if (count > available) count = available;
    if (count) {
        memcpy(output, bv->data + port->position, count);
        port->position += (uint32_t)count;
    }
    *got_out = count;
    return 0;
}

static int ensure_memory_output_status(NplPort *port, uint32_t needed,
                                       NplVal *err_out)
{
    NPL_PORT_GUARD((NplVal)(uintptr_t)port);
    NplBytevector *bv = NULL;
    if (require_bytevector_status(port->buffer, "write", &bv, err_out) != 0)
        return 1;
    uint32_t current_capacity = bv->capacity;
    if (needed <= current_capacity) return 0;
    uint32_t capacity = current_capacity ? current_capacity : 64;
    while (capacity < needed) {
        if (capacity > UINT32_MAX / 2) npl_runtime_oom_internal();
        capacity *= 2;
    }
    NplVal grown_value = make_byte_buffer(capacity);
    NplVal previous = port->buffer;
    port->buffer = grown_value;
    npl_gc_write_barrier(port, grown_value);
    if (port->length)
        memcpy(((NplBytevector *)npl_header(grown_value))->data,
               ((NplBytevector *)npl_header(previous))->data, port->length);
    return 0;
}

static int port_write_bytes_status(NplPort *port, const uint8_t *bytes,
                                   size_t count, const char *who,
                                   NplVal *err_out)
{
    NPL_PORT_GUARD((NplVal)(uintptr_t)port);
    if ((port->mode & NPL_PORT_CUSTOM) != 0)
        return npl_custom_port_write_bytes_status_internal(
            port, bytes, count, who, err_out);
    if ((port->mode & NPL_PORT_MEMORY) == 0) {
        size_t written = count;
        if (count) {
            npl_gc_block_begin();
            written = fwrite(bytes, 1, count, port->stream);
            npl_gc_block_end();
        }
        if (written != count) {
            *err_out = npl_make_error_object_internal(
                "file", who, "write failed",
                (NplVal)(uintptr_t)port | TAG_BOXED);
            return 1;
        }
        if (count) {
            if (bytes[count - 1] == '\n')
                port->mode &= ~NPL_PORT_MID_LINE;
            else
                port->mode |= NPL_PORT_MID_LINE;
        }
        return 0;
    }
    if (count > UINT32_MAX - port->position) npl_runtime_oom_internal();
    uint32_t end = port->position + (uint32_t)count;
    if (ensure_memory_output_status(port, end, err_out) != 0) return 1;
    NplBytevector *bv = NULL;
    if (require_bytevector_status(port->buffer, who, &bv, err_out) != 0)
        return 1;
    if (count) memcpy(bv->data + port->position, bytes, count);
    port->position = end;
    if (port->length < end) port->length = end;
    return 0;
}

static void port_write_bytes(NplPort *port, const uint8_t *bytes, size_t count,
                             const char *who)
{
    NplVal err = npl_false();
    if (port_write_bytes_status(port, bytes, count, who, &err) != 0)
        npl_raise_record(err);
}

static int port_read_byte_raw_status(NplPort *port, int *byte_out,
                                     NplVal *err_out)
{
    uint8_t byte;
    size_t got = 0;
    if (port_read_bytes_status(port, &byte, 1, &got, err_out) != 0) return 1;
    *byte_out = got == 1 ? (int)byte : EOF;
    return 0;
}

static int port_read_byte_raw(NplPort *port)
{
    int byte = EOF;
    NplVal err = npl_false();
    if (port_read_byte_raw_status(port, &byte, &err) != 0)
        npl_raise_record(err);
    return byte;
}

/* Return bytes just read to the front of the input. */
static void port_unread_bytes(NplPort *port, const uint8_t *bytes,
                              size_t count)
{
    NPL_PORT_GUARD((NplVal)(uintptr_t)port);
    if ((port->mode & NPL_PORT_MEMORY) != 0) {
        port->position -= (uint32_t)count;
        return;
    }
    if (port->pushed + count > sizeof(port->pushback)) {
        fprintf(stderr, "read: input pushback overflow\n");
        exit(1);
    }
    memmove(port->pushback + count, port->pushback, port->pushed);
    memcpy(port->pushback, bytes, count);
    port->pushed += (uint32_t)count;
}

static int port_peek_byte_raw_status(NplPort *port, int *byte_out,
                                     NplVal *err_out)
{
    int byte = EOF;
    if (port_read_byte_raw_status(port, &byte, err_out) != 0) return 1;
    if (byte != EOF) {
        uint8_t raw = (uint8_t)byte;
        port_unread_bytes(port, &raw, 1);
    }
    *byte_out = byte;
    return 0;
}

NplVal npl_eof_object_p(NplVal value);

/* ---- textual input: UTF-8 characters ----
 * read_utf8_char consumes one character; peek_utf8_char reads it and
 * returns its bytes to the port (memory position or stream pushback), so
 * byte and character operations on the same port stay consistent. */
static int read_utf8_sequence_status(NplPort *port, uint8_t *bytes, size_t *got,
                                     int *code_out, NplVal *err_out)
{
    int lead = EOF;
    *got = 0;
    if (port_read_byte_raw_status(port, &lead, err_out) != 0) return 1;
    if (lead == EOF) { *code_out = EOF; return 0; }
    bytes[0] = (uint8_t)lead;
    *got = 1;
    int count = npl_utf8_sequence_length_internal((uint8_t)lead);
    while ((int)*got < count) {
        int next = EOF;
        if (port_read_byte_raw_status(port, &next, err_out) != 0) return 1;
        if (next == EOF) break;
        if ((next & 0xC0) != 0x80) {
            uint8_t raw = (uint8_t)next;
            port_unread_bytes(port, &raw, 1);
            break;
        }
        bytes[(*got)++] = (uint8_t)next;
    }
    size_t index = 0;
    uint32_t code = npl_utf8_decode_internal(bytes, *got, &index);
    if (index != *got) {
        port_unread_bytes(port, bytes + index, *got - index);
        *got = index;
    }
    *code_out = (int)code;
    return 0;
}

static int read_utf8_char_status(NplPort *port, int *code_out, NplVal *err_out)
{
    uint8_t bytes[4];
    size_t got;
    return read_utf8_sequence_status(port, bytes, &got, code_out, err_out);
}

static int peek_utf8_char_status(NplPort *port, int *code_out, NplVal *err_out)
{
    uint8_t bytes[4];
    size_t got = 0;
    if (read_utf8_sequence_status(port, bytes, &got, code_out, err_out) != 0)
        return 1;
    if (got) port_unread_bytes(port, bytes, got);
    return 0;
}

static int read_utf8_char(NplPort *port)
{
    int code = EOF;
    NplVal err = npl_false();
    if (read_utf8_char_status(port, &code, &err) != 0) npl_raise_record(err);
    return code;
}

int npl_read_char_status(NplVal value, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (require_port_mode_status(value, NPL_PORT_INPUT, NPL_PORT_TEXTUAL,
                                 "read-char", &port, out) != 0)
        return 1;
    int code = EOF;
    if (read_utf8_char_status(port, &code, out) != 0) return 1;
    *out = code == EOF ? g_eof_object : npl_char((uint32_t)code);
    return 0;
}

NplVal npl_read_char(NplVal value)
{
    NplVal out = npl_false();
    if (npl_read_char_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_peek_char_status(NplVal value, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (require_port_mode_status(value, NPL_PORT_INPUT, NPL_PORT_TEXTUAL,
                                 "peek-char", &port, out) != 0)
        return 1;
    int code = EOF;
    if (peek_utf8_char_status(port, &code, out) != 0) return 1;
    *out = code == EOF ? g_eof_object : npl_char((uint32_t)code);
    return 0;
}

NplVal npl_peek_char(NplVal value)
{
    NplVal out = npl_false();
    if (npl_peek_char_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_write_char_status(NplVal character, NplVal value, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (require_port_mode_status(value, NPL_PORT_OUTPUT, NPL_PORT_TEXTUAL,
                                 "write-char", &port, out) != 0)
        return 1;
    if (!npl_is_char(character)) {
        *out = npl_make_error_object_internal("error", "write-char",
                                              "expected a character",
                                              character);
        return 1;
    }
    uint8_t bytes[4];
    size_t count = npl_utf8_encode_internal(npl_char_value(character), bytes);
    if (port_write_bytes_status(port, bytes, count, "write-char", out) != 0)
        return 1;
    *out = npl_unspecified();
    return 0;
}

NplVal npl_write_char(NplVal character, NplVal value)
{
    NplVal out = npl_false();
    if (npl_write_char_status(character, value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_read_byte_status(NplVal value, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (require_port_mode_status(value, NPL_PORT_INPUT, NPL_PORT_BINARY,
                                 "read-u8", &port, out) != 0)
        return 1;
    int byte = EOF;
    if (port_read_byte_raw_status(port, &byte, out) != 0) return 1;
    *out = byte == EOF ? g_eof_object : npl_fixnum(byte);
    return 0;
}

NplVal npl_read_byte(NplVal value)
{
    NplVal out = npl_false();
    if (npl_read_byte_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_peek_byte_status(NplVal value, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (require_port_mode_status(value, NPL_PORT_INPUT, NPL_PORT_BINARY,
                                 "peek-u8", &port, out) != 0)
        return 1;
    int byte = EOF;
    if (port_peek_byte_raw_status(port, &byte, out) != 0) return 1;
    *out = byte == EOF ? g_eof_object : npl_fixnum(byte);
    return 0;
}

NplVal npl_peek_byte(NplVal value)
{
    NplVal out = npl_false();
    if (npl_peek_byte_status(value, &out) != 0) npl_raise_record(out);
    return out;
}

int npl_write_byte_status(NplVal byte, NplVal value, NplVal *out)
{
    NPL_PORT_GUARD(value);
    NplPort *port = NULL;
    if (require_port_mode_status(value, NPL_PORT_OUTPUT, NPL_PORT_BINARY,
                                 "write-u8", &port, out) != 0)
        return 1;
    if (!npl_is_fixnum(byte) || npl_fixnum_value(byte) < 0 ||
        npl_fixnum_value(byte) > UINT8_MAX) {
        *out = npl_make_error_object_internal("error", "write-u8",
                                              "expected a byte", byte);
        return 1;
    }
    uint8_t raw = (uint8_t)npl_fixnum_value(byte);
    if (port_write_bytes_status(port, &raw, 1, "write-u8", out) != 0) return 1;
    *out = npl_unspecified();
    return 0;
}

NplVal npl_write_byte(NplVal byte, NplVal value)
{
    NplVal out = npl_false();
    if (npl_write_byte_status(byte, value, &out) != 0) npl_raise_record(out);
    return out;
}

static int require_nonnegative_count_status(NplVal value, const char *who,
                                            uint32_t *count_out,
                                            NplVal *err_out)
{
    if (!npl_is_fixnum(value) || npl_fixnum_value(value) < 0 ||
        (uint64_t)npl_fixnum_value(value) > UINT32_MAX) {
        *err_out = npl_make_error_object_internal(
            "error", who, "expected a non-negative exact integer", value);
        return 1;
    }
    *count_out = (uint32_t)npl_fixnum_value(value);
    return 0;
}

static int require_bytevector_range_status(NplBytevector *bytes,
                                           NplVal start_value, NplVal end_value,
                                           const char *who, uint32_t *start,
                                           uint32_t *end, NplVal *err_out)
{
    if (require_nonnegative_count_status(start_value, who, start, err_out) != 0)
        return 1;
    if (require_nonnegative_count_status(end_value, who, end, err_out) != 0)
        return 1;
    if (*start > *end || *end > bytes->length) {
        *err_out = npl_make_error_object_internal(
            "error", who, "index out of range",
            npl_cons(start_value, npl_cons(end_value, npl_nil())));
        return 1;
    }
    return 0;
}

int npl_read_bytevector_status(int64_t argc, NplVal *argv, NplVal *out)
{
    if (argc != 2) {
        fprintf(stderr, "read-bytevector: internal arity mismatch\n");
        exit(1);
    }
    NPL_PORT_GUARD(argv[1]);
    uint32_t count = 0;
    if (require_nonnegative_count_status(argv[0], "read-bytevector",
                                         &count, out) != 0)
        return 1;
    NplPort *port = NULL;
    if (require_port_mode_status(argv[1], NPL_PORT_INPUT, NPL_PORT_BINARY,
                                 "read-bytevector", &port, out) != 0)
        return 1;
    NPL_HANDLE_SCOPE(scope);
    NplVal value = make_byte_buffer(count);
    /* The blocking read gets an interior pointer. Keep its owning object
     * reachable even if the compiler has discarded the tagged value. */
    npl_handle_new(value);
    NplBytevector *bytes = (NplBytevector *)npl_header(value);
    size_t got = 0;
    if (port_read_bytes_status(port, bytes->data, count, &got, out) != 0)
        return 1;
    if (got == 0 && count != 0) { *out = g_eof_object; return 0; }
    bytes->length = (uint32_t)got;
    bytes->capacity = (uint32_t)got;
    *out = value;
    return 0;
}

NplVal npl_read_bytevector(int64_t argc, NplVal *argv)
{
    NplVal out = npl_false();
    if (npl_read_bytevector_status(argc, argv, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_read_bytevector_into_status(int64_t argc, NplVal *argv, NplVal *out)
{
    if (argc != 4) {
        fprintf(stderr, "read-bytevector!: internal arity mismatch\n");
        exit(1);
    }
    NPL_PORT_GUARD(argv[1]);
    NplBytevector *bytes = NULL;
    if (require_bytevector_status(argv[0], "read-bytevector!", &bytes, out) != 0)
        return 1;
    if (npl_header_is_immutable(&bytes->header)) {
        *out = npl_make_error_object_internal("error", "read-bytevector!",
                                              "cannot mutate a literal",
                                              argv[0]);
        return 1;
    }
    NplPort *port = NULL;
    if (require_port_mode_status(argv[1], NPL_PORT_INPUT, NPL_PORT_BINARY,
                                 "read-bytevector!", &port, out) != 0)
        return 1;
    uint32_t start = 0, end = 0;
    if (require_bytevector_range_status(bytes, argv[2], argv[3],
                                        "read-bytevector!", &start, &end,
                                        out) != 0)
        return 1;
    NPL_HANDLE_SCOPE(scope);
    npl_handle_new(argv[0]);
    size_t got = 0;
    if (port_read_bytes_status(port, bytes->data + start, end - start,
                               &got, out) != 0)
        return 1;
    if (got == 0 && end != start) { *out = g_eof_object; return 0; }
    *out = npl_fixnum((int64_t)got);
    return 0;
}

NplVal npl_read_bytevector_into(int64_t argc, NplVal *argv)
{
    NplVal out = npl_false();
    if (npl_read_bytevector_into_status(argc, argv, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_write_bytevector_status(int64_t argc, NplVal *argv, NplVal *out)
{
    if (argc != 4) {
        fprintf(stderr, "write-bytevector: internal arity mismatch\n");
        exit(1);
    }
    NPL_PORT_GUARD(argv[1]);
    NplBytevector *bytes = NULL;
    if (require_bytevector_status(argv[0], "write-bytevector", &bytes, out) != 0)
        return 1;
    NplPort *port = NULL;
    if (require_port_mode_status(argv[1], NPL_PORT_OUTPUT, NPL_PORT_BINARY,
                                 "write-bytevector", &port, out) != 0)
        return 1;
    uint32_t start = 0, end = 0;
    if (require_bytevector_range_status(bytes, argv[2], argv[3],
                                        "write-bytevector", &start, &end,
                                        out) != 0)
        return 1;
    NPL_HANDLE_SCOPE(scope);
    npl_handle_new(argv[0]);
    if (port_write_bytes_status(port, bytes->data + start, end - start,
                                "write-bytevector", out) != 0)
        return 1;
    *out = npl_unspecified();
    return 0;
}

NplVal npl_write_bytevector(int64_t argc, NplVal *argv)
{
    NplVal out = npl_false();
    if (npl_write_bytevector_status(argc, argv, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_eof_object(void) { return g_eof_object; }
NplVal npl_eof_object_p(NplVal value)
{
    return value == g_eof_object ? npl_true() : npl_false();
}
/* ---- private interface for write.c, read.c, io.c (port.h) ---- */

int npl_port_value_status_internal(NplVal value, const char *who,
                                   NplPort **port_out, NplVal *err_out)
{
    return port_value_status(value, who, port_out, err_out);
}

int npl_port_require_mode_status_internal(NplVal value, uint32_t access,
                                          uint32_t kind, const char *who,
                                          NplPort **port_out, NplVal *err_out)
{
    return require_port_mode_status(value, access, kind, who, port_out, err_out);
}

NplPort *npl_port_value_internal(NplVal value, const char *who)
{
    NplPort *port = NULL;
    NplVal err = npl_false();
    if (port_value_status(value, who, &port, &err) != 0) npl_raise_record(err);
    return port;
}

NplPort *npl_port_require_mode_internal(NplVal value, uint32_t access,
                                        uint32_t kind, const char *who)
{
    NplPort *port = NULL;
    NplVal err = npl_false();
    if (require_port_mode_status(value, access, kind, who, &port, &err) != 0)
        npl_raise_record(err);
    return port;
}

void npl_port_write_bytes_internal(NplPort *port, const uint8_t *bytes,
                                   size_t count, const char *who)
{
    port_write_bytes(port, bytes, count, who);
}

void npl_port_unread_bytes_internal(NplPort *port, const uint8_t *bytes,
                                    size_t count)
{
    port_unread_bytes(port, bytes, count);
}

int npl_port_read_byte_raw_internal(NplPort *port)
{
    return port_read_byte_raw(port);
}

int npl_port_read_char_internal(NplPort *port)
{
    return read_utf8_char(port);
}

void npl_port_write_char_internal(NplPort *port, uint32_t code)
{
    uint8_t bytes[4];
    size_t count = npl_utf8_encode_internal(code, bytes);
    port_write_bytes(port, bytes, count, "write");
}

NplVal npl_port_mid_line_p(NplVal value)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_PORT)
        return npl_false();
    const NplPort *port = (const NplPort *)npl_header(value);
    return (port->mode & NPL_PORT_MID_LINE) != 0 ? npl_true() : npl_false();
}

NplVal npl_port_eof_internal(void)
{
    return g_eof_object;
}
