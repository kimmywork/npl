/* Run-time foreign calls for npli (.agents/archive/design/design-primitives.md, section 5,
 * level A): load shared libraries and turn C functions written against
 * npl.h (NplVal arguments and result) into NPL procedures. All such
 * functions share one ABI, so fixed trampolines for 0..8 arguments cover
 * them without libffi. Library naming, search paths, and error policy are
 * NPL: src/repl/main.scm loads libraries (npli -l) and
 * lib/scheme/internal/evaluator-session.scm binds declared C primitives.
 *
 * Symbols resolve through the whole process (RTLD_DEFAULT): the host's own
 * runtime functions and every library loaded here with RTLD_GLOBAL. */

#define _DARWIN_C_SOURCE
#define _GNU_SOURCE

#include "port.h"
#ifdef _WIN32
#include "os-win32.h"
#else
#include <dlfcn.h>
#endif
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FFI_MAX_ARGUMENTS 8

static int ffi_set_error(const char *who, const char *message,
                         NplVal irritant, NplVal *out)
{
    *out = npl_make_error_object_internal("error", who, message, irritant);
    return 1;
}

static int ffi_integer_error_status(const char *who, const char *ctype,
                                    NplVal value, NplVal *err_out)
{
    char message[96];
    snprintf(message, sizeof message,
             "expected an exact integer that fits C %s", ctype);
    return ffi_set_error(who, message, value, err_out);
}

/* ---- C pointers ---- */

NplVal npl_pointer(void *address)
{
    NplPointer *pointer = (NplPointer *)npl_alloc_object(sizeof(NplPointer));
    pointer->header.tag = BOX_POINTER;
    pointer->header.flags = 0;
    pointer->address = address;
    pointer->base = address;
    pointer->size = 0;
    pointer->offset = 0;
    pointer->sized = 0;
    pointer->owned = 0;
    pointer->block = npl_nil();
    return (NplVal)(uintptr_t)pointer | TAG_BOXED;
}

int npl_is_pointer(NplVal value)
{
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_POINTER;
}

int npl_pointer_address_status(NplVal value, const char *who,
                               void **address_out, NplVal *err_out)
{
    if (!npl_is_pointer(value))
        return ffi_set_error(who, "expected a pointer", value, err_out);
    *address_out = ((NplPointer *)npl_header(value))->address;
    return 0;
}

void *npl_pointer_address(NplVal value, const char *who)
{
    void *address = NULL;
    NplVal err = npl_nil();
    if (npl_pointer_address_status(value, who, &address, &err) != 0)
        npl_raise_record(err);
    return address;
}

NplVal npl_pointer_p(NplVal value)
{
    return npl_is_pointer(value) ? npl_true() : npl_false();
}

int npl_pointer_null_p_status(NplVal value, NplVal *out)
{
    void *address = NULL;
    if (npl_pointer_address_status(value, "pointer-null?", &address, out) != 0)
        return 1;
    *out = address ? npl_false() : npl_true();
    return 0;
}

