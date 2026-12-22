/* complex.c — canonical rectangular complex representation and arithmetic.
 * Components are real numbers; component arithmetic reuses numeric dispatch. */

#include "npl.h"
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int npl_is_complex(NplVal value)
{
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_COMPLEX;
}

/* Canonical rectangular form: an exact-zero imaginary part denotes a real
 * number, and a complex box never mixes exact and inexact components. */
int npl_complex_make_status(NplVal real, NplVal imag, NplVal *out)
{
    if (npl_number_p(real) != npl_true() || npl_is_complex(real)) {
        *out = npl_make_error_object_internal("error", "make-rectangular",
                                              "expected a real number", real);
        return 1;
    }
    if (npl_number_p(imag) != npl_true() || npl_is_complex(imag)) {
        *out = npl_make_error_object_internal("error", "make-rectangular",
                                              "expected a real number", imag);
        return 1;
    }
    if (imag == npl_fixnum(0)) {
        *out = real;
        return 0;
    }
    npl_gc_root(&real);
    npl_gc_root(&imag);
    if (npl_is_inexact(real) != npl_is_inexact(imag)) {
        real = npl_exact_to_inexact(real);
        imag = npl_exact_to_inexact(imag);
    }
    NplComplex *complex = (NplComplex *)npl_alloc_object(sizeof(NplComplex));
    complex->header.tag = BOX_COMPLEX;
    complex->header.flags = 0;
    complex->real = real;
    complex->imag = imag;
    npl_gc_unroot(&imag);
    npl_gc_unroot(&real);
    *out = (NplVal)(uintptr_t)complex | TAG_BOXED;
    return 0;
}

NplVal npl_complex_make(NplVal real, NplVal imag)
{
    NplVal out = npl_nil();
    if (npl_complex_make_status(real, imag, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_complex_p(NplVal value)
{
    return npl_is_complex(value) ? npl_true() : npl_false();
}

NplVal npl_complex_real(NplVal value)
{
    if (!npl_is_complex(value)) return value;
    return ((NplComplex *)npl_header(value))->real;
}

NplVal npl_complex_imag(NplVal value)
{
    if (!npl_is_complex(value)) return npl_fixnum(0);
    return ((NplComplex *)npl_header(value))->imag;
}

/* Every component and intermediate stays rooted across later allocations. */
NplVal npl_complex_arithmetic(NplVal left, NplVal right, char operation)
{
    enum { A, B, C, D, REAL, IMAG, T0, T1, T2, COUNT };
    NplVal v[COUNT] = {npl_complex_real(left), npl_complex_imag(left),
                       npl_complex_real(right), npl_complex_imag(right)};
    for (unsigned i = REAL; i < COUNT; i++) v[i] = npl_nil();
    for (unsigned i = 0; i < COUNT; i++) npl_gc_root(&v[i]);
    if (operation == '+' || operation == '-') {
        v[REAL] = operation == '+' ? npl_number_add(v[A], v[C])
                                   : npl_number_sub(v[A], v[C]);
        v[IMAG] = operation == '+' ? npl_number_add(v[B], v[D])
                                   : npl_number_sub(v[B], v[D]);
    } else if (operation == '*') {
        v[T0] = npl_number_mul(v[A], v[C]);
        v[T1] = npl_number_mul(v[B], v[D]);
        v[REAL] = npl_number_sub(v[T0], v[T1]);
        v[T0] = npl_number_mul(v[A], v[D]);
        v[T1] = npl_number_mul(v[B], v[C]);
        v[IMAG] = npl_number_add(v[T0], v[T1]);
    } else if (npl_is_inexact(v[A]) || npl_is_inexact(v[B]) ||
               npl_is_inexact(v[C]) || npl_is_inexact(v[D])) {
        /* Smith's algorithm avoids intermediate overflow/underflow in c^2 + d^2. */
        double a = npl_real_double(v[A]);
        double b = npl_real_double(v[B]);
        double c = npl_real_double(v[C]);
        double d = npl_real_double(v[D]);
        double re, im;
        if (fabs(d) <= fabs(c)) {
            double r = d / c;
            if (r == 0.0 && d != 0.0) {
                /* d/c underflowed.  Forming b*r drops the cross term
                 * b*d/c^2, which can still be representable: (0+1e308i) /
                 * (1e100+1e-300i) has a real part of about 1e-192.  With
                 * |d/c| < 2^-1075 and |c| <= DBL_MAX, every product below
                 * stays under 2^975, so the direct form cannot overflow. */
                re = (a + (b * d) / c) / c;
                im = (b - (a * d) / c) / c;
            } else {
                double denom = c + d * r;
                re = (a + b * r) / denom;
                im = (b - a * r) / denom;
            }
        } else {
            double r = c / d;
            if (r == 0.0 && c != 0.0) {
                /* Symmetric case: c/d underflowed, keep the a*c/d^2 and
                 * b*c/d^2 cross terms. */
                re = (b + (a * c) / d) / d;
                im = ((b * c) / d - a) / d;
            } else {
                double denom = d + c * r;
                re = (a * r + b) / denom;
                im = (b * r - a) / denom;
            }
        }
        v[REAL] = npl_float(re);
        v[IMAG] = npl_float(im);
    } else {
        v[T0] = npl_number_mul(v[C], v[C]);
        v[T1] = npl_number_mul(v[D], v[D]);
        v[T2] = npl_number_add(v[T0], v[T1]);
        v[T0] = npl_number_mul(v[A], v[C]);
        v[T1] = npl_number_mul(v[B], v[D]);
        v[T0] = npl_number_add(v[T0], v[T1]);
        v[REAL] = npl_number_div(v[T0], v[T2]);
        v[T0] = npl_number_mul(v[B], v[C]);
        v[T1] = npl_number_mul(v[A], v[D]);
        v[T0] = npl_number_sub(v[T0], v[T1]);
        v[IMAG] = npl_number_div(v[T0], v[T2]);
    }
    NplVal result = npl_complex_make(v[REAL], v[IMAG]);
    for (unsigned i = COUNT; i != 0; i--) npl_gc_unroot(&v[i - 1]);
    return result;
}
