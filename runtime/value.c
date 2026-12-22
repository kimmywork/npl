/* Runtime value representation and collection operations. */

#include "bibop.h"
#include "npl.h"
#include "thread.h"
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

NplVal npl_little_endian_p(void)
{
    union { uint16_t value; uint8_t bytes[2]; } probe;
    probe.value = 1;
    return probe.bytes[0] ? npl_true() : npl_false();
}

/* ---- Value constructors ---- */

/* A pair's four words are all written below, so the payload need not be
 * cleared first -- and cons is the hottest allocation in the runtime. */
NplVal npl_cons(NplVal car, NplVal cdr) {
    NplPair *p = npl_bibop_alloc_pair();
    p->car = car;
    p->cdr = cdr;
    return npl_make_pair_val(p);
}

NplVal npl_string_p(NplVal value)
{
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_STRING
        ? npl_true() : npl_false();
}


NplVal npl_float(double v) {
    NplFloat *f = (NplFloat *)npl_alloc_object_uninit(sizeof(NplFloat));
    f->header.tag = BOX_FLOAT;
    f->header.flags = 0;
    f->value = v;
    return (NplVal)(uintptr_t)f | TAG_BOXED;
}

/* (record type field ...): a record instance; data[0] holds the type. */
NplVal npl_make_record(int64_t argc, NplVal *argv)
{
    if (argc < 1) {
        fprintf(stderr, "record: needs a type\n");
        exit(1);
    }
    NplVal record = npl_make_vector(argc, argv);
    npl_header(record)->tag = BOX_RECORD;
    return record;
}

static int require_record_status(NplVal value, NplVal type, const char *who,
                                 NplVector **rec_out, NplVal *err_out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_RECORD ||
        ((NplVector *)npl_header(value))->data[0] != type) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "wrong record type", value);
        return 1;
    }
    *rec_out = (NplVector *)npl_header(value);
    return 0;
}

NplVal npl_record_p(NplVal value, NplVal type)
{
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_RECORD &&
           ((NplVector *)npl_header(value))->data[0] == type
        ? npl_true() : npl_false();
}

/* Field indexes are 1-based (slot 0 is the type).  The expansion normally
 * supplies a constant, but internal primitives and malformed emitted code can
 * reach these with an arbitrary index, so validate it here too. */
static int record_field_index_status(NplVector *record, NplVal index,
                                     const char *who, int64_t *field_out,
                                     NplVal *err_out)
{
    if (!npl_is_fixnum(index)) {
        *err_out = npl_make_error_object_internal(
            "error", who, "expected an exact integer index", index);
        return 1;
    }
    int64_t field = npl_fixnum_value(index);
    if (field < 1 || (uint64_t)field >= (uint64_t)record->length) {
        *err_out = npl_make_error_object_internal(
            "error", who, "record index out of bounds", index);
        return 1;
    }
    *field_out = field;
    return 0;
}

int npl_record_ref_status(NplVal value, NplVal type, NplVal index, NplVal *out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_RECORD ||
        ((NplVector *)npl_header(value))->data[0] != type) {
        *out = npl_make_error_object_internal("error", "record accessor",
                                              "wrong record type", value);
        return 1;
    }
    NplVector *record = (NplVector *)npl_header(value);
    if (!npl_is_fixnum(index)) {
        *out = npl_make_error_object_internal("error", "record accessor",
                                              "expected an exact integer index",
                                              index);
        return 1;
    }
    int64_t field = npl_fixnum_value(index);
    if (field < 1 || (uint64_t)field >= (uint64_t)record->length) {
        *out = npl_make_error_object_internal("error", "record accessor",
                                              "record index out of bounds",
                                              index);
        return 1;
    }
    *out = record->data[field];
    return 0;
}

