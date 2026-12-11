#include "npl.h"
#include <stdio.h>
#include <stdlib.h>

static NplBytevector *require_bytevector(NplVal value, const char *who)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_BYTEVECTOR)
        npl_primitive_error(who, "expected a bytevector", value);
    return (NplBytevector *)npl_header(value);
}

NplVal npl_make_bytevector(int64_t argc, NplVal *argv)
{
    if (argc < 0 || (uint64_t)argc > UINT32_MAX) {
        fprintf(stderr, "bytevector: unsupported length\n");
        exit(1);
    }
    NplBytevector *vector = (NplBytevector *)npl_alloc_object(
        sizeof(NplBytevector) + (size_t)argc);
    vector->header.tag = BOX_BYTEVECTOR;
    vector->header.flags = 0;
    vector->length = (uint32_t)argc;
    vector->capacity = (uint32_t)argc;
    /* On a bad byte the partly filled bytevector is unreachable garbage. */
    for (int64_t i = 0; i < argc; i++) {
        int64_t byte = npl_fixnum_value(argv[i]);
        if (!npl_is_fixnum(argv[i]) || byte < 0 || byte > 255)
            npl_primitive_error("bytevector", "expected a byte", argv[i]);
        vector->data[i] = (uint8_t)byte;
    }
    return (NplVal)(uintptr_t)vector | TAG_BOXED;
}

NplVal npl_bytevector_length(NplVal value)
{
    return npl_fixnum(require_bytevector(value, "bytevector-length")->length);
}

NplVal npl_bytevector_ref(NplVal value, NplVal index)
{
    NplBytevector *vector = require_bytevector(value, "bytevector-u8-ref");
    if (!npl_is_fixnum(index))
        npl_primitive_error("bytevector-u8-ref",
                            "expected an exact integer index", index);
    int64_t i = npl_fixnum_value(index);
    if (i < 0 || (uint64_t)i >= vector->length)
        npl_primitive_error("bytevector-u8-ref", "index out of range", index);
    return npl_fixnum(vector->data[i]);
}

NplVal npl_bytevector_set(NplVal value, NplVal index, NplVal element)
{
    NplBytevector *vector = require_bytevector(value, "bytevector-u8-set!");
    if (npl_header_is_immutable(&vector->header))
        npl_primitive_error("bytevector-u8-set!", "cannot mutate a literal",
                            value);
    if (!npl_is_fixnum(index))
        npl_primitive_error("bytevector-u8-set!",
                            "expected an exact integer index", index);
    int64_t i = npl_fixnum_value(index);
    if (i < 0 || (uint64_t)i >= vector->length)
        npl_primitive_error("bytevector-u8-set!", "index out of range", index);
    int64_t byte = npl_fixnum_value(element);
    if (!npl_is_fixnum(element) || byte < 0 || byte > 255)
        npl_primitive_error("bytevector-u8-set!", "expected a byte", element);
    vector->data[i] = (uint8_t)byte;
    return npl_unspecified();
}

NplVal npl_bytevector_p(NplVal value)
{
    return (npl_is_boxed(value) && npl_header(value)->tag == BOX_BYTEVECTOR)
        ? npl_true() : npl_false();
}
