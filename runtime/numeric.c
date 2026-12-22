/* numeric.c — exact integer/rational representation and numeric dispatch. */

#include "npl.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NPL_BIG_BASE UINT32_C(1000000000)
#define NPL_FIXNUM_MAGNITUDE (UINT64_C(1) << 61)

typedef struct {
    int32_t sign;
    uint32_t count;
    const uint32_t *limbs;
    uint32_t small[3];
} NplIntegerView;

/* Argument errors build catchable error objects without longjmping. */

/* Trimmed limbs whose magnitude fits a fixnum: store it in *value. */
static int small_integer(int32_t sign, const uint32_t *limbs, uint32_t count,
                         NplVal *value)
{
    if (count == 0) {
        *value = npl_fixnum(0);
        return 1;
    }
    if (count > 3 || (count == 3 && limbs[2] > 2)) return 0;
    uint64_t magnitude = 0;
    for (uint32_t i = count; i != 0; i--)
        magnitude = magnitude * NPL_BIG_BASE + limbs[i - 1];
    if ((sign > 0 && magnitude < NPL_FIXNUM_MAGNITUDE) ||
        (sign < 0 && magnitude <= NPL_FIXNUM_MAGNITUDE)) {
        int64_t integer = (int64_t)magnitude;
        *value = npl_fixnum(sign < 0 ? -integer : integer);
        return 1;
    }
    return 0;
}

/* A bignum of up to count limbs that arithmetic writes in place, then
 * finish_integer trims. The allocation may collect, and a view's limbs
 * point inside the operand's bignum, which the conservative stack scan
 * does not count as a reference: callers keep the operand values in a
 * volatile local until the result is finished. */
static NplBigint *alloc_integer(uint64_t count)
{
    if (count > UINT32_MAX ||
        count > (SIZE_MAX - sizeof(NplBigint)) / sizeof(uint32_t))
        npl_runtime_oom_internal();
    NplBigint *number = (NplBigint *)npl_alloc_object(
        sizeof(NplBigint) + (size_t)count * sizeof(uint32_t));
    number->header.tag = BOX_BIGNUM;
    number->header.flags = 0;
    number->capacity = (uint32_t)count;
    return number;
}

static NplVal finish_integer(NplBigint *number, int32_t sign, uint32_t count)
{
    while (count != 0 && number->limbs[count - 1] == 0) count--;
    number->sign = sign < 0 ? -1 : 1;
    number->count = count;
    NplVal small;
    if (small_integer(sign, number->limbs, count, &small)) return small;
    return (NplVal)(uintptr_t)number | TAG_BOXED;
}

NplVal npl_box_integer_limbs_internal(int32_t sign, const uint32_t *limbs,
                                     uint32_t count)
{
    while (count != 0 && limbs[count - 1] == 0) count--;
    NplVal small;
    if (small_integer(sign, limbs, count, &small)) return small;
    NplBigint *number = alloc_integer(count);
    memcpy(number->limbs, limbs, (size_t)count * sizeof(uint32_t));
    return finish_integer(number, sign, count);
}

static int integer_view_status(NplIntegerView *view, NplVal value,
                               const char *who, NplVal *err_out)
{
    memset(view, 0, sizeof(*view));
    if (npl_is_fixnum(value)) {
        int64_t integer = npl_fixnum_value(value);
        uint64_t magnitude = integer < 0
            ? (uint64_t)(-(integer + 1)) + 1 : (uint64_t)integer;
        if (magnitude == 0) return 0;
        view->sign = integer < 0 ? -1 : 1;
        view->small[0] = (uint32_t)(magnitude % NPL_BIG_BASE);
        magnitude /= NPL_BIG_BASE;
        view->count = 1;
        if (magnitude != 0) {
            view->small[1] = (uint32_t)(magnitude % NPL_BIG_BASE);
            magnitude /= NPL_BIG_BASE;
            view->count++;
        }
        if (magnitude != 0) {
            view->small[2] = (uint32_t)magnitude;
            view->count++;
        }
        view->limbs = view->small;
        return 0;
    }
    if (npl_is_boxed(value) && npl_header(value)->tag == BOX_BIGNUM) {
        NplBigint *number = (NplBigint *)npl_header(value);
        view->sign = number->sign;
        view->count = number->count;
        view->limbs = number->limbs;
        return 0;
    }
    *err_out = npl_make_error_object_internal("error", who,
                                              "expected an exact integer",
                                              value);
    return 1;
}

static int integer_magnitude_compare(const NplIntegerView *left,
                                     const NplIntegerView *right)
{
    if (left->count != right->count)
        return left->count < right->count ? -1 : 1;
    for (uint32_t index = left->count; index != 0; index--) {
        if (left->limbs[index - 1] != right->limbs[index - 1])
            return left->limbs[index - 1] < right->limbs[index - 1]
                ? -1 : 1;
    }
    return 0;
}

