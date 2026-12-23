#include "npl.h"
#include <stdint.h>

static uintptr_t old_inner;
static const uintptr_t mask = UINT64_C(0x5a5a5a5a5a5a5a5a);

NplVal npl_separate_gc_collect(void)
{
    for (int i = 0; i < 8192; ++i)
        (void)npl_cons(npl_fixnum(i), npl_nil());
    npl_gc_collect_minor_internal();
    return npl_unspecified();
}

NplVal npl_separate_gc_root_count(void)
{
    return npl_fixnum(npl_gc_root_count_internal());
}

NplVal npl_separate_gc_make_pair(void)
{
    NplVal inner = npl_cons(npl_fixnum(701), npl_fixnum(702));
    old_inner = (uintptr_t)inner ^ mask;
    return npl_cons(inner, npl_fixnum(703));
}

NplVal npl_separate_gc_moved(NplVal value)
{
    if (!npl_is_pair(value)) return npl_false();
    NplVal pair = npl_car(value);
    return npl_is_pair(pair) && ((uintptr_t)pair ^ mask) != old_inner
        ? npl_true() : npl_false();
}
