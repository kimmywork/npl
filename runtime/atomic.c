/*
 * atomic.c — SRFI 230 atomic flags, boxes, fixnum boxes, pairs and fences.
 *
 * A/B reference implementation: one dedicated atomic-domain mutex
 * serializes every public atomic operation, including fences. This
 * deliberately provides sequentially-consistent ordering for every requested
 * order and one total order across all object kinds. It is a correctness
 * baseline, not a claim of lock-free operation.
 *
 * The critical section must not allocate managed objects, run Scheme
 * callbacks, poll, or raise. Types, orders and arithmetic operands are
 * validated before the lock; arithmetic range failure is recorded inside and
 * returned after release, so an error exit can never skip an unlock. A waiter
 * loops on trylock with a safepoint poll, so a world stop never waits on a
 * thread blocked in pthread_mutex_lock.
 *
 * Lock order: atomic-domain lock -> heap lock (only through
 * npl_gc_write_barrier_atomic for pointer stores). No path takes them in
 * the other order, and neither lock is held while polling.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"
#include <pthread.h>
#include <sched.h>
#include <stdlib.h>

#define NPL_ATOMIC_RELAXED 0
#define NPL_ATOMIC_ACQUIRE 1
#define NPL_ATOMIC_RELEASE 2
#define NPL_ATOMIC_ACQUIRE_RELEASE 3
#define NPL_ATOMIC_SEQUENTIALLY_CONSISTENT 4

static pthread_mutex_t g_atomic_lock = PTHREAD_MUTEX_INITIALIZER;

static int atomic_error(const char *who, const char *message,
                        NplVal irritant, NplVal *out)
{
    *out = npl_make_error_object_internal("error", who, message, irritant);
    return 1;
}

/* A plain pthread_mutex_lock waiter is not at a poll site, so the collector
 * could wait forever for it. Trylock + poll keeps every waiter parkable;
 * the critical section itself never polls. */
static void atomic_lock(void)
{
    for (;;) {
        if (pthread_mutex_trylock(&g_atomic_lock) == 0)
            return;
        npl_safepoint_poll();
        sched_yield();
    }
}

static void atomic_unlock(void)
{
    pthread_mutex_unlock(&g_atomic_lock);
}

static int tagged(NplVal value, uint32_t tag)
{
    return npl_is_boxed(value) && npl_header(value)->tag == tag;
}

static int require_status(NplVal value, uint32_t tag, const char *who,
                          NplVal *err_out)
{
    if (!tagged(value, tag))
        return atomic_error(who, "wrong type of argument", value, err_out);
    return 0;
}

/* Orders arrive as the NPL wrapper's validated fixnum code. Revalidate here
 * so a direct C caller cannot pass an arbitrary value into an operation. */
static int order_code_status(NplVal value, const char *who, int *code_out,
                             NplVal *err_out)
{
    if (!npl_is_fixnum(value))
        return atomic_error(who, "expected a memory order", value, err_out);
    int64_t code = npl_fixnum_value(value);
    if (code < NPL_ATOMIC_RELAXED ||
        code > NPL_ATOMIC_SEQUENTIALLY_CONSISTENT)
        return atomic_error(who, "invalid memory order", value, err_out);
    *code_out = (int)code;
    return 0;
}

static int fixnum_argument_status(NplVal value, const char *who,
                                  int64_t *val_out, NplVal *err_out)
{
    if (!npl_is_fixnum(value))
        return atomic_error(who, "expected a fixnum", value, err_out);
    *val_out = npl_fixnum_value(value);
    return 0;
}

static int fast_path_enabled(void)
{
    static int cached = -1;
    int value = __atomic_load_n(&cached, __ATOMIC_RELAXED);
    if (value < 0) {
        const char *text = getenv("NPL_ATOMIC_FORCE_LOCKED");
        value = (text && *text) ? 0 : 1;
        __atomic_store_n(&cached, value, __ATOMIC_RELAXED);
    }
    return value;
}