NplVal npl_pointer_null_p(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_pointer_null_p_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_null_pointer(void)
{
    return npl_pointer(NULL);
}

/* The address as an exact integer, for display and hashing. */
int npl_pointer_to_integer_status(NplVal value, NplVal *out)
{
    void *raw = NULL;
    if (npl_pointer_address_status(value, "pointer->integer", &raw, out) != 0)
        return 1;
    uintptr_t address = (uintptr_t)raw;
    char text[24];
    snprintf(text, sizeof text, "%llu", (unsigned long long)address);
    *out = npl_integer_from_string(npl_string(text, (uint32_t)strlen(text)));
    return 0;
}

NplVal npl_pointer_to_integer(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_pointer_to_integer_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* ---- C type conversions for generated stubs ----
 * nplc --emit=c-stubs (src/compiler/frontend/c-functions.scm) chooses the
 * conversion and the C range for each declared type; these check and
 * convert. Integers outside the fixnum range go through their decimal
 * text, which is rare and keeps the bignum representation private. */

/* Fixnums hold 62-bit signed values. */
#define FFI_FIXNUM_LIMIT (INT64_C(1) << 61)

/* The decimal text of an exact integer, NUL-terminated, or 0 when it is
 * too long for any 64-bit value. */
static int ffi_integer_text(NplVal value, char *text, size_t size)
{
    NplVal string = npl_number_to_string(value);
    size_t length;
    int owned;
    const char *bytes =
        npl_string_utf8((const NplString *)npl_header(string), &length, &owned);
    int fits = length < size;
    if (fits) {
        memcpy(text, bytes, length);
        text[length] = '\0';
    }
    if (owned) free((void *)bytes);
    return fits;
}

int npl_ffi_to_int64_status(NplVal value, int64_t minimum, int64_t maximum,
                            const char *ctype, const char *who,
                            int64_t *val_out, NplVal *err_out)
{
    int64_t result = 0;
    if (npl_is_fixnum(value)) {
        result = npl_fixnum_value(value);
    } else if (npl_integer_p(value) == npl_true()) {
        char text[24];
        if (!ffi_integer_text(value, text, sizeof text))
            return ffi_integer_error_status(who, ctype, value, err_out);
        errno = 0;
        long long parsed = strtoll(text, NULL, 10);
        if (errno == ERANGE)
            return ffi_integer_error_status(who, ctype, value, err_out);
        result = (int64_t)parsed;
    } else {
        return ffi_integer_error_status(who, ctype, value, err_out);
    }
    if (result < minimum || result > maximum)
        return ffi_integer_error_status(who, ctype, value, err_out);
    *val_out = result;
    return 0;
}

int64_t npl_ffi_to_int64(NplVal value, int64_t minimum, int64_t maximum,
                         const char *ctype, const char *who)
{
    int64_t result = 0;
    NplVal err = npl_nil();
    if (npl_ffi_to_int64_status(value, minimum, maximum, ctype, who,
                                &result, &err) != 0)
        npl_raise_record(err);
    return result;
}

int npl_ffi_to_uint64_status(NplVal value, uint64_t maximum,
                             const char *ctype, const char *who,
                             uint64_t *val_out, NplVal *err_out)
{
    uint64_t result = 0;
    if (npl_is_fixnum(value)) {
        if (npl_fixnum_value(value) < 0)
            return ffi_integer_error_status(who, ctype, value, err_out);
        result = (uint64_t)npl_fixnum_value(value);
    } else if (npl_integer_p(value) == npl_true()) {
        char text[24];
        if (!ffi_integer_text(value, text, sizeof text) || text[0] == '-')
            return ffi_integer_error_status(who, ctype, value, err_out);
        errno = 0;
        unsigned long long parsed = strtoull(text, NULL, 10);
        if (errno == ERANGE)
            return ffi_integer_error_status(who, ctype, value, err_out);
        result = (uint64_t)parsed;
    } else {
        return ffi_integer_error_status(who, ctype, value, err_out);
    }
    if (result > maximum)
        return ffi_integer_error_status(who, ctype, value, err_out);
    *val_out = result;
    return 0;
}

uint64_t npl_ffi_to_uint64(NplVal value, uint64_t maximum, const char *ctype,
                           const char *who)
{
    uint64_t result = 0;
    NplVal err = npl_nil();
    if (npl_ffi_to_uint64_status(value, maximum, ctype, who,
                                 &result, &err) != 0)
        npl_raise_record(err);
    return result;
}

int npl_ffi_to_double_status(NplVal value, const char *who,
                             double *val_out, NplVal *err_out)
{
    if (npl_number_p(value) != npl_true() || npl_is_complex(value))
        return ffi_set_error(who, "expected a real number", value, err_out);
    *val_out = npl_real_double(value);
    return 0;
}

double npl_ffi_to_double(NplVal value, const char *who)
{
    double result = 0.0;
    NplVal err = npl_nil();
    if (npl_ffi_to_double_status(value, who, &result, &err) != 0)
        npl_raise_record(err);
    return result;
}

/* Scheme truth: only #f is false. */
int npl_ffi_to_bool(NplVal value)
{
    return value != npl_false();
}

int npl_ffi_to_pointer_status(NplVal value, const char *who,
                              void **val_out, NplVal *err_out)
{
    return npl_pointer_address_status(value, who, val_out, err_out);
}

void *npl_ffi_to_pointer(NplVal value, const char *who)
{
    return npl_pointer_address(value, who);
}

/* A C string argument: a string whose UTF-8 has no NUL byte. */
int npl_ffi_check_string_status(NplVal value, const char *who, NplVal *err_out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_STRING)
        return ffi_set_error(who, "expected a string", value, err_out);
    size_t length;
    int owned;
    const char *bytes =
        npl_string_utf8((const NplString *)npl_header(value), &length, &owned);
    int has_nul = memchr(bytes, '\0', length) != NULL;
    if (owned) free((void *)bytes);
    if (has_nul)
        return ffi_set_error(who, "string contains a null character",
                             value, err_out);
    return 0;
}

void npl_ffi_check_string(NplVal value, const char *who)
{
    NplVal err = npl_nil();
    if (npl_ffi_check_string_status(value, who, &err) != 0)
        npl_raise_record(err);
}

/* A malloc'd UTF-8 copy of a checked string; the stub frees it after the
 * call and after boxing results, which may point into it. */
char *npl_ffi_copy_string(NplVal value)
{
    return npl_c_string_internal((const NplString *)npl_header(value));
}

void npl_ffi_free(void *memory)
{
    free(memory);
}

NplVal npl_ffi_from_int64(int64_t value)
{
    if (value > -FFI_FIXNUM_LIMIT && value < FFI_FIXNUM_LIMIT)
        return npl_fixnum(value);
    char text[24];
    snprintf(text, sizeof text, "%lld", (long long)value);
    return npl_integer_from_string(npl_string(text, (uint32_t)strlen(text)));
}

NplVal npl_ffi_from_uint64(uint64_t value)
{
    if (value < (uint64_t)FFI_FIXNUM_LIMIT) return npl_fixnum((int64_t)value);
    char text[24];
    snprintf(text, sizeof text, "%llu", (unsigned long long)value);
    return npl_integer_from_string(npl_string(text, (uint32_t)strlen(text)));
}

NplVal npl_ffi_from_double(double value)
{
    return npl_float(value);
}

NplVal npl_ffi_from_bool(int value)
{
    return value ? npl_true() : npl_false();
}

/* A copy of a NUL-terminated UTF-8 result; NULL is #f. */
NplVal npl_ffi_from_string(const char *text)
{
    if (!text) return npl_false();
    return npl_string_from_utf8((const uint8_t *)text, strlen(text),
                                BOX_STRING);
}

NplVal npl_ffi_from_pointer(void *address)
{
    return npl_pointer(address);
}

static int ffi_pair_p(NplVal value)
{
    return npl_is_pair(value);
}

static int ffi_string_is(NplVal value, const char *text)
{
    const NplString *string;
    size_t length = strlen(text);
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_STRING)
        return 0;
    /* Descriptor type strings are ASCII and stored inline; compare them
     * without allocating a temporary string on every C call. */
    string = (const NplString *)npl_header(value);
    return string->length == length &&
           memcmp(string->data, text, length) == 0;
}

