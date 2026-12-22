/* Explicit C memory for (npl ffi) (plan: F1, C memory core).
 *
 * A pointer box normally names an address owned by a C library.  This file
 * adds boxes that own a malloc'd block and views created by pointer+offset.
 * Foreign memory holds only C scalars and addresses; the collector never
 * scans it.  Loads and stores go through memcpy after an alignment and
 * (when the view has a known length) bounds check.
 *
 * Type codes are shared with lib/npl/ffi.sld:
 *   0 u8  1 u16  2 u32  3 u64  4 i8  5 i16  6 i32  7 i64
 *   8 float  9 double  10 pointer
 */

#define _DARWIN_C_SOURCE
#define _GNU_SOURCE

#include "port.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define FFI_TYPE_COUNT 12
#define FFI_U8 0
#define FFI_U16 1
#define FFI_U32 2
#define FFI_U64 3
#define FFI_I8 4
#define FFI_I16 5
#define FFI_I32 6
#define FFI_I64 7
#define FFI_FLOAT 8
#define FFI_DOUBLE 9
#define FFI_POINTER 10
#define FFI_BOOL 11

static int ffi_mem_error(const char *who, const char *message,
                         NplVal irritant, NplVal *out)
{
    *out = npl_make_error_object_internal("error", who, message, irritant);
    return 1;
}

static size_t ffi_type_width(int code)
{
    switch (code) {
    case FFI_U8: case FFI_I8: case FFI_BOOL: return 1;
    case FFI_U16: case FFI_I16: return 2;
    case FFI_U32: case FFI_I32: case FFI_FLOAT: return 4;
    case FFI_U64: case FFI_I64: case FFI_DOUBLE: return 8;
    case FFI_POINTER: return sizeof(void *);
    default: return 0;
    }
}

static NplFfiBlock *ffi_block(NplPointer *pointer)
{
    if (npl_is_boxed(pointer->block) &&
        npl_header(pointer->block)->tag == BOX_FFI_BLOCK)
        return (NplFfiBlock *)npl_header(pointer->block);
    return NULL;
}

static int ffi_block_live(NplPointer *pointer)
{
    NplFfiBlock *block = ffi_block(pointer);
    return block && block->live;
}

static NplFfiBlock *ffi_new_block(void *base, size_t size)
{
    NplFfiBlock *block =
        (NplFfiBlock *)npl_alloc_object(sizeof(NplFfiBlock));
    block->header.tag = BOX_FFI_BLOCK;
    block->header.flags = 0;
    block->base = base;
    block->size = size;
    block->live = 1;
    return block;
}

static int ffi_pointer_object_status(NplVal value, const char *who,
                                     NplPointer **ptr_out, NplVal *err_out)
{
    if (!npl_is_pointer(value))
        return ffi_mem_error(who, "expected a pointer", value, err_out);
    *ptr_out = (NplPointer *)npl_header(value);
    return 0;
}

static int ffi_size_value_status(NplVal value, const char *who,
                                 size_t *size_out, NplVal *err_out)
{
    uint64_t size = 0;
    if (npl_ffi_to_uint64_status(value, (uint64_t)SIZE_MAX, "size_t", who,
                                 &size, err_out) != 0)
        return 1;
    *size_out = (size_t)size;
    return 0;
}

static int ffi_alignment_value_status(NplVal value, const char *who,
                                      size_t *align_out, NplVal *err_out)
{
    uint64_t alignment = 0;
    if (npl_ffi_to_uint64_status(value, UINT64_C(1) << 20, "alignment", who,
                                 &alignment, err_out) != 0)
        return 1;
    if (alignment == 0 || (alignment & (alignment - 1)) != 0)
        return ffi_mem_error(who, "alignment must be a power of two",
                             value, err_out);
    if (alignment < sizeof(void *)) alignment = sizeof(void *);
    *align_out = (size_t)alignment;
    return 0;
}