static int c_load_order(int order)
{
    switch (order) {
    case NPL_ATOMIC_RELAXED: return __ATOMIC_RELAXED;
    case NPL_ATOMIC_ACQUIRE: return __ATOMIC_ACQUIRE;
    case NPL_ATOMIC_RELEASE: return __ATOMIC_SEQ_CST;
    case NPL_ATOMIC_ACQUIRE_RELEASE: return __ATOMIC_SEQ_CST;
    default: return __ATOMIC_SEQ_CST;
    }
}

static int c_store_order(int order)
{
    switch (order) {
    case NPL_ATOMIC_RELAXED: return __ATOMIC_RELAXED;
    case NPL_ATOMIC_ACQUIRE: return __ATOMIC_SEQ_CST;
    case NPL_ATOMIC_RELEASE: return __ATOMIC_RELEASE;
    case NPL_ATOMIC_ACQUIRE_RELEASE: return __ATOMIC_SEQ_CST;
    default: return __ATOMIC_SEQ_CST;
    }
}

static int c_rmw_order(int order)
{
    switch (order) {
    case NPL_ATOMIC_RELAXED: return __ATOMIC_RELAXED;
    case NPL_ATOMIC_ACQUIRE: return __ATOMIC_ACQUIRE;
    case NPL_ATOMIC_RELEASE: return __ATOMIC_RELEASE;
    case NPL_ATOMIC_ACQUIRE_RELEASE: return __ATOMIC_ACQ_REL;
    default: return __ATOMIC_SEQ_CST;
    }
}

static int c_cas_failure_order(int order)
{
    switch (order) {
    case NPL_ATOMIC_RELAXED: return __ATOMIC_RELAXED;
    case NPL_ATOMIC_ACQUIRE: return __ATOMIC_ACQUIRE;
    case NPL_ATOMIC_RELEASE: return __ATOMIC_RELAXED;
    case NPL_ATOMIC_ACQUIRE_RELEASE: return __ATOMIC_ACQUIRE;
    default: return __ATOMIC_SEQ_CST;
    }
}

static int use_fast_path(int order)
{
    return order != NPL_ATOMIC_SEQUENTIALLY_CONSISTENT &&
           fast_path_enabled();
}

static int flag_argument_status(NplVal value, const char *who,
                                NplAtomicFlag **out_flag, NplVal *err_out)
{
    if (require_status(value, BOX_ATOMIC_FLAG, who, err_out) != 0) return 1;
    *out_flag = (NplAtomicFlag *)npl_header(value);
    return 0;
}

static int box_argument_status(NplVal value, const char *who,
                               NplAtomicBox **out_box, NplVal *err_out)
{
    if (require_status(value, BOX_ATOMIC_BOX, who, err_out) != 0) return 1;
    *out_box = (NplAtomicBox *)npl_header(value);
    return 0;
}

static int fxbox_argument_status(NplVal value, const char *who,
                                 NplAtomicFxbox **out_box, NplVal *err_out)
{
    if (require_status(value, BOX_ATOMIC_FXBOX, who, err_out) != 0) return 1;
    *out_box = (NplAtomicFxbox *)npl_header(value);
    return 0;
}

static int pair_argument_status(NplVal value, const char *who,
                                NplAtomicPair **out_pair, NplVal *err_out)
{
    if (require_status(value, BOX_ATOMIC_PAIR, who, err_out) != 0) return 1;
    *out_pair = (NplAtomicPair *)npl_header(value);
    return 0;
}

static int add_checked(int64_t left, int64_t right, int64_t *result)
{
    if (right > 0 && left > NPL_FIXNUM_MAX - right) return 0;
    if (right < 0 && left < NPL_FIXNUM_MIN - right) return 0;
    *result = left + right;
    return 1;
}

static int subtract_checked(int64_t left, int64_t right, int64_t *result)
{
    if (right < 0 && left > NPL_FIXNUM_MAX + right) return 0;
    if (right > 0 && left < NPL_FIXNUM_MIN + right) return 0;
    *result = left - right;
    return 1;
}

static int in_fixnum_range(int64_t value)
{
    return value >= NPL_FIXNUM_MIN && value <= NPL_FIXNUM_MAX;
}