NplVal npl_record_ref(NplVal value, NplVal type, NplVal index)
{
    NplVal out = npl_nil();
    if (npl_record_ref_status(value, type, index, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_record_set_status(NplVal value, NplVal type, NplVal index, NplVal field,
                          NplVal *out)
{
    NplVector *record = NULL;
    int64_t slot = 0;
    if (require_record_status(value, type, "record modifier", &record, out) != 0)
        return 1;
    if (record_field_index_status(record, index, "record modifier", &slot, out) != 0)
        return 1;
    record->data[slot] = field;
    npl_gc_write_barrier(record, field);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_record_set(NplVal value, NplVal type, NplVal index, NplVal field)
{
    NplVal out = npl_nil();
    if (npl_record_set_status(value, type, index, field, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* A record type made by define-record-type (.agents/archive/design/design-data.md section 2)
 * is itself a record: (npl-record-type name (field ...)). Its instances
 * hold it in slot 0; error objects and other runtime records hold a symbol
 * there instead. The tag is interned once and never collected. */
static NplVal g_record_type_tag = 0;

NplVal npl_record_type(NplVal name, NplVal fields)
{
    if (!g_record_type_tag)
        g_record_type_tag = npl_symbol("npl-record-type", 15);
    NplVal slots[3] = { g_record_type_tag, name, fields };
    return npl_make_record(3, slots);
}

int npl_record_type_p_internal(NplVal value)
{
    return g_record_type_tag && npl_is_boxed(value) &&
           npl_header(value)->tag == BOX_RECORD &&
           ((NplVector *)npl_header(value))->length == 3 &&
           ((NplVector *)npl_header(value))->data[0] == g_record_type_tag;
}

/* The record type of an instance of a define-record-type type; #f for any
 * other value (including error objects and record types themselves). */
NplVal npl_record_instance_type(NplVal value)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_RECORD)
        return npl_false();
    NplVal type = ((NplVector *)npl_header(value))->data[0];
    return npl_record_type_p_internal(type) ? type : npl_false();
}

/* Slots including the type in slot 0. */
int npl_record_length_status(NplVal value, NplVal *out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_RECORD) {
        *out = npl_make_error_object_internal("error", "record-length",
                                              "expected a record", value);
        return 1;
    }
    *out = npl_fixnum(((NplVector *)npl_header(value))->length);
    return 0;
}

NplVal npl_record_length(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_record_length_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* (record-update type instance (field ...) value ...): a copy of instance
 * with the named fields replaced. */
int npl_record_update_status(int64_t argc, NplVal *argv, NplVal *out)
{
    if (argc < 3) {
        *out = npl_make_error_object_internal("error", "record-update",
                                              "wrong number of arguments",
                                              npl_fixnum(argc));
        return 1;
    }
    NplVal type = argv[0];
    NplVector *record = NULL;
    if (require_record_status(argv[1], type, "record-update", &record, out) != 0)
        return 1;
    if (!npl_record_type_p_internal(type)) {
        *out = npl_make_error_object_internal("error", "record-update",
                                              "expected a record type", type);
        return 1;
    }
    NplVal copy = npl_make_record((int64_t)record->length, record->data);
    NplVector *target = (NplVector *)npl_header(copy);
    NplVal names = argv[2];
    for (int64_t i = 3; i < argc; i++, names = npl_pair_ptr(names)->cdr) {
        if (!npl_is_pair(names)) {
            *out = npl_make_error_object_internal("error", "record-update",
                                                  "expected a field list",
                                                  names);
            return 1;
        }
        NplVal name = npl_pair_ptr(names)->car;
        uint32_t slot = 1;
        NplVal fields = ((NplVector *)npl_header(type))->data[2];
        for (; npl_is_pair(fields);
             slot++, fields = npl_pair_ptr(fields)->cdr)
            if (npl_pair_ptr(fields)->car == name) break;
        if (!npl_is_pair(fields) || slot >= target->length) {
            *out = npl_make_error_object_internal("error", "record-update",
                                                  "unknown field", name);
            return 1;
        }
        target->data[slot] = argv[i];
        npl_gc_write_barrier(target, argv[i]);
    }
    *out = copy;
    return 0;
}

NplVal npl_record_update(int64_t argc, NplVal *argv)
{
    NplVal out = npl_nil();
    if (npl_record_update_status(argc, argv, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_make_vector(int64_t argc, NplVal *argv)
{
    if (argc < 0 || (uint64_t)argc > UINT32_MAX) {
        fprintf(stderr, "vector: unsupported length\n");
        exit(1);
    }
    NplVector *vector = (NplVector *)npl_alloc_object_uninit(
        sizeof(NplVector) + (size_t)argc * sizeof(NplVal));
    vector->header.tag = BOX_VECTOR;
    vector->header.flags = 0;
    vector->length = (uint32_t)argc;
    vector->capacity = (uint32_t)argc;
    for (int64_t i = 0; i < argc; i++) vector->data[i] = argv[i];
    return (NplVal)(uintptr_t)vector | TAG_BOXED;
}

int npl_vector_length_status(NplVal value, NplVal *out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_VECTOR) {
        *out = npl_make_error_object_internal("error", "vector-length",
                                              "expected a vector", value);
        return 1;
    }
    *out = npl_fixnum(((NplVector *)npl_header(value))->length);
    return 0;
}

NplVal npl_vector_length(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_vector_length_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_vector_ref_status(NplVal value, NplVal index, NplVal *out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_VECTOR) {
        *out = npl_make_error_object_internal("error", "vector-ref",
                                              "expected a vector", value);
        return 1;
    }
    NplVector *vector = (NplVector *)npl_header(value);
    if (!npl_is_fixnum(index)) {
        *out = npl_make_error_object_internal("error", "vector-ref",
                                              "expected an exact integer index",
                                              index);
        return 1;
    }
    int64_t i = npl_fixnum_value(index);
    if (i < 0 || (uint64_t)i >= vector->length) {
        *out = npl_make_error_object_internal("error", "vector-ref",
                                              "index out of range", index);
        return 1;
    }
    *out = vector->data[i];
    return 0;
}

NplVal npl_vector_ref(NplVal value, NplVal index)
{
    NplVal out = npl_nil();
    if (npl_vector_ref_status(value, index, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_vector_set_status(NplVal value, NplVal index, NplVal element,
                          NplVal *out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_VECTOR) {
        *out = npl_make_error_object_internal("error", "vector-set!",
                                              "expected a vector", value);
        return 1;
    }
    NplVector *vector = (NplVector *)npl_header(value);
    if (npl_header_is_immutable(&vector->header)) {
        *out = npl_make_error_object_internal("error", "vector-set!",
                                              "cannot mutate a literal", value);
        return 1;
    }
    if (!npl_is_fixnum(index)) {
        *out = npl_make_error_object_internal("error", "vector-set!",
                                              "expected an exact integer index",
                                              index);
        return 1;
    }
    int64_t i = npl_fixnum_value(index);
    if (i < 0 || (uint64_t)i >= vector->length) {
        *out = npl_make_error_object_internal("error", "vector-set!",
                                              "index out of range", index);
        return 1;
    }
    vector->data[i] = element;
    npl_gc_write_barrier(vector, element);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_vector_set(NplVal value, NplVal index, NplVal element)
{
    NplVal out = npl_nil();
    if (npl_vector_set_status(value, index, element, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_vector_p(NplVal value)
{
    return (npl_is_boxed(value) && npl_header(value)->tag == BOX_VECTOR)
        ? npl_true() : npl_false();
}

int npl_list_to_vector_status(NplVal list, NplVal *out)
{
    int64_t length = 0;
    for (NplVal rest = list; !npl_is_nil(rest); rest = npl_pair_ptr(rest)->cdr) {
        if (!npl_is_pair(rest)) {
            *out = npl_make_error_object_internal("error", "list->vector",
                                                  "expected a proper list",
                                                  list);
            return 1;
        }
        if ((uint64_t)length == UINT32_MAX) {
            fprintf(stderr, "list->vector: vector is too long\n");
            exit(1);
        }
        length++;
    }

    npl_gc_root(&list);
    NplVector *vector = (NplVector *)npl_alloc_object(
        sizeof(NplVector) + (size_t)length * sizeof(NplVal));
    vector->header.tag = BOX_VECTOR;
    vector->header.flags = 0;
    vector->length = (uint32_t)length;
    vector->capacity = (uint32_t)length;
    NplVal rest = list;
    for (int64_t i = 0; i < length; i++) {
        vector->data[i] = npl_pair_ptr(rest)->car;
        rest = npl_pair_ptr(rest)->cdr;
    }
    npl_gc_unroot(&list);
    *out = (NplVal)(uintptr_t)vector | TAG_BOXED;
    return 0;
}

NplVal npl_list_to_vector(NplVal list)
{
    NplVal out = npl_nil();
    if (npl_list_to_vector_status(list, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_char_p(NplVal value)
{
    return npl_is_char(value) ? npl_true() : npl_false();
}

int npl_char_to_integer_status(NplVal value, NplVal *out)
{
    if (!npl_is_char(value)) {
        *out = npl_make_error_object_internal("error", "char->integer",
                                              "expected a character", value);
        return 1;
    }
    *out = npl_fixnum(npl_char_value(value));
    return 0;
}

NplVal npl_char_to_integer(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_char_to_integer_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_integer_to_char_status(NplVal value, NplVal *out)
{
    if (!npl_is_fixnum(value)) {
        *out = npl_make_error_object_internal("error", "integer->char",
                                              "expected an exact integer",
                                              value);
        return 1;
    }
    int64_t code = npl_fixnum_value(value);
    if (code < 0 || code > 0x10FFFF ||
        !npl_string_scalar_value_internal((uint32_t)code)) {
        *out = npl_make_error_object_internal(
            "error", "integer->char", "expected a Unicode scalar value", value);
        return 1;
    }
    *out = npl_char((uint32_t)code);
    return 0;
}

NplVal npl_integer_to_char(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_integer_to_char_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_append_status(NplVal left, NplVal right, NplVal *out)
{
    if (npl_is_nil(left)) {
        *out = right;
        return 0;
    }
    if (!npl_is_pair(left)) {
        *out = npl_make_error_object_internal("error", "append",
                                              "expected a list", left);
        return 1;
    }

    NplVal head = npl_nil();
    NplVal tail = npl_nil();
    NplVal rest = left;
    npl_gc_root(&head);
    npl_gc_root(&tail);
    npl_gc_root(&rest);
    npl_gc_root(&right);
    while (!npl_is_nil(rest)) {
        if (!npl_is_pair(rest)) {
            npl_gc_unroot(&right);
            npl_gc_unroot(&rest);
            npl_gc_unroot(&tail);
            npl_gc_unroot(&head);
            *out = npl_make_error_object_internal("error", "append",
                                                  "expected a proper list",
                                                  left);
            return 1;
        }
        NplVal item = npl_cons(npl_pair_ptr(rest)->car, npl_nil());
        if (npl_is_nil(head)) head = item;
        else {
            npl_pair_ptr(tail)->cdr = item;
            npl_gc_pair_write_barrier(npl_pair_ptr(tail), item);
        }
        tail = item;
        rest = npl_pair_ptr(rest)->cdr;
    }
    npl_pair_ptr(tail)->cdr = right;
    npl_gc_pair_write_barrier(npl_pair_ptr(tail), right);
    npl_gc_unroot(&right);
    npl_gc_unroot(&rest);
    npl_gc_unroot(&tail);
    npl_gc_unroot(&head);
    *out = head;
    return 0;
}

NplVal npl_append(NplVal left, NplVal right)
{
    NplVal out = npl_nil();
    if (npl_append_status(left, right, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_rest_arguments_status(int64_t argc, NplVal *argv, int64_t fixed,
                              int64_t trailing, NplVal *out)
{
    if (argc < 0 || fixed < 0 || trailing < 0 || fixed + trailing > argc) {
        char msg[128];
        int64_t got = (argc >= trailing) ? (argc - trailing) : argc;
        snprintf(msg, sizeof(msg),
                 "wrong number of arguments (expected at least %lld, got %lld)",
                 (long long)fixed, (long long)got);
        *out = npl_make_error_object_internal("error", "procedure", msg,
                                              npl_fixnum(argc));
        return 1;
    }
    NplVal rest = npl_nil();
    npl_gc_root(&rest);
    for (int64_t i = argc - trailing; i > fixed; i--)
        rest = npl_cons(argv[i - 1], rest);
    npl_gc_unroot(&rest);
    *out = rest;
    return 0;
}

NplVal npl_rest_arguments(int64_t argc, NplVal *argv, int64_t fixed,
                          int64_t trailing)
{
    NplVal out = npl_nil();
    if (npl_rest_arguments_status(argc, argv, fixed, trailing, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_make_closure(NplGenericFunction function, NplVal environment,
                        int64_t arity)
{
    NplClosure *closure = (NplClosure *)npl_alloc_object_uninit(
        sizeof(NplClosure) + sizeof(NplVal));
    closure->header.tag = BOX_CLOSURE;
    closure->header.flags = 0;
    closure->function = function;
    closure->environment = environment;
    closure->arity = arity;
    closure->capture_count = 0;
    closure->direct = NULL;
    /* One trailing slot holds an optional display name; see
     * npl_closure_set_name. */
    closure->captures[0] = npl_false();
    return (NplVal)(uintptr_t)closure | TAG_BOXED;
}

/* One object for a compiled lambda and the values it captures. The
 * environment is the closure itself, so the trampoline hands compiled code
 * the closure as %npl_env and keeps it rooted while the code runs. */
NplVal npl_make_flat_closure(NplGenericFunction function, int64_t arity,
                             int64_t count, NplVal *captures)
{
    if (count < 0 || (uint64_t)count >= UINT32_MAX) {
        fprintf(stderr, "npl_make_flat_closure: unsupported size %lld\n",
                (long long)count);
        exit(1);
    }
    NplClosure *closure = (NplClosure *)npl_alloc_object_uninit(
        sizeof(NplClosure) + (size_t)(count + 1) * sizeof(NplVal));
    closure->header.tag = BOX_CLOSURE;
    closure->header.flags = 0;
    closure->function = function;
    closure->arity = arity;
    closure->capture_count = count;
    closure->direct = NULL;
    for (int64_t i = 0; i < count; i++) closure->captures[i] = captures[i];
    /* The trailing slot is an optional display name; captures still begin
     * at byte 48, so previously compiled code keeps its capture offsets. */
    closure->captures[count] = npl_false();
    NplVal value = (NplVal)(uintptr_t)closure | TAG_BOXED;
    closure->environment = value;
    return value;
}

NplVal npl_closure_set_name(NplVal value, NplVal name)
{
    /* Parameters and other callable non-closures have no name slot. */
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_CLOSURE)
        return value;
    NplClosure *closure = (NplClosure *)npl_header(value);
    if (npl_header_is_immutable(&closure->header))
        return value;
    closure->captures[closure->capture_count] = name;
    npl_gc_write_barrier(closure, name);
    return value;
}

/* Compiled call sites test this before calling a closure in CPS: a nonzero
 * result is the code pointer to call instead, with the closure as its
 * environment and the arguments without the continuation. Fixed arity
 * only; anything else (another arity, a parameter object, a non-procedure)
 * takes the CPS call, which reports the error. */
NplVal npl_closure_direct(NplVal value, int64_t argc)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_CLOSURE) return 0;
    NplClosure *closure = (NplClosure *)npl_header(value);
    if (!closure->direct || closure->arity != argc) return 0;
    return (NplVal)(uintptr_t)closure->direct;
}

int32_t npl_guard_integer(NplVal value)
{
    if (!npl_is_fixnum(value)) {
        fprintf(stderr, "type guard: expected Integer\n");
        exit(1);
    }
    int64_t integer = npl_fixnum_value(value);
    if (integer < INT32_MIN || integer > INT32_MAX) {
        fprintf(stderr, "type guard: Integer outside unboxed range\n");
        exit(1);
    }
    return (int32_t)integer;
}

int32_t npl_guard_bool(NplVal value)
{
    if (value == npl_true()) return 1;
    if (value == npl_false()) return 0;
    fprintf(stderr, "type guard: expected Bool\n");
    exit(1);
}

double npl_guard_float(NplVal value)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_FLOAT) {
        fprintf(stderr, "type guard: expected Float\n");
        exit(1);
    }
    return ((NplFloat *)npl_header(value))->value;
}

NplVal npl_guard_pair(NplVal value)
{
    if (!npl_is_pair(value)) {
        fprintf(stderr, "type guard: expected Pair\n");
        exit(1);
    }
    return value;
}

NplVal npl_guard_closure(NplVal value)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_CLOSURE) {
        fprintf(stderr, "type guard: expected function\n");
        exit(1);
    }
    return value;
}

NplVal npl_box_integer(int32_t value) { return npl_fixnum(value); }
NplVal npl_box_bool(int32_t value) { return value ? npl_true() : npl_false(); }
NplVal npl_box_float(double value) { return npl_float(value); }
NplVal npl_box_identity(NplVal value) { return value; }

/* ---- Value accessors ---- */

int npl_car_status(NplVal v, NplVal *out)
{
    if (!npl_is_pair(v)) {
        *out = npl_make_error_object_internal("error", "car",
                                              "expected a pair", v);
        return 1;
    }
    *out = npl_pair_ptr(v)->car;
    return 0;
}

NplVal npl_car(NplVal v)
{
    NplVal out = npl_nil();
    if (npl_car_status(v, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_cdr_status(NplVal v, NplVal *out)
{
    if (!npl_is_pair(v)) {
        *out = npl_make_error_object_internal("error", "cdr",
                                              "expected a pair", v);
        return 1;
    }
    *out = npl_pair_ptr(v)->cdr;
    return 0;
}

NplVal npl_cdr(NplVal v)
{
    NplVal out = npl_nil();
    if (npl_cdr_status(v, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* (npl_freeze_literal value): mark a constant the evaluator built from a
 * quoted datum or literal as immutable (NPL_FLAG_IMMUTABLE): its pairs,
 * strings, vectors, and bytevectors, recursively. Unlike NPL_FLAG_LITERAL
 * (reserved for static data-segment objects), NPL_FLAG_IMMUTABLE preserves
 * generational write-barrier tracking for young heap-allocated literals.
 * Symbols and numbers are left alone. Returns value. Cycles (datum labels)
 * stop at an already-marked object. */
NplVal npl_freeze_literal(NplVal value)
{
    NplVal item = value;
    while (npl_is_ptr(item)) {
        if (npl_is_pair(item)) {
            NplPair *p = npl_pair_ptr(item);
            if (npl_bibop_pair_is_literal(p)) break;
            npl_bibop_pair_set_literal(p);
            npl_freeze_literal(p->car);
            item = p->cdr;
            continue;
        }
        NplHeader *header = npl_header(item);
        if (npl_header_is_immutable(header)) break;
        if (header->tag == BOX_STRING || header->tag == BOX_BYTEVECTOR) {
            npl_header_set_flag(header, NPL_FLAG_LITERAL);
            break;
        }
        if (header->tag == BOX_VECTOR) {
            npl_header_set_flag(header, NPL_FLAG_LITERAL);
            NplVector *vector = (NplVector *)header;
            for (uint32_t i = 0; i < vector->length; i++)
                npl_freeze_literal(vector->data[i]);
            break;
        }
        break;
    }
    return value;
}

int npl_set_car_status(NplVal pair, NplVal val, NplVal *out)
{
    if (!npl_is_pair(pair)) {
        *out = npl_make_error_object_internal("error", "set-car!",
                                              "expected a pair", pair);
        return 1;
    }
    NplPair *p = npl_pair_ptr(pair);
    if (npl_bibop_pair_is_literal(p)) {
        *out = npl_make_error_object_internal("error", "set-car!",
                                              "cannot mutate a literal", pair);
        return 1;
    }
    (void)npl_ctx();
    p->car = val;
    npl_gc_pair_write_barrier(p, val);
    *out = npl_unspecified();
    return 0;
}

void npl_set_car(NplVal pair, NplVal val)
{
    NplVal out = npl_nil();
    if (npl_set_car_status(pair, val, &out) != 0)
        npl_raise_record(out);
}

int npl_set_cdr_status(NplVal pair, NplVal val, NplVal *out)
{
    if (!npl_is_pair(pair)) {
        *out = npl_make_error_object_internal("error", "set-cdr!",
                                              "expected a pair", pair);
        return 1;
    }
    NplPair *p = npl_pair_ptr(pair);
    if (npl_bibop_pair_is_literal(p)) {
        *out = npl_make_error_object_internal("error", "set-cdr!",
                                              "cannot mutate a literal", pair);
        return 1;
    }
    (void)npl_ctx();
    p->cdr = val;
    npl_gc_pair_write_barrier(p, val);
    *out = npl_unspecified();
    return 0;
}

void npl_set_cdr(NplVal pair, NplVal val)
{
    NplVal out = npl_nil();
    if (npl_set_cdr_status(pair, val, &out) != 0)
        npl_raise_record(out);
}

/* ---- String & symbol builtins (increment-2) ---- */

/* Characters of a string as a malloc'd array (strings may be narrow or
 * wide; see string.c). */
static uint32_t *string_chars(const NplString *string, uint32_t *count)
{
    uint32_t n = npl_string_char_count_internal(string);
    uint32_t *chars = (uint32_t *)malloc(((size_t)n + 1) * sizeof(uint32_t));
    if (!chars) npl_runtime_oom_internal();
    for (uint32_t i = 0; i < n; i++)
        chars[i] = npl_string_char_at_internal(string, i);
    *count = n;
    return chars;
}

int npl_string_append_n_status(int64_t argc, NplVal *argv, NplVal *out)
{
    size_t total = 0;
    for (int64_t i = 0; i < argc; i++) {
        const NplString *part = NULL;
        if (npl_require_bytes_status_internal(argv[i], "string-append",
                                              &part, out) != 0)
            return 1;
        total += npl_string_char_count_internal(part);
    }
    if (total > UINT32_MAX) npl_runtime_oom_internal();
    uint32_t *chars = (uint32_t *)malloc((total + 1) * sizeof(uint32_t));
    if (!chars) npl_runtime_oom_internal();
    size_t offset = 0;
    for (int64_t i = 0; i < argc; i++) {
        const NplString *part = (const NplString *)npl_header(argv[i]);
        uint32_t n = npl_string_char_count_internal(part);
        for (uint32_t k = 0; k < n; k++)
            chars[offset++] = npl_string_char_at_internal(part, k);
    }
    NplVal result = npl_string_from_chars_internal(chars, (uint32_t)total,
                                                   BOX_STRING);
    free(chars);
    *out = result;
    return 0;
}

int npl_string_append_status(NplVal a, NplVal b, NplVal *out)
{
    NplVal parts[2] = { a, b };
    return npl_string_append_n_status(2, parts, out);
}

NplVal npl_string_append(NplVal a, NplVal b)
{
    NplVal out = npl_nil();
    if (npl_string_append_status(a, b, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* R7RS string-append over any number of strings, including none. */
NplVal npl_string_append_n(int64_t argc, NplVal *argv)
{
    NplVal out = npl_nil();
    if (npl_string_append_n_status(argc, argv, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* Character count; the compiler's string-length (seed byte uses are on
 * ASCII text, where characters and bytes agree). */
int npl_string_length_status(NplVal s, NplVal *out)
{
    const NplString *string = NULL;
    if (npl_require_bytes_status_internal(s, "string-length", &string, out) != 0)
        return 1;
    *out = npl_fixnum((int64_t)npl_string_char_count_internal(string));
    return 0;
}

int64_t npl_string_length(NplVal s)
{
    NplVal out = npl_nil();
    if (npl_string_length_status(s, &out) != 0)
        npl_raise_record(out);
    return npl_fixnum_value(out);
}

/* Compiler-internal string-byte-ref: the character code at index i as a
 * fixnum (the compiler only indexes ASCII source text). */
int npl_string_ref_status(NplVal s, NplVal i, NplVal *out)
{
    const NplString *string = NULL;
    if (npl_require_bytes_status_internal(s, "string-ref", &string, out) != 0)
        return 1;
    if (!npl_is_fixnum(i) || npl_fixnum_value(i) < 0 ||
        npl_fixnum_value(i) >= (int64_t)npl_string_char_count_internal(string)) {
        *out = npl_make_error_object_internal("error", "string-ref",
                                              "index out of range", i);
        return 1;
    }
    *out = npl_fixnum(npl_string_char_at_internal(
        string, (uint32_t)npl_fixnum_value(i)));
    return 0;
}

NplVal npl_string_ref(NplVal s, NplVal i)
{
    NplVal out = npl_nil();
    if (npl_string_ref_status(s, i, &out) != 0)
        npl_raise_record(out);
    return out;
}

static int mutable_string_status(NplVal value, const char *who,
                                 NplString **str_out, NplVal *err_out)
{
    if (!npl_is_boxed(value) || npl_header(value)->tag != BOX_STRING) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "expected a string", value);
        return 1;
    }
    NplString *string = (NplString *)npl_header(value);
    if (npl_header_is_immutable(&string->header)) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "cannot mutate a literal",
                                                  value);
        return 1;
    }
    *str_out = string;
    return 0;
}

static int string_character_status(NplVal character, const char *who,
                                   uint32_t *code_out, NplVal *err_out)
{
    if (!npl_is_char(character)) {
        *err_out = npl_make_error_object_internal("error", who,
                                                  "expected a character",
                                                  character);
        return 1;
    }
    *code_out = npl_char_value(character);
    return 0;
}

/* make-string k [char]: a fresh mutable string; the default fill is a space. */
int npl_make_string_status(NplVal count, NplVal fill, NplVal *out)
{
    if (!npl_is_fixnum(count) || npl_fixnum_value(count) < 0 ||
        npl_fixnum_value(count) > (int64_t)UINT32_MAX) {
        *out = npl_make_error_object_internal("error", "make-string",
                                              "expected a non-negative count",
                                              count);
        return 1;
    }
    uint32_t code = 0;
    if (string_character_status(fill, "make-string", &code, out) != 0)
        return 1;
    uint32_t length = (uint32_t)npl_fixnum_value(count);
    if (code <= 0xFF) {
        NplVal result = npl_box_bytes_internal(NULL, length, BOX_STRING);
        memset(((NplString *)npl_header(result))->data, (int)code, length);
        *out = result;
        return 0;
    }
    uint32_t *chars = (uint32_t *)malloc(((size_t)length + 1) *
                                         sizeof(uint32_t));
    if (!chars) npl_runtime_oom_internal();
    for (uint32_t i = 0; i < length; i++) chars[i] = code;
    NplVal result = npl_string_from_chars_internal(chars, length, BOX_STRING);
    free(chars);
    *out = result;
    return 0;
}

NplVal npl_make_string(NplVal count, NplVal fill)
{
    NplVal out = npl_nil();
    if (npl_make_string_status(count, fill, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* Fill [start, end) of a mutable string; string-set! is the one-index case. */
int npl_string_fill_range_status(NplVal value, NplVal character, NplVal start,
                                 NplVal end, NplVal *out)
{
    NplString *string = NULL;
    uint32_t code = 0;
    if (mutable_string_status(value, "string-fill!", &string, out) != 0)
        return 1;
    if (string_character_status(character, "string-fill!", &code, out) != 0)
        return 1;
    uint32_t length = npl_string_char_count_internal(string);
    if (!npl_is_fixnum(start) || !npl_is_fixnum(end) ||
        npl_fixnum_value(start) < 0 ||
        npl_fixnum_value(start) > npl_fixnum_value(end) ||
        npl_fixnum_value(end) > (int64_t)length) {
        *out = npl_make_error_object_internal(
            "error", "string-fill!", "index out of range",
            npl_cons(start, npl_cons(end, npl_nil())));
        return 1;
    }
    for (int64_t i = npl_fixnum_value(start); i < npl_fixnum_value(end); i++)
        npl_string_store_internal(string, (uint32_t)i, code);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_string_fill_range(NplVal value, NplVal character, NplVal start,
                             NplVal end)
{
    NplVal out = npl_nil();
    if (npl_string_fill_range_status(value, character, start, end, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_string_set_status(NplVal value, NplVal index, NplVal character,
                          NplVal *out)
{
    NplString *string = NULL;
    uint32_t code = 0;
    if (mutable_string_status(value, "string-set!", &string, out) != 0)
        return 1;
    if (string_character_status(character, "string-set!", &code, out) != 0)
        return 1;
    if (!npl_is_fixnum(index) || npl_fixnum_value(index) < 0 ||
        npl_fixnum_value(index) >=
            (int64_t)npl_string_char_count_internal(string)) {
        *out = npl_make_error_object_internal("error", "string-set!",
                                              "index out of range", index);
        return 1;
    }
    npl_string_store_internal(string, (uint32_t)npl_fixnum_value(index), code);
    *out = npl_unspecified();
    return 0;
}

NplVal npl_string_set(NplVal value, NplVal index, NplVal character)
{
    NplVal out = npl_nil();
    if (npl_string_set_status(value, index, character, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* R7RS string-ref: the character at index k. */
int npl_string_char_ref_status(NplVal s, NplVal i, NplVal *out)
{
    const NplString *string = NULL;
    if (npl_require_bytes_status_internal(s, "string-ref", &string, out) != 0)
        return 1;
    if (!npl_is_fixnum(i) || npl_fixnum_value(i) < 0 ||
        npl_fixnum_value(i) >= (int64_t)npl_string_char_count_internal(string)) {
        *out = npl_make_error_object_internal("error", "string-ref",
                                              "index out of range", i);
        return 1;
    }
    *out = npl_char(npl_string_char_at_internal(
        string, (uint32_t)npl_fixnum_value(i)));
    return 0;
}

NplVal npl_string_char_ref(NplVal s, NplVal i)
{
    NplVal out = npl_nil();
    if (npl_string_char_ref_status(s, i, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_string_equal_status(NplVal a, NplVal b, NplVal *out)
{
    const NplString *sa = NULL, *sb = NULL;
    if (npl_require_bytes_status_internal(a, "string=?", &sa, out) != 0)
        return 1;
    if (npl_require_bytes_status_internal(b, "string=?", &sb, out) != 0)
        return 1;
    *out = npl_string_same_chars_internal(sa, sb) ? npl_true() : npl_false();
    return 0;
}

int npl_string_equal(NplVal a, NplVal b)
{
    NplVal out = npl_nil();
    if (npl_string_equal_status(a, b, &out) != 0)
        npl_raise_record(out);
    return out == npl_true();
}

/* Copy characters into a box with a different header tag (symbol<->string). */
static NplVal retag_box(NplVal v, uint32_t new_tag)
{
    uint32_t count;
    uint32_t *chars = string_chars((const NplString *)npl_header(v), &count);
    NplVal out = npl_string_from_chars_internal(chars, count, new_tag);
    free(chars);
    return out;
}

int npl_symbol_to_string_status(NplVal s, NplVal *out)
{
    const NplString *str = NULL;
    if (npl_require_bytes_status_internal(s, "symbol->string", &str, out) != 0)
        return 1;
    *out = retag_box(s, BOX_STRING);
    return 0;
}

NplVal npl_symbol_to_string(NplVal s)
{
    NplVal out = npl_nil();
    if (npl_symbol_to_string_status(s, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* Closures (including continuations) and parameter objects are procedures;
 * promises are callable internally by force but are not procedures. */
NplVal npl_procedure_p(NplVal value)
{
    if (!npl_is_boxed(value)) return npl_false();
    uint32_t tag = npl_header(value)->tag;
    return tag == BOX_CLOSURE || tag == BOX_PARAMETER ||
                   tag == BOX_CONTINUATION
               ? npl_true() : npl_false();
}

NplVal npl_symbol_predicate(NplVal value)
{
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_SYMBOL
        ? npl_true() : npl_false();
}

NplVal npl_keyword_predicate(NplVal value)
{
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_KEYWORD
        ? npl_true() : npl_false();
}

int npl_keyword_to_string_status(NplVal keyword, NplVal *out)
{
    if (!npl_is_boxed(keyword) || npl_header(keyword)->tag != BOX_KEYWORD) {
        *out = npl_make_error_object_internal("error", "keyword->string",
                                              "expected a keyword", keyword);
        return 1;
    }
    *out = retag_box(keyword, BOX_STRING);
    return 0;
}

NplVal npl_keyword_to_string(NplVal keyword)
{
    NplVal out = npl_nil();
    if (npl_keyword_to_string_status(keyword, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_substring_status(NplVal s, NplVal i, NplVal j, NplVal *out)
{
    const NplString *string = NULL;
    if (npl_require_bytes_status_internal(s, "substring", &string, out) != 0)
        return 1;
    int64_t a = npl_fixnum_value(i);
    int64_t b = npl_fixnum_value(j);
    if (!npl_is_fixnum(i) || !npl_is_fixnum(j) || a < 0 || b < a ||
        b > (int64_t)npl_string_char_count_internal(string)) {
        *out = npl_make_error_object_internal(
            "error", "substring", "index out of range",
            npl_cons(i, npl_cons(j, npl_nil())));
        return 1;
    }
    uint32_t length = (uint32_t)(b - a);
    uint32_t *chars = (uint32_t *)malloc(((size_t)length + 1) *
                                         sizeof(uint32_t));
    if (!chars) npl_runtime_oom_internal();
    for (uint32_t k = 0; k < length; k++)
        chars[k] = npl_string_char_at_internal(string, (uint32_t)a + k);
    NplVal result = npl_string_from_chars_internal(chars, length,
                                                   string->header.tag);
    free(chars);
    *out = result;
    return 0;
}

NplVal npl_substring(NplVal s, NplVal i, NplVal j)
{
    NplVal out = npl_nil();
    if (npl_substring_status(s, i, j, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* Compiler-internal int->string: a one-character string of code point v. */
int npl_int_to_string_char_status(NplVal code, NplVal *out)
{
    int64_t v = npl_fixnum_value(code);
    if (!npl_is_fixnum(code) || v < 0 || v > 0x10FFFF ||
        (v >= 0xD800 && v <= 0xDFFF)) {
        *out = npl_make_error_object_internal("error", "int->string",
                                              "expected a scalar value", code);
        return 1;
    }
    uint32_t one = (uint32_t)v;
    *out = npl_string_from_chars_internal(&one, 1, BOX_STRING);
    return 0;
}

NplVal npl_int_to_string_char(NplVal code)
{
    NplVal out = npl_nil();
    if (npl_int_to_string_char_status(code, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* ---- Helper: fixnum to string ---- */

char *npl_fixnum_to_string(int64_t v) {
    char buf[32];
    snprintf(buf, sizeof(buf), "%lld", (long long)v);
    return strdup(buf);
}