static int ffi_type_code_status(NplVal value, const char *who,
                                int *code_out, NplVal *err_out)
{
    uint64_t code = 0;
    if (npl_ffi_to_uint64_status(value, FFI_TYPE_COUNT - 1, "type code", who,
                                 &code, err_out) != 0)
        return 1;
    *code_out = (int)code;
    return 0;
}

static NplVal ffi_alloc_block(size_t size, size_t alignment)
{
    void *memory = NULL;
    size_t actual = size == 0 ? 1 : size;
#ifdef _WIN32
    memory = _aligned_malloc(actual, alignment);
    if (!memory)
        npl_runtime_oom_internal();
#else
    if (posix_memalign(&memory, alignment, actual) != 0)
        npl_runtime_oom_internal();
#endif
    memset(memory, 0, actual);
    {
        NplVal value = npl_pointer(memory);
        npl_gc_root(&value);
        NplFfiBlock *block = ffi_new_block(memory, size);
        NplPointer *pointer = (NplPointer *)npl_header(value);
        pointer->base = memory;
        pointer->size = size;
        pointer->offset = 0;
        pointer->sized = 1;
        pointer->owned = 1;
        pointer->block = (NplVal)(uintptr_t)block | TAG_BOXED;
        /* ffi_new_block allocated after the pointer box, so a minor
         * collection may have promoted the box.  Record the old-to-young
         * edge before the box can outlive the block. */
        npl_gc_write_barrier(pointer, pointer->block);
        npl_gc_unroot(&value);
        return value;
    }
}

int npl_ffi_alloc_status(NplVal size_value, NplVal alignment_value, NplVal *out)
{
    size_t size = 0;
    size_t alignment = 0;
    if (ffi_size_value_status(size_value, "foreign-alloc", &size, out) != 0)
        return 1;
    if (ffi_alignment_value_status(alignment_value, "foreign-alloc",
                                   &alignment, out) != 0)
        return 1;
    *out = ffi_alloc_block(size, alignment);
    return 0;
}