static NplVal ffi_assq(NplVal key, NplVal list)
{
    while (ffi_pair_p(list)) {
        NplVal entry = npl_car(list);
        if (ffi_pair_p(entry) && npl_car(entry) == key) return entry;
        list = npl_cdr(list);
    }
    return npl_false();
}

static int ffi_struct_size_status(NplVal descriptor, NplVal view,
                                  const char *who, size_t *size_out,
                                  NplVal *err_out)
{
    NplVal entry = ffi_assq(npl_symbol("size", 4), descriptor);
    if (!ffi_pair_p(entry) || !npl_is_fixnum(npl_cdr(entry)))
        return ffi_set_error(who, "malformed C struct descriptor",
                             view, err_out);
    if (npl_fixnum_value(npl_cdr(entry)) < 0)
        return ffi_set_error(who, "malformed C struct descriptor",
                             view, err_out);
    *size_out = (size_t)npl_fixnum_value(npl_cdr(entry));
    return 0;
}

/* A struct argument must be a matching define-c-struct view.  Checking the
 * descriptor type, the record length, and the pointer's live extent keeps an
 * ordinary record, another struct type, a freed allocation, or a short view
 * from reaching C. */
int npl_ffi_struct_pointer_status(NplVal value, const char *expected,
                                  const char *who, void **val_out,
                                  NplVal *err_out)
{
    NplVector *record;
    NplVal descriptor;
    NplVal type_entry;
    NplVal pointer_value;
    NplPointer *pointer;
    size_t size = 0;
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_RECORD)
        return ffi_set_error(who, "expected a C struct view", value, err_out);
    record = (NplVector *)npl_header(value);
    if (record->length < 3)
        return ffi_set_error(who, "expected a C struct view", value, err_out);
    descriptor = record->data[2];
    type_entry = ffi_assq(npl_symbol("c-type", 6), descriptor);
    if (npl_is_false(type_entry) || !ffi_pair_p(type_entry) ||
        !ffi_string_is(npl_cdr(type_entry), expected))
        return ffi_set_error(who, "C struct view has the wrong type",
                             value, err_out);
    if (ffi_struct_size_status(descriptor, value, who, &size, err_out) != 0)
        return 1;
    pointer_value = record->data[1];
    if (!npl_is_pointer(pointer_value))
        return ffi_set_error(who, "C struct view has no pointer",
                             value, err_out);
    pointer = (NplPointer *)npl_header(pointer_value);
    if (pointer->address == NULL)
        return ffi_set_error(who, "C struct view is not live", value, err_out);
    if (pointer->sized) {
        NplFfiBlock *block = NULL;
        if (npl_is_boxed(pointer->block) &&
            npl_header(pointer->block)->tag == BOX_FFI_BLOCK)
            block = (NplFfiBlock *)npl_header(pointer->block);
        if (block == NULL || !block->live)
            return ffi_set_error(who, "C struct view was freed",
                                 value, err_out);
        if (pointer->size < size)
            return ffi_set_error(who,
                "C struct view is shorter than its C type", value, err_out);
    }
    *val_out = pointer->address;
    return 0;
}