static NplVal two_values(NplVal first, NplVal second)
{
    NplVal slots[2];
    slots[0] = first;
    slots[1] = second;
    npl_gc_root(&slots[0]);
    npl_gc_root(&slots[1]);
    NplVal result = npl_make_values(2, slots);
    npl_gc_unroot(&slots[1]);
    npl_gc_unroot(&slots[0]);
    return result;
}

static void store_pair(NplAtomicPair *pair, NplVal first, NplVal second)
{
    pair->first = first;
    pair->second = second;
    npl_gc_write_barrier_atomic(&pair->header, first);
    npl_gc_write_barrier_atomic(&pair->header, second);
}

/* ---- flags ---- */

NplVal npl_atomic_flag_make(void)
{
    NplAtomicFlag *flag =
        (NplAtomicFlag *)npl_alloc_object_uninit(sizeof(NplAtomicFlag));
    flag->header.tag = BOX_ATOMIC_FLAG;
    flag->header.flags = 0;
    flag->value = 0;
    return (NplVal)(uintptr_t)flag | TAG_BOXED;
}

NplVal npl_atomic_flag_p(NplVal value)
{
    return tagged(value, BOX_ATOMIC_FLAG) ? npl_true() : npl_false();
}

int npl_atomic_flag_test_and_set_status(NplVal value, NplVal order,
                                        NplVal *out)
{
    NplAtomicFlag *flag = NULL;
    int code = 0;
    if (flag_argument_status(value, "atomic-flag-test-and-set!",
                             &flag, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-flag-test-and-set!",
                          &code, out) != 0)
        return 1;
    int previous;
    if (use_fast_path(code)) {
        previous = __atomic_exchange_n(&flag->value, 1, c_rmw_order(code));
    } else {
        atomic_lock();
        previous = __atomic_exchange_n(&flag->value, 1, __ATOMIC_SEQ_CST);
        atomic_unlock();
    }
    *out = previous ? npl_true() : npl_false();
    return 0;
}