/* When subtracting, the caller guarantees left magnitude >= right magnitude. */
static NplVal integer_add_magnitudes(int32_t sign,
                                     const NplIntegerView *left,
                                     const NplIntegerView *right,
                                     int subtract)
{
    /* Locals: the result may alias the views as far as the C compiler
     * knows, which would reload them on every store. */
    const uint32_t *left_limbs = left->limbs;
    const uint32_t *right_limbs = right->limbs;
    uint32_t left_count = left->count;
    uint32_t right_count = right->count;
    /* A subtraction's left magnitude is the larger; an addition puts the
     * longer operand on the left. */
    if (!subtract && left_count < right_count) {
        const uint32_t *limbs = left_limbs;
        left_limbs = right_limbs;
        right_limbs = limbs;
        left_count = right->count;
        right_count = left->count;
    }
    NplBigint *number = alloc_integer((uint64_t)left_count + 1);
    uint32_t *limbs = number->limbs;
    uint32_t index = 0;
    int64_t carry = 0;
    for (; index < right_count; index++) {
        int64_t result = subtract
            ? (int64_t)left_limbs[index] - right_limbs[index] - carry
            : (int64_t)left_limbs[index] + right_limbs[index] + carry;
        if (subtract) {
            carry = result < 0;
            if (carry) result += NPL_BIG_BASE;
        } else {
            carry = result >= NPL_BIG_BASE;
            if (carry) result -= NPL_BIG_BASE;
        }
        limbs[index] = (uint32_t)result;
    }
    /* The longer operand's remaining limbs: propagate the carry, then copy
     * (adding a small number to a large one is mostly the copy). */
    for (; index < left_count && carry != 0; index++) {
        int64_t result = subtract ? (int64_t)left_limbs[index] - 1
                                  : (int64_t)left_limbs[index] + 1;
        carry = subtract ? result < 0 : result >= NPL_BIG_BASE;
        if (carry) result += subtract ? NPL_BIG_BASE : -(int64_t)NPL_BIG_BASE;
        limbs[index] = (uint32_t)result;
    }
    if (index < left_count)
        memcpy(limbs + index, left_limbs + index,
               (size_t)(left_count - index) * sizeof(uint32_t));
    uint32_t count = left_count;
    if (!subtract && carry) limbs[count++] = (uint32_t)carry;
    return finish_integer(number, sign, count);
}

static int is_rational_box(NplVal value)
{
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_RATIONAL;
}

int npl_rational_numerator_status(NplVal value, NplVal *out)
{
    if (is_rational_box(value)) {
        *out = ((NplRational *)npl_header(value))->numerator;
        return 0;
    }
    NplIntegerView view;
    if (integer_view_status(&view, value, "numerator", out) != 0)
        return 1;
    *out = value;
    return 0;
}