void *npl_ffi_struct_pointer(NplVal value, const char *expected,
                             const char *who)
{
    void *address = NULL;
    NplVal err = npl_nil();
    if (npl_ffi_struct_pointer_status(value, expected, who,
                                      &address, &err) != 0)
        npl_raise_record(err);
    return address;
}

NplVal npl_ffi_unspecified(void)
{
    return npl_unspecified();
}

NplVal npl_ffi_values(int64_t count, NplVal *values)
{
    return npl_make_values(count, values);
}

/* (ffi-load-library path): #t, or the loader's message as a string. */
int npl_ffi_load_library_status(NplVal path_value, NplVal *out)
{
    const NplString *path_str = NULL;
    if (npl_require_bytes_status_internal(path_value, "ffi-load-library",
                                 &path_str, out) != 0)
        return 1;
    char *path = npl_c_string_internal(path_str);
#ifdef _WIN32
    char message[256];
    int ok = npl_win32_dlopen(path, message, sizeof(message));
    free(path);
    if (ok) {
        *out = npl_true();
        return 0;
    }
    *out = npl_string(message, (uint32_t)strlen(message));
    return 0;
#else
    void *handle = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
    free(path);
    if (handle) {
        *out = npl_true();
        return 0;
    }
    const char *message = dlerror();
    if (!message) message = "cannot load library";
    *out = npl_string(message, (uint32_t)strlen(message));
    return 0;
#endif
}

