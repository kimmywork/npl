#include "npl.h"
#include <stdio.h>
#include <stdlib.h>

static NplBytevector *check_bytevector(NplVal value, const char *who,
                                       NplVal *out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_BYTEVECTOR) {
        *out = npl_make_error_object_internal("error", who,
                                              "expected a bytevector", value);
        return NULL;
    }
    return (NplBytevector *)npl_header(value);
}

int npl_make_bytevector_status(int64_t argc, NplVal *argv, NplVal *out)
{
    if (argc < 0 || (uint64_t)argc > UINT32_MAX) {
        fprintf(stderr, "bytevector: unsupported length\n");
        exit(1);
    }
    for (int64_t i = 0; i < argc; i++) {
        int64_t byte = npl_fixnum_value(argv[i]);
        if (!npl_is_fixnum(argv[i]) || byte < 0 || byte > 255) {
            *out = npl_make_error_object_internal("error", "bytevector",
                                                  "expected a byte", argv[i]);
            return 1;
        }
    }
    NplBytevector *vector = (NplBytevector *)npl_alloc_object(
        sizeof(NplBytevector) + (size_t)argc);
    vector->header.tag = BOX_BYTEVECTOR;
    vector->header.flags = 0;
    vector->length = (uint32_t)argc;
    vector->capacity = (uint32_t)argc;
    for (int64_t i = 0; i < argc; i++)
        vector->data[i] = (uint8_t)npl_fixnum_value(argv[i]);
    *out = (NplVal)(uintptr_t)vector | TAG_BOXED;
    return 0;
}

NplVal npl_make_bytevector(int64_t argc, NplVal *argv)
{
    NplVal out = npl_nil();
    if (npl_make_bytevector_status(argc, argv, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_bytevector_length_status(NplVal value, NplVal *out)
{
    NplBytevector *vector = check_bytevector(value, "bytevector-length", out);
    if (!vector) return 1;
    *out = npl_fixnum(vector->length);
    return 0;
}

NplVal npl_bytevector_length(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_bytevector_length_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_bytevector_ref_status(NplVal value, NplVal index, NplVal *out)
{
    NplBytevector *vector = check_bytevector(value, "bytevector-u8-ref", out);
    if (!vector) return 1;
    if (!npl_is_fixnum(index)) {
        *out = npl_make_error_object_internal("error", "bytevector-u8-ref",
                                              "expected an exact integer index",
                                              index);
        return 1;
    }
    int64_t i = npl_fixnum_value(index);
    if (i < 0 || (uint64_t)i >= vector->length) {
        *out = npl_make_error_object_internal("error", "bytevector-u8-ref",
                                              "index out of range", index);
        return 1;
    }
    *out = npl_fixnum(vector->data[i]);
    return 0;
}

NplVal npl_bytevector_ref(NplVal value, NplVal index)
{
    NplVal out = npl_nil();
    if (npl_bytevector_ref_status(value, index, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_bytevector_set_status(NplVal value, NplVal index, NplVal element,
                              NplVal *out)
{
    NplBytevector *vector = check_bytevector(value, "bytevector-u8-set!", out);
    if (!vector) return 1;
    if (npl_header_is_immutable(&vector->header)) {
        *out = npl_make_error_object_internal("error", "bytevector-u8-set!",
                                              "cannot mutate a literal", value);
        return 1;
    }
    if (!npl_is_fixnum(index)) {
        *out = npl_make_error_object_internal("error", "bytevector-u8-set!",
                                              "expected an exact integer index",
                                              index);
        return 1;
    }
    int64_t i = npl_fixnum_value(index);
    if (i < 0 || (uint64_t)i >= vector->length) {
        *out = npl_make_error_object_internal("error", "bytevector-u8-set!",
                                              "index out of range", index);
        return 1;
    }
    int64_t byte = npl_fixnum_value(element);
    if (!npl_is_fixnum(element) || byte < 0 || byte > 255) {
        *out = npl_make_error_object_internal("error", "bytevector-u8-set!",
                                              "expected a byte", element);
        return 1;
    }
    vector->data[i] = (uint8_t)byte;
    *out = npl_unspecified();
    return 0;
}

NplVal npl_bytevector_set(NplVal value, NplVal index, NplVal element)
{
    NplVal out = npl_nil();
    if (npl_bytevector_set_status(value, index, element, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_bytevector_p(NplVal value)
{
    return (npl_is_boxed(value) && npl_header(value)->tag == BOX_BYTEVECTOR)
        ? npl_true() : npl_false();
}