NplVal npl_rational_numerator(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_rational_numerator_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_rational_denominator_status(NplVal value, NplVal *out)
{
    if (is_rational_box(value)) {
        *out = ((NplRational *)npl_header(value))->denominator;
        return 0;
    }
    NplIntegerView view;
    if (integer_view_status(&view, value, "denominator", out) != 0)
        return 1;
    *out = npl_fixnum(1);
    return 0;
}

NplVal npl_rational_denominator(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_rational_denominator_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_rational_make_status(NplVal numerator, NplVal denominator, NplVal *out)
{
    NplIntegerView n, d;
    if (integer_view_status(&n, numerator, "rational", out) != 0)
        return 1;
    if (integer_view_status(&d, denominator, "rational", out) != 0)
        return 1;
    if (d.sign == 0) {
        *out = npl_make_error_object_internal("error", "rational",
                                              "zero denominator", numerator);
        return 1;
    }
    if (n.sign == 0) {
        *out = npl_fixnum(0);
        return 0;
    }
    npl_gc_root(&numerator);
    npl_gc_root(&denominator);
    NplVal common = npl_number_gcd(numerator, denominator);
    npl_gc_root(&common);
    numerator = npl_number_quotient(numerator, common);
    denominator = npl_number_quotient(denominator, common);
    if (d.sign < 0) {
        numerator = npl_number_sub(npl_fixnum(0), numerator);
        denominator = npl_number_sub(npl_fixnum(0), denominator);
    }
    NplVal result = numerator;
    if (denominator != npl_fixnum(1)) {
        NplRational *value = (NplRational *)npl_alloc_object(sizeof(NplRational));
        value->header.tag = BOX_RATIONAL;
        value->header.flags = 0;
        value->numerator = numerator;
        value->denominator = denominator;
        result = (NplVal)(uintptr_t)value | TAG_BOXED;
    }
    npl_gc_unroot(&common);
    npl_gc_unroot(&denominator);
    npl_gc_unroot(&numerator);
    *out = result;
    return 0;
}

NplVal npl_rational_make(NplVal numerator, NplVal denominator)
{
    NplVal out = npl_nil();
    if (npl_rational_make_status(numerator, denominator, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* Components are integers, so recursive numeric operations stay on the
 * integer path. Root every component and intermediate across allocations. */
static int rational_arithmetic_status(NplVal left, NplVal right, char operation,
                                      NplVal *out)
{
    NplVal values[6] = {npl_nil(), npl_nil(), npl_nil(), npl_nil(),
                        npl_nil(), npl_nil()};
    if (npl_rational_numerator_status(left, &values[0]) != 0) { *out = values[0]; return 1; }
    if (npl_rational_denominator_status(left, &values[1]) != 0) { *out = values[1]; return 1; }
    if (npl_rational_numerator_status(right, &values[2]) != 0) { *out = values[2]; return 1; }
    if (npl_rational_denominator_status(right, &values[3]) != 0) { *out = values[3]; return 1; }
    for (unsigned i = 0; i < 6; i++) npl_gc_root(&values[i]);
    if (operation == '+' || operation == '-') {
        values[4] = npl_number_mul(values[0], values[3]);
        values[5] = npl_number_mul(values[2], values[1]);
        values[4] = operation == '+' ? npl_number_add(values[4], values[5])
                                     : npl_number_sub(values[4], values[5]);
        values[5] = npl_number_mul(values[1], values[3]);
    } else if (operation == '*') {
        values[4] = npl_number_mul(values[0], values[2]);
        values[5] = npl_number_mul(values[1], values[3]);
    } else {
        if (values[2] == npl_fixnum(0)) {
            for (unsigned i = 6; i != 0; i--) npl_gc_unroot(&values[i - 1]);
            *out = npl_make_error_object_internal("error", "/",
                                                  "division by zero", left);
            return 1;
        }
        values[4] = npl_number_mul(values[0], values[3]);
        values[5] = npl_number_mul(values[1], values[2]);
    }
    int status = npl_rational_make_status(values[4], values[5], out);
    for (unsigned i = 6; i != 0; i--) npl_gc_unroot(&values[i - 1]);
    return status;
}

int npl_number_div_status(NplVal left, NplVal right, NplVal *out)
{
    if (npl_is_complex(left) || npl_is_complex(right)) {
        *out = npl_complex_arithmetic(left, right, '/');
        return 0;
    }
    if (npl_is_inexact(left) || npl_is_inexact(right)) {
        *out = npl_inexact_arithmetic(left, right, '/');
        return 0;
    }
    return rational_arithmetic_status(left, right, '/', out);
}

NplVal npl_number_div(NplVal left, NplVal right)
{
    NplVal out = npl_nil();
    if (npl_number_div_status(left, right, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_number_p(NplVal value)
{
    return (npl_is_fixnum(value) || is_rational_box(value) || npl_is_complex(value) ||
            npl_is_inexact(value) ||
            (npl_is_boxed(value) && npl_header(value)->tag == BOX_BIGNUM))
        ? npl_true() : npl_false();
}

NplVal npl_number_zero_p(NplVal value)
{
    if (npl_is_complex(value))
        return (npl_number_zero_p(npl_complex_real(value)) == npl_true() &&
                npl_number_zero_p(npl_complex_imag(value)) == npl_true())
            ? npl_true() : npl_false();
    if (npl_number_p(value) != npl_true()) return npl_false();
    return npl_number_compare(value, npl_fixnum(0)) == 0 ? npl_true() : npl_false();
}

/* Fixnums are tested first: the common case must not pay for the complex,
 * inexact, and rational tests. An overflowing fixnum result falls through to
 * the bignum path. */
int npl_number_add_status(NplVal left, NplVal right, NplVal *out)
{
    if (npl_is_fixnum(left) && npl_is_fixnum(right)) {
        int64_t sum = npl_fixnum_value(left) + npl_fixnum_value(right);
        if (sum >= -(INT64_C(1) << 61) && sum < (INT64_C(1) << 61)) {
            *out = npl_fixnum(sum);
            return 0;
        }
    }
    if (npl_is_complex(left) || npl_is_complex(right)) {
        *out = npl_complex_arithmetic(left, right, '+');
        return 0;
    }
    if (npl_is_inexact(left) || npl_is_inexact(right)) {
        *out = npl_inexact_arithmetic(left, right, '+');
        return 0;
    }
    if (is_rational_box(left) || is_rational_box(right))
        return rational_arithmetic_status(left, right, '+', out);
    volatile NplVal operands[2] = { left, right };
    (void)operands;
    NplIntegerView a;
    NplIntegerView b;
    if (integer_view_status(&a, left, "+", out) != 0) return 1;
    if (integer_view_status(&b, right, "+", out) != 0) return 1;
    if (a.sign == 0) { *out = right; return 0; }
    if (b.sign == 0) { *out = left; return 0; }
    if (a.sign == b.sign) {
        *out = integer_add_magnitudes(a.sign, &a, &b, 0);
        return 0;
    }
    int order = integer_magnitude_compare(&a, &b);
    if (order == 0) { *out = npl_fixnum(0); return 0; }
    if (order > 0) { *out = integer_add_magnitudes(a.sign, &a, &b, 1); return 0; }
    *out = integer_add_magnitudes(b.sign, &b, &a, 1);
    return 0;
}

NplVal npl_number_add(NplVal left, NplVal right)
{
    NplVal out = npl_nil();
    if (npl_number_add_status(left, right, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_number_sub_status(NplVal left, NplVal right, NplVal *out)
{
    if (npl_is_fixnum(left) && npl_is_fixnum(right)) {
        int64_t difference = npl_fixnum_value(left) - npl_fixnum_value(right);
        if (difference >= -(INT64_C(1) << 61) && difference < (INT64_C(1) << 61)) {
            *out = npl_fixnum(difference);
            return 0;
        }
    }
    if (npl_is_complex(left) || npl_is_complex(right)) {
        *out = npl_complex_arithmetic(left, right, '-');
        return 0;
    }
    if (npl_is_inexact(left) || npl_is_inexact(right)) {
        *out = npl_inexact_arithmetic(left, right, '-');
        return 0;
    }
    if (is_rational_box(left) || is_rational_box(right))
        return rational_arithmetic_status(left, right, '-', out);
    volatile NplVal operands[2] = { left, right };
    (void)operands;
    NplIntegerView a;
    NplIntegerView b;
    if (integer_view_status(&a, left, "-", out) != 0) return 1;
    if (integer_view_status(&b, right, "-", out) != 0) return 1;
    if (b.sign == 0) { *out = left; return 0; }
    b.sign = -b.sign;
    if (a.sign == 0) {
        uint32_t *limbs = (uint32_t *)malloc(
            (size_t)b.count * sizeof(uint32_t));
        if (!limbs) npl_runtime_oom_internal();
        memcpy(limbs, b.limbs, (size_t)b.count * sizeof(uint32_t));
        NplVal result =
            npl_box_integer_limbs_internal(b.sign, limbs, b.count);
        free(limbs);
        *out = result;
        return 0;
    }
    if (a.sign == b.sign) {
        *out = integer_add_magnitudes(a.sign, &a, &b, 0);
        return 0;
    }
    int order = integer_magnitude_compare(&a, &b);
    if (order == 0) { *out = npl_fixnum(0); return 0; }
    if (order > 0) { *out = integer_add_magnitudes(a.sign, &a, &b, 1); return 0; }
    *out = integer_add_magnitudes(b.sign, &b, &a, 1);
    return 0;
}

NplVal npl_number_sub(NplVal left, NplVal right)
{
    NplVal out = npl_nil();
    if (npl_number_sub_status(left, right, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_number_mul_status(NplVal left, NplVal right, NplVal *out)
{
    if (npl_is_complex(left) || npl_is_complex(right)) {
        *out = npl_complex_arithmetic(left, right, '*');
        return 0;
    }
    if (npl_is_inexact(left) || npl_is_inexact(right)) {
        *out = npl_inexact_arithmetic(left, right, '*');
        return 0;
    }
    if (is_rational_box(left) || is_rational_box(right))
        return rational_arithmetic_status(left, right, '*', out);
    if (npl_is_fixnum(left) && npl_is_fixnum(right)) {
        int64_t x = npl_fixnum_value(left), y = npl_fixnum_value(right);
        uint64_t ax = (uint64_t)(x < 0 ? -x : x);
        uint64_t ay = (uint64_t)(y < 0 ? -y : y);
        uint64_t limit = (x < 0) != (y < 0)
            ? NPL_FIXNUM_MAGNITUDE : NPL_FIXNUM_MAGNITUDE - 1;
        if (ay == 0 || ax <= limit / ay) {
            *out = npl_fixnum(x * y);
            return 0;
        }
    }
    volatile NplVal operands[2] = { left, right };
    (void)operands;
    NplIntegerView a;
    NplIntegerView b;
    if (integer_view_status(&a, left, "*", out) != 0) return 1;
    if (integer_view_status(&b, right, "*", out) != 0) return 1;
    if (a.sign == 0 || b.sign == 0) { *out = npl_fixnum(0); return 0; }
    if (a.sign > 0 && a.count == 1 && a.limbs[0] == 1) { *out = right; return 0; }
    if (b.sign > 0 && b.count == 1 && b.limbs[0] == 1) { *out = left; return 0; }
    const NplIntegerView *outer = a.count <= b.count ? &a : &b;
    const NplIntegerView *inner = a.count <= b.count ? &b : &a;
    uint64_t count = (uint64_t)a.count + b.count;
    NplBigint *number = alloc_integer(count);
    uint32_t *limbs = number->limbs;
    const uint32_t *outer_limbs = outer->limbs;
    const uint32_t *inner_limbs = inner->limbs;
    uint32_t outer_count = outer->count;
    uint32_t inner_count = inner->count;
    for (uint32_t i = 0; i < outer_count; i++) {
        uint64_t multiplier = outer_limbs[i];
        uint64_t carry = 0;
        uint32_t *row = limbs + i;
        for (uint32_t j = 0; j < inner_count; j++) {
            uint64_t current = multiplier * inner_limbs[j] + row[j] + carry;
            row[j] = (uint32_t)(current % NPL_BIG_BASE);
            carry = current / NPL_BIG_BASE;
        }
        row[inner_count] = (uint32_t)carry;
    }
    *out = finish_integer(number, a.sign == b.sign ? 1 : -1, (uint32_t)count);
    return 0;
}

NplVal npl_number_mul(NplVal left, NplVal right)
{
    NplVal out = npl_nil();
    if (npl_number_mul_status(left, right, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_number_compare_status(NplVal left, NplVal right, NplVal *out)
{
    if (npl_is_fixnum(left) && npl_is_fixnum(right)) {
        int64_t x = npl_fixnum_value(left), y = npl_fixnum_value(right);
        *out = npl_fixnum(x < y ? -1 : (x > y ? 1 : 0));
        return 0;
    }
    if (npl_is_complex(left) || npl_is_complex(right)) {
        *out = npl_make_error_object_internal(
            "error", "number comparison", "complex number is unordered",
            npl_is_complex(left) ? left : right);
        return 1;
    }
    if (npl_is_inexact(left) || npl_is_inexact(right)) {
        *out = npl_fixnum(npl_inexact_compare(left, right));
        return 0;
    }
    if (is_rational_box(left) || is_rational_box(right)) {
        npl_gc_root(&left);
        npl_gc_root(&right);
        NplVal ln = npl_nil(), ld = npl_nil(), rn = npl_nil(), rd = npl_nil();
        if (npl_rational_numerator_status(left, &ln) != 0) {
            npl_gc_unroot(&right); npl_gc_unroot(&left); *out = ln; return 1;
        }
        if (npl_rational_denominator_status(right, &rd) != 0) {
            npl_gc_unroot(&right); npl_gc_unroot(&left); *out = rd; return 1;
        }
        if (npl_rational_numerator_status(right, &rn) != 0) {
            npl_gc_unroot(&right); npl_gc_unroot(&left); *out = rn; return 1;
        }
        if (npl_rational_denominator_status(left, &ld) != 0) {
            npl_gc_unroot(&right); npl_gc_unroot(&left); *out = ld; return 1;
        }
        NplVal a = npl_number_mul(ln, rd);
        npl_gc_root(&a);
        NplVal b = npl_number_mul(rn, ld);
        int status = npl_number_compare_status(a, b, out);
        npl_gc_unroot(&a);
        npl_gc_unroot(&right);
        npl_gc_unroot(&left);
        return status;
    }
    NplIntegerView a;
    NplIntegerView b;
    if (integer_view_status(&a, left, "number comparison", out) != 0) return 1;
    if (integer_view_status(&b, right, "number comparison", out) != 0) return 1;
    if (a.sign != b.sign) {
        *out = npl_fixnum(a.sign < b.sign ? -1 : 1);
        return 0;
    }
    if (a.sign == 0) {
        *out = npl_fixnum(0);
        return 0;
    }
    int order = integer_magnitude_compare(&a, &b);
    *out = npl_fixnum(a.sign < 0 ? -order : order);
    return 0;
}

int32_t npl_number_compare(NplVal left, NplVal right)
{
    NplVal out = npl_nil();
    if (npl_number_compare_status(left, right, &out) != 0)
        npl_raise_record(out);
    return (int32_t)npl_fixnum_value(out);
}

NplVal npl_eqv(NplVal left, NplVal right)
{
    if (npl_is_complex(left) || npl_is_complex(right))
        return npl_inexact_eqv(left, right);
    if (npl_is_inexact(left) || npl_is_inexact(right))
        return npl_inexact_eqv(left, right);
    if (npl_number_p(left) == npl_true() && npl_number_p(right) == npl_true())
        return npl_number_compare(left, right) == 0 ? npl_true() : npl_false();
    /* Two pointer boxes are the same pointer when their addresses are. */
    if (npl_is_pointer(left) && npl_is_pointer(right))
        return npl_pointer_address(left, "eqv?") ==
               npl_pointer_address(right, "eqv?") ? npl_true() : npl_false();
    return left == right ? npl_true() : npl_false();
}

/* Search each base-10^9 quotient digit using unsigned limb magnitudes.
 * Scratch storage is outside the GC; only the final result is boxed. */
/* Divide a magnitude (base 10^9 limbs, little endian) in place by a small
 * divisor (< 2^32) and return the remainder: one linear pass. */
static uint32_t limbs_divide_small(uint32_t *limbs, uint32_t *count,
                                   uint32_t divisor)
{
    uint64_t remainder = 0;
    for (uint32_t i = *count; i != 0; i--) {
        uint64_t current = remainder * NPL_BIG_BASE + limbs[i - 1];
        limbs[i - 1] = (uint32_t)(current / divisor);
        remainder = current % divisor;
    }
    while (*count && limbs[*count - 1] == 0) (*count)--;
    return (uint32_t)remainder;
}

static int integer_divide_status(NplVal left, NplVal right, int want_remainder,
                                 NplVal *out)
{
    const char *who = want_remainder ? "remainder" : "quotient";
    NplIntegerView a, b;
    if (integer_view_status(&a, left, who, out) != 0) return 1;
    if (integer_view_status(&b, right, who, out) != 0) return 1;
    if (b.sign == 0) {
        *out = npl_make_error_object_internal("error", who, "division by zero",
                                              left);
        return 1;
    }
    if (a.sign == 0) { *out = npl_fixnum(0); return 0; }
    if (npl_is_fixnum(left) && npl_is_fixnum(right)) {
        int64_t x = npl_fixnum_value(left), y = npl_fixnum_value(right);
        if (want_remainder) { *out = npl_fixnum(x % y); return 0; }
        if (x != -(INT64_C(1) << 61) || y != -1) {
            *out = npl_fixnum(x / y);
            return 0;
        }
    }
    if (integer_magnitude_compare(&a, &b) < 0) {
        *out = want_remainder ? left : npl_fixnum(0);
        return 0;
    }
    if (b.count == 1) {
        uint32_t count = a.count;
        uint32_t *quotient = malloc((size_t)count * sizeof(uint32_t));
        if (!quotient) npl_runtime_oom_internal();
        memcpy(quotient, a.limbs, (size_t)count * sizeof(uint32_t));
        uint32_t remainder = limbs_divide_small(quotient, &count, b.limbs[0]);
        NplVal result = want_remainder
            ? npl_box_integer_limbs_internal(a.sign, &remainder,
                                             remainder ? 1 : 0)
            : npl_box_integer_limbs_internal(a.sign == b.sign ? 1 : -1,
                                             quotient, count);
        free(quotient);
        *out = result;
        return 0;
    }
    /* Long division (Knuth, TAOCP vol. 2, 4.3.1, Algorithm D) in base 10^9.
     * Both operands are scaled by d = BASE / (top divisor limb + 1) so the
     * divisor's top limb is at least BASE / 2; each quotient limb is then
     * estimated from the top two remainder limbs and is at most 2 too
     * large, which the correction steps fix. */
    uint32_t n = b.count, m = a.count - b.count;
    uint32_t *u = calloc((size_t)a.count + 1, sizeof(uint32_t));
    uint32_t *v = calloc((size_t)n, sizeof(uint32_t));
    uint32_t *q = calloc((size_t)m + 1, sizeof(uint32_t));
    if (!u || !v || !q) npl_runtime_oom_internal();
    uint64_t d = NPL_BIG_BASE / ((uint64_t)b.limbs[n - 1] + 1);
    uint64_t carry = 0;
    for (uint32_t i = 0; i < a.count; i++) {
        uint64_t t = (uint64_t)a.limbs[i] * d + carry;
        u[i] = (uint32_t)(t % NPL_BIG_BASE);
        carry = t / NPL_BIG_BASE;
    }
    u[a.count] = (uint32_t)carry;
    carry = 0;
    for (uint32_t i = 0; i < n; i++) {
        uint64_t t = (uint64_t)b.limbs[i] * d + carry;
        v[i] = (uint32_t)(t % NPL_BIG_BASE);
        carry = t / NPL_BIG_BASE;
    }
    for (uint32_t j = m + 1; j != 0; j--) {
        uint32_t k = j - 1;
        uint64_t top = (uint64_t)u[k + n] * NPL_BIG_BASE + u[k + n - 1];
        uint64_t qhat = top / v[n - 1];
        uint64_t rhat = top % v[n - 1];
        while (qhat >= NPL_BIG_BASE ||
               (n >= 2 && qhat * v[n - 2] >
                          rhat * NPL_BIG_BASE + u[k + n - 2])) {
            qhat--;
            rhat += v[n - 1];
            if (rhat >= NPL_BIG_BASE) break;
        }
        /* u[k .. k+n] -= qhat * v */
        int64_t borrow = 0;
        carry = 0;
        for (uint32_t i = 0; i < n; i++) {
            uint64_t product = qhat * v[i] + carry;
            carry = product / NPL_BIG_BASE;
            int64_t t = (int64_t)u[k + i] -
                        (int64_t)(product % NPL_BIG_BASE) - borrow;
            borrow = t < 0;
            u[k + i] = (uint32_t)(t + (borrow ? (int64_t)NPL_BIG_BASE : 0));
        }
        int64_t t = (int64_t)u[k + n] - (int64_t)carry - borrow;
        borrow = t < 0;
        u[k + n] = (uint32_t)(t + (borrow ? (int64_t)NPL_BIG_BASE : 0));
        if (borrow) {
            /* qhat was one too large: add v back. */
            qhat--;
            uint64_t add = 0;
            for (uint32_t i = 0; i < n; i++) {
                uint64_t sum = (uint64_t)u[k + i] + v[i] + add;
                u[k + i] = (uint32_t)(sum % NPL_BIG_BASE);
                add = sum / NPL_BIG_BASE;
            }
            u[k + n] = (uint32_t)(((uint64_t)u[k + n] + add) % NPL_BIG_BASE);
        }
        q[k] = (uint32_t)qhat;
    }
    NplVal result;
    if (want_remainder) {
        /* Unscale: the remainder is u[0 .. n-1] / d. */
        uint32_t count = n;
        while (count && u[count - 1] == 0) count--;
        (void)limbs_divide_small(u, &count, (uint32_t)d);
        result = npl_box_integer_limbs_internal(a.sign, u, count);
    } else {
        result = npl_box_integer_limbs_internal(a.sign == b.sign ? 1 : -1,
                                                q, m + 1);
    }
    free(q);
    free(v);
    free(u);
    *out = result;
    return 0;
}

int npl_number_quotient_status(NplVal left, NplVal right, NplVal *out)
{
    return integer_divide_status(left, right, 0, out);
}

NplVal npl_number_quotient(NplVal left, NplVal right)
{
    NplVal out = npl_nil();
    if (npl_number_quotient_status(left, right, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_number_remainder_status(NplVal left, NplVal right, NplVal *out)
{
    return integer_divide_status(left, right, 1, out);
}

NplVal npl_number_remainder(NplVal left, NplVal right)
{
    NplVal out = npl_nil();
    if (npl_number_remainder_status(left, right, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_number_gcd_status(NplVal left, NplVal right, NplVal *out)
{
    NplIntegerView a, b;
    if (integer_view_status(&a, left, "gcd", out) != 0) return 1;
    if (integer_view_status(&b, right, "gcd", out) != 0) return 1;
    npl_gc_root(&left);
    npl_gc_root(&right);
    if (a.sign < 0) left = npl_number_sub(npl_fixnum(0), left);
    if (b.sign < 0) right = npl_number_sub(npl_fixnum(0), right);
    while (right != npl_fixnum(0)) {
        NplVal rest = npl_number_remainder(left, right);
        left = right;
        right = rest;
    }
    npl_gc_unroot(&right);
    npl_gc_unroot(&left);
    *out = left;
    return 0;
}

NplVal npl_number_gcd(NplVal left, NplVal right)
{
    NplVal out = npl_nil();
    if (npl_number_gcd_status(left, right, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* Digits of an integer in radix 2..36. Base 10 prints each base-10^9 limb
 * as nine digits directly (linear time). Other radices take whole chunks
 * of digits per division by radix^k (the largest power below 2^32), so a
 * conversion is quadratic in the length with a small constant, not cubic
 * as with one full division per digit. */
/* A cancellation or primitive error can longjmp out of the conversion loop;
 * the cleanup stack frees these C scratch buffers at the unwind landing. */
static void free_scratch_buffer(void *argument) { free(argument); }

static int integer_to_string_radix_status(NplVal value, int radix, NplVal *out)
{
    static const char digits[] = "0123456789abcdefghijklmnopqrstuvwxyz";
    NplIntegerView view;
    if (integer_view_status(&view, value, "number->string", out) != 0)
        return 1;
    if (view.sign == 0) { *out = npl_string("0", 1); return 0; }
    size_t capacity = (size_t)view.count * 32 + 2;
    char *buffer = malloc(capacity);
    if (!buffer) npl_runtime_oom_internal();
    npl_cleanup_push(free_scratch_buffer, buffer);
    size_t length = 0;
    if (radix == 10) {
        char chunk[16];
        int used = snprintf(chunk, sizeof(chunk), "%u",
                            (unsigned)view.limbs[view.count - 1]);
        if (view.sign < 0) buffer[length++] = '-';
        memcpy(buffer + length, chunk, (size_t)used);
        length += (size_t)used;
        for (uint32_t i = view.count - 1; i != 0; i--) {
            snprintf(chunk, sizeof(chunk), "%09u", (unsigned)view.limbs[i - 1]);
            memcpy(buffer + length, chunk, 9);
            length += 9;
        }
    } else {
        uint32_t chunk_digits = 0;
        uint64_t power = 1;
        while (power * (uint64_t)radix <= UINT32_MAX) {
            power *= (uint64_t)radix;
            chunk_digits++;
        }
        uint32_t count = view.count;
        uint32_t *work = malloc((size_t)count * sizeof(uint32_t));
        if (!work) npl_runtime_oom_internal();
        npl_cleanup_push(free_scratch_buffer, work);
        memcpy(work, view.limbs, (size_t)count * sizeof(uint32_t));
        while (count) {
            npl_safepoint_poll();   /* long runtime loop: bignum printing */
            uint32_t chunk = limbs_divide_small(work, &count, (uint32_t)power);
            for (uint32_t k = 0; k < chunk_digits; k++) {
                if (count == 0 && chunk == 0) break;
                buffer[length++] = digits[chunk % (uint32_t)radix];
                chunk /= (uint32_t)radix;
            }
        }
        free(work);
        npl_cleanup_pop();
        if (view.sign < 0) buffer[length++] = '-';
        for (size_t index = 0; index < length / 2; index++) {
            char swap = buffer[index];
            buffer[index] = buffer[length - index - 1];
            buffer[length - index - 1] = swap;
        }
    }
    NplVal result = npl_string(buffer, (uint32_t)length);
    free(buffer);
    npl_cleanup_pop();
    *out = result;
    return 0;
}

int npl_number_to_string_radix_status(NplVal value, NplVal radix, NplVal *out)
{
    if (!npl_is_fixnum(radix) || npl_fixnum_value(radix) < 2 ||
        npl_fixnum_value(radix) > 36) {
        *out = npl_false();
        return 0;
    }
    int base = (int)npl_fixnum_value(radix);
    if (is_rational_box(value)) {
        npl_gc_root(&value);
        NplVal numerator = npl_nil();
        if (npl_number_to_string_radix_status(npl_rational_numerator(value),
                                              radix, &numerator) != 0) {
            npl_gc_unroot(&value);
            *out = numerator;
            return 1;
        }
        npl_gc_root(&numerator);
        NplVal denominator = npl_nil();
        if (npl_number_to_string_radix_status(npl_rational_denominator(value),
                                              radix, &denominator) != 0) {
            npl_gc_unroot(&numerator);
            npl_gc_unroot(&value);
            *out = denominator;
            return 1;
        }
        const NplString *n = (const NplString *)npl_header(numerator);
        const NplString *d = (const NplString *)npl_header(denominator);
        uint64_t length = (uint64_t)n->length + 1 + d->length;
        if (length > UINT32_MAX || length > SIZE_MAX) npl_runtime_oom_internal();
        char *buffer = malloc((size_t)length);
        if (!buffer) npl_runtime_oom_internal();
        memcpy(buffer, n->data, n->length);
        buffer[n->length] = '/';
        memcpy(buffer + n->length + 1, d->data, d->length);
        NplVal result = npl_string(buffer, (uint32_t)length);
        free(buffer);
        npl_gc_unroot(&numerator);
        npl_gc_unroot(&value);
        *out = result;
        return 0;
    }
    return integer_to_string_radix_status(value, base, out);
}

NplVal npl_number_to_string_radix(NplVal value, NplVal radix)
{
    NplVal out = npl_nil();
    if (npl_number_to_string_radix_status(value, radix, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_number_to_string(NplVal value)
{
    if (npl_is_complex(value)) {
        npl_gc_root(&value);
        NplVal real = npl_number_to_string(npl_complex_real(value));
        NplVal imag = npl_number_to_string(npl_complex_imag(value));
        npl_gc_root(&real); npl_gc_root(&imag);
        const NplString *r = (const NplString *)npl_header(real);
        const NplString *i = (const NplString *)npl_header(imag);
        /* The imaginary text supplies its own sign when it has one ("-2",
         * "+inf.0", "-nan.0"); otherwise a '+' joins the parts. */
        int signed_text = i->length && (i->data[0] == '-' || i->data[0] == '+');
        uint64_t length = (uint64_t)r->length + 1 + i->length + 1;
        if (length > UINT32_MAX || length > SIZE_MAX) npl_runtime_oom_internal();
        char *buffer = malloc((size_t)length);
        if (!buffer) npl_runtime_oom_internal();
        memcpy(buffer, r->data, r->length);
        size_t used = r->length;
        if (!signed_text) buffer[used++] = '+';
        memcpy(buffer + used, i->data, i->length);
        used += i->length;
        buffer[used++] = 'i';
        NplVal result = npl_string(buffer, (uint32_t)used);
        free(buffer);
        npl_gc_unroot(&imag); npl_gc_unroot(&real); npl_gc_unroot(&value);
        return result;
    }
    if (npl_is_inexact(value)) return npl_inexact_string(value);
    return npl_number_to_string_radix(value, npl_fixnum(10));
}