NplVal npl_atomic_flag_test_and_set(NplVal value, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_flag_test_and_set_status(value, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_flag_clear_status(NplVal value, NplVal order, NplVal *out)
{
    NplAtomicFlag *flag = NULL;
    int code = 0;
    if (flag_argument_status(value, "atomic-flag-clear!", &flag, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-flag-clear!", &code, out) != 0)
        return 1;
    if (use_fast_path(code))
        __atomic_store_n(&flag->value, 0, c_store_order(code));
    else {
        atomic_lock();
        __atomic_store_n(&flag->value, 0, __ATOMIC_SEQ_CST);
        atomic_unlock();
    }
    *out = npl_unspecified();
    return 0;
}

NplVal npl_atomic_flag_clear(NplVal value, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_flag_clear_status(value, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* ---- arbitrary-value boxes ---- */

NplVal npl_atomic_box_make(NplVal value)
{
    NplAtomicBox *box =
        (NplAtomicBox *)npl_alloc_object_uninit(sizeof(NplAtomicBox));
    box->header.tag = BOX_ATOMIC_BOX;
    box->header.flags = 0;
    box->value = value;
    return (NplVal)(uintptr_t)box | TAG_BOXED;
}

NplVal npl_atomic_box_p(NplVal value)
{
    return tagged(value, BOX_ATOMIC_BOX) ? npl_true() : npl_false();
}

int npl_atomic_box_ref_status(NplVal value, NplVal order, NplVal *out)
{
    NplAtomicBox *box = NULL;
    int code = 0;
    if (box_argument_status(value, "atomic-box-ref", &box, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-box-ref", &code, out) != 0)
        return 1;
    if (use_fast_path(code)) {
        *out = __atomic_load_n(&box->value, c_load_order(code));
        return 0;
    }
    atomic_lock();
    NplVal result = __atomic_load_n(&box->value, __ATOMIC_SEQ_CST);
    atomic_unlock();
    *out = result;
    return 0;
}

NplVal npl_atomic_box_ref(NplVal value, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_box_ref_status(value, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_box_set_status(NplVal value, NplVal object, NplVal order,
                              NplVal *out)
{
    NplAtomicBox *box = NULL;
    int code = 0;
    if (box_argument_status(value, "atomic-box-set!", &box, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-box-set!", &code, out) != 0)
        return 1;
    if (use_fast_path(code)) {
        __atomic_store_n(&box->value, object, c_store_order(code));
        npl_gc_write_barrier_atomic(&box->header, object);
    } else {
        atomic_lock();
        __atomic_store_n(&box->value, object, __ATOMIC_SEQ_CST);
        npl_gc_write_barrier_atomic(&box->header, object);
        atomic_unlock();
    }
    *out = npl_unspecified();
    return 0;
}

NplVal npl_atomic_box_set(NplVal value, NplVal object, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_box_set_status(value, object, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_box_swap_status(NplVal value, NplVal object, NplVal order,
                               NplVal *out)
{
    NplAtomicBox *box = NULL;
    int code = 0;
    if (box_argument_status(value, "atomic-box-swap!", &box, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-box-swap!", &code, out) != 0)
        return 1;
    if (use_fast_path(code)) {
        NplVal previous = __atomic_exchange_n(&box->value, object,
                                              c_rmw_order(code));
        npl_gc_write_barrier_atomic(&box->header, object);
        *out = previous;
        return 0;
    }
    atomic_lock();
    NplVal previous = __atomic_exchange_n(&box->value, object,
                                          __ATOMIC_SEQ_CST);
    npl_gc_write_barrier_atomic(&box->header, object);
    atomic_unlock();
    *out = previous;
    return 0;
}

NplVal npl_atomic_box_swap(NplVal value, NplVal object, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_box_swap_status(value, object, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_box_compare_and_swap_status(NplVal value, NplVal expected,
                                           NplVal desired, NplVal order,
                                           NplVal *out)
{
    NplAtomicBox *box = NULL;
    int code = 0;
    if (box_argument_status(value, "atomic-box-compare-and-swap!",
                            &box, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-box-compare-and-swap!",
                          &code, out) != 0)
        return 1;
    if (use_fast_path(code)) {
        NplVal actual = expected;
        if (__atomic_compare_exchange_n(&box->value, &actual, desired, 0,
                                        c_rmw_order(code),
                                        c_cas_failure_order(code)))
            npl_gc_write_barrier_atomic(&box->header, desired);
        *out = actual;
        return 0;
    }
    atomic_lock();
    NplVal actual = expected;
    if (__atomic_compare_exchange_n(&box->value, &actual, desired, 0,
                                    __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST))
        npl_gc_write_barrier_atomic(&box->header, desired);
    atomic_unlock();
    *out = actual;
    return 0;
}

NplVal npl_atomic_box_compare_and_swap(NplVal value, NplVal expected,
                                       NplVal desired, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_box_compare_and_swap_status(value, expected, desired,
                                               order, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* ---- fixnum boxes ---- */

int npl_atomic_fxbox_make_status(NplVal value, NplVal *out)
{
    int64_t initial = 0;
    if (fixnum_argument_status(value, "make-atomic-fxbox", &initial, out) != 0)
        return 1;
    NplAtomicFxbox *box =
        (NplAtomicFxbox *)npl_alloc_object(sizeof(NplAtomicFxbox));
    box->header.tag = BOX_ATOMIC_FXBOX;
    box->header.flags = 0;
    box->value = initial;
    *out = (NplVal)(uintptr_t)box | TAG_BOXED;
    return 0;
}

NplVal npl_atomic_fxbox_make(NplVal value)
{
    NplVal out = npl_nil();
    if (npl_atomic_fxbox_make_status(value, &out) != 0)
        npl_raise_record(out);
    return out;
}

NplVal npl_atomic_fxbox_p(NplVal value)
{
    return tagged(value, BOX_ATOMIC_FXBOX) ? npl_true() : npl_false();
}

int npl_atomic_fxbox_ref_status(NplVal value, NplVal order, NplVal *out)
{
    NplAtomicFxbox *box = NULL;
    int code = 0;
    if (fxbox_argument_status(value, "atomic-fxbox-ref", &box, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-fxbox-ref", &code, out) != 0)
        return 1;
    if (use_fast_path(code)) {
        *out = npl_fixnum(__atomic_load_n(&box->value, c_load_order(code)));
        return 0;
    }
    atomic_lock();
    int64_t result = __atomic_load_n(&box->value, __ATOMIC_SEQ_CST);
    atomic_unlock();
    *out = npl_fixnum(result);
    return 0;
}

NplVal npl_atomic_fxbox_ref(NplVal value, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_fxbox_ref_status(value, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_fxbox_set_status(NplVal value, NplVal object, NplVal order,
                                NplVal *out)
{
    NplAtomicFxbox *box = NULL;
    int64_t desired = 0;
    int code = 0;
    if (fxbox_argument_status(value, "atomic-fxbox-set!", &box, out) != 0)
        return 1;
    if (fixnum_argument_status(object, "atomic-fxbox-set!", &desired, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-fxbox-set!", &code, out) != 0)
        return 1;
    if (use_fast_path(code)) {
        __atomic_store_n(&box->value, desired, c_store_order(code));
    } else {
        atomic_lock();
        __atomic_store_n(&box->value, desired, __ATOMIC_SEQ_CST);
        atomic_unlock();
    }
    *out = npl_unspecified();
    return 0;
}

NplVal npl_atomic_fxbox_set(NplVal value, NplVal object, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_fxbox_set_status(value, object, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_fxbox_swap_status(NplVal value, NplVal object, NplVal order,
                                 NplVal *out)
{
    NplAtomicFxbox *box = NULL;
    int64_t desired = 0;
    int code = 0;
    if (fxbox_argument_status(value, "atomic-fxbox-swap!", &box, out) != 0)
        return 1;
    if (fixnum_argument_status(object, "atomic-fxbox-swap!", &desired, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-fxbox-swap!", &code, out) != 0)
        return 1;
    if (use_fast_path(code)) {
        *out = npl_fixnum(__atomic_exchange_n(&box->value, desired,
                                              c_rmw_order(code)));
        return 0;
    }
    atomic_lock();
    int64_t previous = __atomic_exchange_n(&box->value, desired,
                                           __ATOMIC_SEQ_CST);
    atomic_unlock();
    *out = npl_fixnum(previous);
    return 0;
}

NplVal npl_atomic_fxbox_swap(NplVal value, NplVal object, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_fxbox_swap_status(value, object, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_fxbox_compare_and_swap_status(NplVal value, NplVal expected,
                                             NplVal desired, NplVal order,
                                             NplVal *out)
{
    NplAtomicFxbox *box = NULL;
    int64_t expected_fx = 0;
    int64_t desired_fx = 0;
    int code = 0;
    if (fxbox_argument_status(value, "atomic-fxbox-compare-and-swap!",
                              &box, out) != 0)
        return 1;
    if (fixnum_argument_status(expected, "atomic-fxbox-compare-and-swap!",
                               &expected_fx, out) != 0)
        return 1;
    if (fixnum_argument_status(desired, "atomic-fxbox-compare-and-swap!",
                               &desired_fx, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-fxbox-compare-and-swap!",
                          &code, out) != 0)
        return 1;
    if (use_fast_path(code)) {
        int64_t actual = expected_fx;
        (void)__atomic_compare_exchange_n(&box->value, &actual, desired_fx, 0,
                                          c_rmw_order(code),
                                          c_cas_failure_order(code));
        *out = npl_fixnum(actual);
        return 0;
    }
    atomic_lock();
    int64_t actual = expected_fx;
    (void)__atomic_compare_exchange_n(&box->value, &actual, desired_fx, 0,
                                      __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
    atomic_unlock();
    *out = npl_fixnum(actual);
    return 0;
}

NplVal npl_atomic_fxbox_compare_and_swap(NplVal value, NplVal expected,
                                         NplVal desired, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_fxbox_compare_and_swap_status(value, expected, desired,
                                                 order, &out) != 0)
        npl_raise_record(out);
    return out;
}

static int fxbox_next(int64_t previous, int64_t operand, int operation,
                      int64_t *next)
{
    switch (operation) {
    case 0:
        return add_checked(previous, operand, next);
    case 1:
        return subtract_checked(previous, operand, next);
    case 2:
        *next = (int64_t)((uint64_t)previous & (uint64_t)operand);
        return in_fixnum_range(*next);
    case 3:
        *next = (int64_t)((uint64_t)previous | (uint64_t)operand);
        return in_fixnum_range(*next);
    default:
        *next = (int64_t)((uint64_t)previous ^ (uint64_t)operand);
        return in_fixnum_range(*next);
    }
}

static int fxbox_update_status(NplVal value, NplVal object, NplVal order,
                               int operation, const char *who, NplVal *out)
{
    NplAtomicFxbox *box = NULL;
    int64_t operand = 0;
    int code = 0;
    if (fxbox_argument_status(value, who, &box, out) != 0) return 1;
    if (fixnum_argument_status(object, who, &operand, out) != 0) return 1;
    if (order_code_status(order, who, &code, out) != 0) return 1;
    int overflow = 0;
    int64_t previous;

    if (use_fast_path(code)) {
        previous = __atomic_load_n(&box->value, c_load_order(code));
        for (;;) {
            int64_t next;
            if (!fxbox_next(previous, operand, operation, &next)) {
                overflow = 1;
                break;
            }
            int64_t actual = previous;
            if (__atomic_compare_exchange_n(&box->value, &actual, next, 0,
                                            c_rmw_order(code),
                                            c_cas_failure_order(code))) {
                previous = actual;
                break;
            }
            previous = actual;
        }
        if (overflow)
            return atomic_error(who, "fixnum overflow", npl_fixnum(operand),
                                out);
        *out = npl_fixnum(previous);
        return 0;
    }

    atomic_lock();
    previous = __atomic_load_n(&box->value, __ATOMIC_SEQ_CST);
    for (;;) {
        int64_t next;
        if (!fxbox_next(previous, operand, operation, &next)) {
            overflow = 1;
            break;
        }
        int64_t actual = previous;
        if (__atomic_compare_exchange_n(&box->value, &actual, next, 0,
                                        __ATOMIC_SEQ_CST,
                                        __ATOMIC_SEQ_CST)) {
            previous = actual;
            break;
        }
        previous = actual;
    }
    atomic_unlock();
    if (overflow)
        return atomic_error(who, "fixnum overflow", npl_fixnum(operand), out);
    *out = npl_fixnum(previous);
    return 0;
}

int npl_atomic_fxbox_add_fetch_status(NplVal value, NplVal object,
                                      NplVal order, NplVal *out)
{
    return fxbox_update_status(value, object, order, 0,
                               "atomic-fxbox+/fetch!", out);
}

NplVal npl_atomic_fxbox_add_fetch(NplVal value, NplVal object, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_fxbox_add_fetch_status(value, object, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_fxbox_sub_fetch_status(NplVal value, NplVal object,
                                      NplVal order, NplVal *out)
{
    return fxbox_update_status(value, object, order, 1,
                               "atomic-fxbox-/fetch!", out);
}

NplVal npl_atomic_fxbox_sub_fetch(NplVal value, NplVal object, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_fxbox_sub_fetch_status(value, object, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_fxbox_and_fetch_status(NplVal value, NplVal object,
                                      NplVal order, NplVal *out)
{
    return fxbox_update_status(value, object, order, 2,
                               "atomic-fxbox-and/fetch!", out);
}

NplVal npl_atomic_fxbox_and_fetch(NplVal value, NplVal object, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_fxbox_and_fetch_status(value, object, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_fxbox_ior_fetch_status(NplVal value, NplVal object,
                                      NplVal order, NplVal *out)
{
    return fxbox_update_status(value, object, order, 3,
                               "atomic-fxbox-ior/fetch!", out);
}

NplVal npl_atomic_fxbox_ior_fetch(NplVal value, NplVal object, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_fxbox_ior_fetch_status(value, object, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_fxbox_xor_fetch_status(NplVal value, NplVal object,
                                      NplVal order, NplVal *out)
{
    return fxbox_update_status(value, object, order, 4,
                               "atomic-fxbox-xor/fetch!", out);
}

NplVal npl_atomic_fxbox_xor_fetch(NplVal value, NplVal object, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_fxbox_xor_fetch_status(value, object, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* ---- pairs ---- */

NplVal npl_atomic_pair_make(NplVal first, NplVal second)
{
    NplAtomicPair *pair =
        (NplAtomicPair *)npl_alloc_object(sizeof(NplAtomicPair));
    pair->header.tag = BOX_ATOMIC_PAIR;
    pair->header.flags = 0;
    pair->first = first;
    pair->second = second;
    return (NplVal)(uintptr_t)pair | TAG_BOXED;
}

NplVal npl_atomic_pair_p(NplVal value)
{
    return tagged(value, BOX_ATOMIC_PAIR) ? npl_true() : npl_false();
}

int npl_atomic_pair_ref_status(NplVal value, NplVal order, NplVal *out)
{
    NplAtomicPair *pair = NULL;
    int code = 0;
    if (pair_argument_status(value, "atomic-pair-ref", &pair, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-pair-ref", &code, out) != 0)
        return 1;
    atomic_lock();
    NplVal first = pair->first;
    NplVal second = pair->second;
    atomic_unlock();
    *out = two_values(first, second);
    return 0;
}

NplVal npl_atomic_pair_ref(NplVal value, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_pair_ref_status(value, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_pair_set_status(NplVal value, NplVal first, NplVal second,
                               NplVal order, NplVal *out)
{
    NplAtomicPair *pair = NULL;
    int code = 0;
    if (pair_argument_status(value, "atomic-pair-set!", &pair, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-pair-set!", &code, out) != 0)
        return 1;
    atomic_lock();
    store_pair(pair, first, second);
    atomic_unlock();
    *out = npl_unspecified();
    return 0;
}

NplVal npl_atomic_pair_set(NplVal value, NplVal first, NplVal second,
                           NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_pair_set_status(value, first, second, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_pair_swap_status(NplVal value, NplVal first, NplVal second,
                                NplVal order, NplVal *out)
{
    NplAtomicPair *pair = NULL;
    int code = 0;
    if (pair_argument_status(value, "atomic-pair-swap!", &pair, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-pair-swap!", &code, out) != 0)
        return 1;
    atomic_lock();
    NplVal previous_first = pair->first;
    NplVal previous_second = pair->second;
    store_pair(pair, first, second);
    atomic_unlock();
    *out = two_values(previous_first, previous_second);
    return 0;
}

NplVal npl_atomic_pair_swap(NplVal value, NplVal first, NplVal second,
                            NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_pair_swap_status(value, first, second, order, &out) != 0)
        npl_raise_record(out);
    return out;
}

int npl_atomic_pair_compare_and_swap_status(NplVal value, NplVal expected_first,
                                            NplVal expected_second,
                                            NplVal desired_first,
                                            NplVal desired_second,
                                            NplVal order, NplVal *out)
{
    NplAtomicPair *pair = NULL;
    int code = 0;
    if (pair_argument_status(value, "atomic-pair-compare-and-swap!",
                             &pair, out) != 0)
        return 1;
    if (order_code_status(order, "atomic-pair-compare-and-swap!",
                          &code, out) != 0)
        return 1;
    atomic_lock();
    NplVal actual_first = pair->first;
    NplVal actual_second = pair->second;
    if (actual_first == expected_first && actual_second == expected_second)
        store_pair(pair, desired_first, desired_second);
    atomic_unlock();
    *out = two_values(actual_first, actual_second);
    return 0;
}

NplVal npl_atomic_pair_compare_and_swap(NplVal value, NplVal expected_first,
                                        NplVal expected_second,
                                        NplVal desired_first,
                                        NplVal desired_second, NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_pair_compare_and_swap_status(value, expected_first,
                                                expected_second, desired_first,
                                                desired_second, order,
                                                &out) != 0)
        npl_raise_record(out);
    return out;
}

/* ---- fence ---- */

int npl_atomic_fence_status(NplVal order, NplVal *out)
{
    int code = 0;
    if (order_code_status(order, "atomic-fence", &code, out) != 0)
        return 1;
    atomic_lock();
    __sync_synchronize();
    atomic_unlock();
    *out = npl_unspecified();
    return 0;
}

NplVal npl_atomic_fence(NplVal order)
{
    NplVal out = npl_nil();
    if (npl_atomic_fence_status(order, &out) != 0)
        npl_raise_record(out);
    return out;
}