NplVal npl_ffi_load_library(NplVal path_value)
{
    NplVal out = npl_nil();
    if (npl_ffi_load_library_status(path_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

typedef NplVal (*FfiFunction0)(void);
typedef NplVal (*FfiFunction1)(NplVal);
typedef NplVal (*FfiFunction2)(NplVal, NplVal);
typedef NplVal (*FfiFunction3)(NplVal, NplVal, NplVal);
typedef NplVal (*FfiFunction4)(NplVal, NplVal, NplVal, NplVal);
typedef NplVal (*FfiFunction5)(NplVal, NplVal, NplVal, NplVal, NplVal);
typedef NplVal (*FfiFunction6)(NplVal, NplVal, NplVal, NplVal, NplVal,
                               NplVal);
typedef NplVal (*FfiFunction7)(NplVal, NplVal, NplVal, NplVal, NplVal,
                               NplVal, NplVal);
typedef NplVal (*FfiFunction8)(NplVal, NplVal, NplVal, NplVal, NplVal,
                               NplVal, NplVal, NplVal);

/* The closure environment is the function address as a fixnum. ISO C has
 * no conversion from an object pointer to a function pointer, so dlsym's
 * result is copied into the function pointer (the POSIX idiom). */
static void *ffi_address(NplVal environment)
{
    return (void *)(uintptr_t)npl_fixnum_value(environment);
}

/* CPS closure ABI: argv holds the arguments, then the continuation; the
 * caller checked the closure's arity. */
static NplVal ffi_return(NplVal continuation, NplVal result)
{
    npl_tail_request_closure(continuation, 1, &result);
    return npl_nil();
}

#define FFI_CALL(n, call)                                                    \
    static NplVal ffi_call_##n(NplVal environment, int64_t argc,            \
                               NplVal *argv)                                \
    {                                                                       \
        FfiFunction##n function;                                            \
        void *address = ffi_address(environment);                           \
        (void)argc;                                                         \
        memcpy(&function, &address, sizeof function);                       \
        return ffi_return(argv[n], call);                                   \
    }

FFI_CALL(0, function())
FFI_CALL(1, function(argv[0]))
FFI_CALL(2, function(argv[0], argv[1]))
FFI_CALL(3, function(argv[0], argv[1], argv[2]))
FFI_CALL(4, function(argv[0], argv[1], argv[2], argv[3]))
FFI_CALL(5, function(argv[0], argv[1], argv[2], argv[3], argv[4]))
FFI_CALL(6, function(argv[0], argv[1], argv[2], argv[3], argv[4], argv[5]))
FFI_CALL(7, function(argv[0], argv[1], argv[2], argv[3], argv[4], argv[5],
                     argv[6]))
FFI_CALL(8, function(argv[0], argv[1], argv[2], argv[3], argv[4], argv[5],
                     argv[6], argv[7]))

static const NplGenericFunction FFI_TRAMPOLINES[FFI_MAX_ARGUMENTS + 1] = {
    ffi_call_0, ffi_call_1, ffi_call_2, ffi_call_3, ffi_call_4,
    ffi_call_5, ffi_call_6, ffi_call_7, ffi_call_8,
};

/* (ffi-procedure symbol count): a procedure of count arguments calling the
 * C function symbol, or #f when no loaded code defines symbol. */
int npl_ffi_procedure_status(NplVal symbol_value, NplVal count_value,
                             NplVal *out)
{
    if (!npl_is_fixnum(count_value) || npl_fixnum_value(count_value) < 0 ||
        npl_fixnum_value(count_value) > FFI_MAX_ARGUMENTS)
        return ffi_set_error("ffi-procedure",
                             "expected an argument count from 0 to 8",
                             count_value, out);
    const NplString *sym_str = NULL;
    if (npl_require_bytes_status_internal(symbol_value, "ffi-procedure",
                                 &sym_str, out) != 0)
        return 1;
    char *symbol = npl_c_string_internal(sym_str);
#ifdef _WIN32
    void *address = npl_win32_dlsym_default(symbol);
#else
    void *address = dlsym(RTLD_DEFAULT, symbol);
#endif
    free(symbol);
    if (!address) {
        *out = npl_false();
        return 0;
    }
    NplVal environment = npl_fixnum((int64_t)(uintptr_t)address);
    if (ffi_address(environment) != address)
        return ffi_set_error("ffi-procedure", "address out of fixnum range",
                             symbol_value, out);
    int64_t count = npl_fixnum_value(count_value);
    *out = npl_make_closure(FFI_TRAMPOLINES[count], environment, count + 1);
    return 0;
}

NplVal npl_ffi_procedure(NplVal symbol_value, NplVal count_value)
{
    NplVal out = npl_nil();
    if (npl_ffi_procedure_status(symbol_value, count_value, &out) != 0)
        npl_raise_record(out);
    return out;
}