NplVal npl_ffi_alloc(NplVal size_value, NplVal alignment_value)
{
    NplVal out = npl_nil();
    if (npl_ffi_alloc_status(size_value, alignment_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_ffi_foreign_free_status(NplVal value, NplVal *out)
{
    NPL_FFI_GUARD();
    NplPointer *pointer = NULL;
    if (ffi_pointer_object_status(value, "foreign-free", &pointer, out) != 0)
        return 1;
    if (pointer->address == NULL && !pointer->owned) {
        *out = npl_unspecified();
        return 0;
    }
    if (!pointer->owned)
        return ffi_mem_error("foreign-free",
                             "pointer was not allocated by foreign-alloc",
                             value, out);
    {
        NplFfiBlock *block = ffi_block(pointer);
        if (block) block->live = 0;
    }
#ifdef _WIN32
    _aligned_free(pointer->base);
#else
    free(pointer->base);
#endif
    pointer->address = NULL;
    pointer->base = NULL;
    pointer->size = 0;
    pointer->offset = 0;
    pointer->sized = 0;
    pointer->owned = 0;
    *out = npl_unspecified();
    return 0;
}

NplVal npl_ffi_foreign_free(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_ffi_foreign_free_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_ffi_foreign_size_status(NplVal value, NplVal *out)
{
    NPL_FFI_GUARD();
    NplPointer *pointer = NULL;
    if (ffi_pointer_object_status(value, "foreign-size", &pointer, out) != 0)
        return 1;
    if (pointer->sized && !ffi_block_live(pointer)) {
        *out = npl_fixnum(0);
        return 0;
    }
    *out = npl_ffi_from_uint64((uint64_t)pointer->size);
    return 0;
}

NplVal npl_ffi_foreign_size(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_ffi_foreign_size_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_ffi_foreign_copy_status(NplVal value, NplVal size_value,
                                NplVal alignment_value, NplVal *out)
{
    NPL_FFI_GUARD();
    NplPointer *source = NULL;
    size_t size = 0;
    size_t alignment = 0;
    if (ffi_pointer_object_status(value, "foreign-copy", &source, out) != 0)
        return 1;
    if (ffi_size_value_status(size_value, "foreign-copy", &size, out) != 0)
        return 1;
    if (ffi_alignment_value_status(alignment_value, "foreign-copy",
                                   &alignment, out) != 0)
        return 1;
    if (source->sized && !ffi_block_live(source))
        return ffi_mem_error("foreign-copy", "allocation was freed",
                             value, out);
    if (source->sized && size > source->size)
        return ffi_mem_error("foreign-copy",
                             "copy size exceeds the source allocation",
                             size_value, out);
    if (size != 0 && source->address == NULL)
        return ffi_mem_error("foreign-copy",
                             "cannot copy from a null pointer", value, out);
    {
        NplVal result = ffi_alloc_block(size, alignment);
        if (size != 0)
            memcpy(((NplPointer *)npl_header(result))->address,
                   source->address, size);
        *out = result;
        return 0;
    }
}

NplVal npl_ffi_foreign_copy(NplVal value, NplVal size_value,
                            NplVal alignment_value)
{
    NplVal out = npl_nil();
    if (npl_ffi_foreign_copy_status(value, size_value, alignment_value,
                                    &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_ffi_pointer_add_status(NplVal value, NplVal offset_value, NplVal *out)
{
    NPL_FFI_GUARD();
    NplPointer *pointer = NULL;
    size_t offset = 0;
    if (ffi_pointer_object_status(value, "pointer+offset", &pointer, out) != 0)
        return 1;
    if (ffi_size_value_status(offset_value, "pointer+offset",
                              &offset, out) != 0)
        return 1;
    if (pointer->sized && !ffi_block_live(pointer))
        return ffi_mem_error("pointer+offset", "allocation was freed",
                             value, out);
    if (pointer->address == NULL && offset != 0)
        return ffi_mem_error("pointer+offset",
                             "cannot offset a null pointer", value, out);
    if (pointer->sized && offset > pointer->size)
        return ffi_mem_error("pointer+offset",
                             "offset is beyond the allocation",
                             offset_value, out);
    if (offset > (size_t)-1 - pointer->offset)
        return ffi_mem_error("pointer+offset", "offset overflow",
                             offset_value, out);
    {
        NplVal result = npl_pointer((char *)pointer->address + offset);
        NplPointer *view = (NplPointer *)npl_header(result);
        view->base = pointer->base;
        view->offset = pointer->offset + offset;
        view->sized = pointer->sized;
        view->size = pointer->sized ? pointer->size - offset : 0;
        view->owned = 0;
        view->block = pointer->block;
        *out = result;
        return 0;
    }
}

NplVal npl_ffi_pointer_add(NplVal value, NplVal offset_value)
{
    NplVal out = npl_nil();
    if (npl_ffi_pointer_add_status(value, offset_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_ffi_pointer_offset_status(NplVal value, NplVal *out)
{
    NplPointer *pointer = NULL;
    if (ffi_pointer_object_status(value, "pointer-offset", &pointer, out) != 0)
        return 1;
    *out = npl_ffi_from_uint64((uint64_t)pointer->offset);
    return 0;
}

NplVal npl_ffi_pointer_offset(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_ffi_pointer_offset_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_ffi_type_size_status(NplVal code_value, NplVal *out)
{
    int code = 0;
    if (ffi_type_code_status(code_value, "c-type-size", &code, out) != 0)
        return 1;
    *out = npl_ffi_from_uint64((uint64_t)ffi_type_width(code));
    return 0;
}

NplVal npl_ffi_type_size(NplVal code_value)
{
    NplVal out = npl_nil();
    if (npl_ffi_type_size_status(code_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

static int ffi_access_address_status(NplVal value, int code, size_t offset,
                                     const char *who,
                                     unsigned char **addr_out,
                                     NplVal *err_out)
{
    NplPointer *pointer = NULL;
    if (ffi_pointer_object_status(value, who, &pointer, err_out) != 0)
        return 1;
    size_t width = ffi_type_width(code);
    if (pointer->address == NULL)
        return ffi_mem_error(who, "null pointer access", value, err_out);
    if (pointer->sized && !ffi_block_live(pointer))
        return ffi_mem_error(who, "allocation was freed", value, err_out);
    if (pointer->sized &&
        (offset > pointer->size || width > pointer->size - offset))
        return ffi_mem_error(who, "offset is beyond the allocation",
                             npl_ffi_from_uint64((uint64_t)offset), err_out);
    if (((uintptr_t)pointer->address + offset) % (uintptr_t)width != 0)
        return ffi_mem_error(who, "misaligned access",
                             npl_ffi_from_uint64((uint64_t)offset), err_out);
    *addr_out = (unsigned char *)pointer->address + offset;
    return 0;
}

int npl_ffi_pointer_ref_status(NplVal value, NplVal code_value,
                               NplVal offset_value, NplVal *out)
{
    NPL_FFI_GUARD();
    int code = 0;
    size_t offset = 0;
    unsigned char *address = NULL;
    if (ffi_type_code_status(code_value, "pointer-ref", &code, out) != 0)
        return 1;
    if (ffi_size_value_status(offset_value, "pointer-ref", &offset, out) != 0)
        return 1;
    if (ffi_access_address_status(value, code, offset, "pointer-ref",
                                  &address, out) != 0)
        return 1;
    switch (code) {
    case FFI_U8: {
        uint8_t item;
        memcpy(&item, address, sizeof item);
        *out = npl_ffi_from_uint64(item);
        return 0;
    }
    case FFI_U16: {
        uint16_t item;
        memcpy(&item, address, sizeof item);
        *out = npl_ffi_from_uint64(item);
        return 0;
    }
    case FFI_U32: {
        uint32_t item;
        memcpy(&item, address, sizeof item);
        *out = npl_ffi_from_uint64(item);
        return 0;
    }
    case FFI_U64: {
        uint64_t item;
        memcpy(&item, address, sizeof item);
        *out = npl_ffi_from_uint64(item);
        return 0;
    }
    case FFI_I8: {
        int8_t item;
        memcpy(&item, address, sizeof item);
        *out = npl_ffi_from_int64(item);
        return 0;
    }
    case FFI_I16: {
        int16_t item;
        memcpy(&item, address, sizeof item);
        *out = npl_ffi_from_int64(item);
        return 0;
    }
    case FFI_I32: {
        int32_t item;
        memcpy(&item, address, sizeof item);
        *out = npl_ffi_from_int64(item);
        return 0;
    }
    case FFI_I64: {
        int64_t item;
        memcpy(&item, address, sizeof item);
        *out = npl_ffi_from_int64(item);
        return 0;
    }
    case FFI_FLOAT: {
        float item;
        memcpy(&item, address, sizeof item);
        *out = npl_ffi_from_double((double)item);
        return 0;
    }
    case FFI_DOUBLE: {
        double item;
        memcpy(&item, address, sizeof item);
        *out = npl_ffi_from_double(item);
        return 0;
    }
    case FFI_POINTER: {
        void *item;
        memcpy(&item, address, sizeof item);
        *out = npl_pointer(item);
        return 0;
    }
    case FFI_BOOL: {
        uint8_t item;
        memcpy(&item, address, sizeof item);
        *out = npl_ffi_from_bool(item != 0);
        return 0;
    }
    default:
        return ffi_mem_error("pointer-ref", "unknown C type", code_value, out);
    }
}

NplVal npl_ffi_pointer_ref(NplVal value, NplVal code_value,
                           NplVal offset_value)
{
    NplVal out = npl_nil();
    if (npl_ffi_pointer_ref_status(value, code_value, offset_value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_ffi_pointer_set_status(NplVal value, NplVal code_value,
                               NplVal offset_value, NplVal item, NplVal *out)
{
    NPL_FFI_GUARD();
    int code = 0;
    size_t offset = 0;
    unsigned char *address = NULL;
    if (ffi_type_code_status(code_value, "pointer-set!", &code, out) != 0)
        return 1;
    if (ffi_size_value_status(offset_value, "pointer-set!", &offset, out) != 0)
        return 1;
    if (ffi_access_address_status(value, code, offset, "pointer-set!",
                                  &address, out) != 0)
        return 1;
    switch (code) {
    case FFI_U8: {
        uint64_t raw = 0;
        if (npl_ffi_to_uint64_status(item, UINT8_MAX, "uint8_t",
                                     "pointer-set!", &raw, out) != 0)
            return 1;
        uint8_t narrowed = (uint8_t)raw;
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    case FFI_U16: {
        uint64_t raw = 0;
        if (npl_ffi_to_uint64_status(item, UINT16_MAX, "uint16_t",
                                     "pointer-set!", &raw, out) != 0)
            return 1;
        uint16_t narrowed = (uint16_t)raw;
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    case FFI_U32: {
        uint64_t raw = 0;
        if (npl_ffi_to_uint64_status(item, UINT32_MAX, "uint32_t",
                                     "pointer-set!", &raw, out) != 0)
            return 1;
        uint32_t narrowed = (uint32_t)raw;
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    case FFI_U64: {
        uint64_t narrowed = 0;
        if (npl_ffi_to_uint64_status(item, UINT64_MAX, "uint64_t",
                                     "pointer-set!", &narrowed, out) != 0)
            return 1;
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    case FFI_I8: {
        int64_t raw = 0;
        if (npl_ffi_to_int64_status(item, INT8_MIN, INT8_MAX, "int8_t",
                                    "pointer-set!", &raw, out) != 0)
            return 1;
        int8_t narrowed = (int8_t)raw;
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    case FFI_I16: {
        int64_t raw = 0;
        if (npl_ffi_to_int64_status(item, INT16_MIN, INT16_MAX, "int16_t",
                                    "pointer-set!", &raw, out) != 0)
            return 1;
        int16_t narrowed = (int16_t)raw;
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    case FFI_I32: {
        int64_t raw = 0;
        if (npl_ffi_to_int64_status(item, INT32_MIN, INT32_MAX, "int32_t",
                                    "pointer-set!", &raw, out) != 0)
            return 1;
        int32_t narrowed = (int32_t)raw;
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    case FFI_I64: {
        int64_t narrowed = 0;
        if (npl_ffi_to_int64_status(item, INT64_MIN, INT64_MAX, "int64_t",
                                    "pointer-set!", &narrowed, out) != 0)
            return 1;
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    case FFI_FLOAT: {
        double raw = 0.0;
        if (npl_ffi_to_double_status(item, "pointer-set!", &raw, out) != 0)
            return 1;
        float narrowed = (float)raw;
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    case FFI_DOUBLE: {
        double narrowed = 0.0;
        if (npl_ffi_to_double_status(item, "pointer-set!", &narrowed, out) != 0)
            return 1;
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    case FFI_POINTER: {
        void *narrowed = NULL;
        if (npl_pointer_address_status(item, "pointer-set!", &narrowed, out) != 0)
            return 1;
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    case FFI_BOOL: {
        uint8_t narrowed;
        if (npl_is_true(item)) narrowed = 1;
        else if (npl_is_false(item)) narrowed = 0;
        else
            return ffi_mem_error("pointer-set!", "expected a boolean",
                                 item, out);
        memcpy(address, &narrowed, sizeof narrowed);
        break;
    }
    default:
        return ffi_mem_error("pointer-set!", "unknown C type", code_value, out);
    }
    *out = npl_unspecified();
    return 0;
}

NplVal npl_ffi_pointer_set(NplVal value, NplVal code_value,
                           NplVal offset_value, NplVal item)
{
    NplVal out = npl_nil();
    if (npl_ffi_pointer_set_status(value, code_value, offset_value,
                                   item, &out) != 0)
        npl_raise_record(out);
    return out;
}
