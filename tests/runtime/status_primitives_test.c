/*
 * status_primitives_test.c — Issue #74 verification harness.
 *
 * Verifies:
 *  1. Representative *_status primitives across data, numeric, unicode,
 *     hashtable, I/O, port, FFI, atomic, parameter, control, prompt, segment,
 *     and thread boundaries return 0 on valid input and 1 with an error object
 *     on invalid input WITHOUT longjmping, keeping GC root count, shared-lock
 *     depth, and cleanup depth strictly balanced.
 *  2. Custom port callback raising via CPS exception returns status 1 cleanly
 *     with balanced locks, roots, and cleanups.
 *  3. FFI reentrancy via npl_apply_sync_status when a Scheme/C callback raises
 *     returns status 1 cleanly with balanced locks, roots, and cleanups.
 *  4. Native thread cancellation via npl_thread_terminate_status +
 *     npl_thread_join_status leaves lock depth, cleanup depth, and root count
 *     balanced.
 *  5. Root prompt completion via npl_program_run leaves lock depth, cleanup
 *     depth, and root count balanced.
 */
#define _POSIX_C_SOURCE 200809L

#include "npl.h"
#include "thread.h"
#include "thread-sched.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef _WIN32
#include <windows.h>
#endif

static int failures = 0;

static void check(int cond, const char *label)
{
    if (!cond) {
        fprintf(stderr, "FAIL: %s\n", label);
        failures++;
    }
}

static int is_error_record(NplVal v)
{
    return npl_is_boxed(v) && npl_header(v)->tag == BOX_RECORD;
}

static void assert_balanced(int saved_roots, int saved_cleanup,
                            const char *label)
{
    int roots = npl_gc_root_count_internal();
    int cleanup = npl_cleanup_depth();
    if (roots != saved_roots) {
        fprintf(stderr, "FAIL: %s (GC roots %d != %d)\n",
                label, roots, saved_roots);
        failures++;
    }
    if (cleanup != saved_cleanup) {
        fprintf(stderr, "FAIL: %s (cleanup depth %d != %d)\n",
                label, cleanup, saved_cleanup);
        failures++;
    }
    if (npl_ctx()->shared_depth != 0) {
        fprintf(stderr, "FAIL: %s (shared_depth %d != 0)\n",
                label, npl_ctx()->shared_depth);
        failures++;
    }
}

static void test_keyword_parse_status(void)
{
    int roots = npl_gc_root_count_internal();
    int cleanup = npl_cleanup_depth();
    NplVal out = npl_unspecified();
    NplVal malformed = npl_cons(npl_fixnum(10), npl_nil());
    check(npl_keyword_parse_status(malformed, npl_nil(), &out) == 1 &&
              is_error_record(out), "keyword parser rejects malformed entries");

    NplVal entry = npl_cons(npl_fixnum(0), npl_false());
    NplVal spec = npl_cons(entry, npl_nil());
    npl_gc_root(&spec);
    NplVal args = npl_cons(npl_fixnum(42), npl_nil());
    npl_gc_root(&args);
    check(npl_keyword_parse_status(spec, args, &out) == 0 &&
              npl_cdr(npl_vector_ref(out, npl_fixnum(0))) == npl_fixnum(42),
          "keyword parser returns a present positional slot");
    npl_set_cdr(args, npl_true());
    check(npl_keyword_parse_status(spec, args, &out) == 1 &&
              is_error_record(out), "keyword parser rejects improper arguments");
    npl_set_cdr(args, args);
    check(npl_keyword_parse_status(spec, args, &out) == 1 &&
              is_error_record(out), "keyword parser rejects cyclic arguments");
    npl_gc_unroot(&args);
    npl_gc_unroot(&spec);
    assert_balanced(roots, cleanup, "keyword parser");
}

/* ---- 1. Data, numeric, string, bytevector, unicode, hashtable ---- */

static void test_data_status_primitives(void)
{
    int r0 = npl_gc_root_count_internal();
    int c0 = npl_cleanup_depth();
    NplVal out = npl_unspecified();

    /* Pair / vector / record */
    NplVal pair = npl_cons(npl_fixnum(10), npl_fixnum(20));
    npl_gc_root(&pair);
    check(npl_car_status(pair, &out) == 0 && out == npl_fixnum(10), "car ok");
    check(npl_car_status(npl_fixnum(1), &out) == 1 && is_error_record(out),
          "car err");
    check(npl_cdr_status(npl_nil(), &out) == 1 && is_error_record(out),
          "cdr err");
    check(npl_set_car_status(pair, npl_fixnum(99), &out) == 0, "set-car! ok");
    check(npl_set_car_status(npl_fixnum(0), npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "set-car! err");
    check(npl_set_cdr_status(npl_false(), npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "set-cdr! err");
    check(npl_vector_length_status(npl_fixnum(7), &out) == 1 &&
              is_error_record(out),
          "vector-length err");
    check(npl_record_ref_status(npl_fixnum(7), npl_false(), npl_fixnum(0),
                                &out) == 1 &&
              is_error_record(out),
          "record-ref err");
    check(npl_record_set_status(npl_fixnum(7), npl_false(), npl_fixnum(0),
                                npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "record-set! err");
    npl_gc_unroot(&pair);

    /* Bytevector */
    NplVal bv_args[4] = { npl_fixnum(42), npl_fixnum(42), npl_fixnum(42), npl_fixnum(42) };
    NplVal bv = npl_unspecified();
    check(npl_make_bytevector_status(4, bv_args, &bv) == 0,
          "make-bytevector ok");
    npl_gc_root(&bv);
    check(npl_bytevector_length_status(bv, &out) == 0 && out == npl_fixnum(4),
          "bv-length ok");
    check(npl_bytevector_length_status(npl_fixnum(0), &out) == 1 &&
              is_error_record(out),
          "bv-length err");
    check(npl_bytevector_ref_status(bv, npl_fixnum(1), &out) == 0 &&
              out == npl_fixnum(42),
          "bv-ref ok");
    check(npl_bytevector_ref_status(bv, npl_fixnum(9), &out) == 1 &&
              is_error_record(out),
          "bv-ref oob");
    check(npl_bytevector_set_status(bv, npl_fixnum(0), npl_fixnum(300),
                                    &out) == 1 &&
              is_error_record(out),
          "bv-set byte range err");
    npl_gc_unroot(&bv);

    /* String / unicode / symbol / keyword */
    NplVal str = npl_string_from_utf8((const uint8_t *)"hello", 5, BOX_STRING);
    npl_gc_root(&str);
    check(npl_string_length_status(str, &out) == 0 && out == npl_fixnum(5),
          "string-length ok");
    check(npl_string_length_status(npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "string-length err");
    check(npl_string_ref_status(str, npl_fixnum(99), &out) == 1 &&
              is_error_record(out),
          "string-ref oob");
    check(npl_substring_status(str, npl_fixnum(3), npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "substring inverted range");
    check(npl_char_to_integer_status(npl_fixnum(65), &out) == 1 &&
              is_error_record(out),
          "char->integer err");
    check(npl_integer_to_char_status(npl_fixnum(-1), &out) == 1 &&
              is_error_record(out),
          "integer->char err");
    check(npl_symbol_to_string_status(npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "symbol->string err");
    check(npl_keyword_to_string_status(npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "keyword->string err");
    npl_gc_unroot(&str);

    /* Numeric / complex / clock / inexact */
    check(npl_number_quotient_status(npl_fixnum(10), npl_fixnum(3), &out) == 0 &&
              out == npl_fixnum(3),
          "quotient ok");
    check(npl_number_quotient_status(npl_fixnum(10), npl_fixnum(0), &out) == 1 &&
              is_error_record(out),
          "quotient div-by-zero");
    check(npl_number_remainder_status(npl_fixnum(10), npl_fixnum(0), &out) == 1 &&
              is_error_record(out),
          "remainder div-by-zero");
    check(npl_number_div_status(npl_fixnum(1), npl_fixnum(0), &out) == 1 &&
              is_error_record(out),
          "div-by-zero");
    check(npl_complex_make_status(npl_false(), npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "complex-make err");
    check(npl_inexact_bits_status(npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "inexact-bits err");
    check(npl_current_jiffy_status(&out) == 0, "current-jiffy ok");
    check(npl_current_second_status(&out) == 0, "current-second ok");

    assert_balanced(r0, c0, "test_data_status_primitives");
}

/* ---- 2. Ports & custom port callback raising ---- */

static NplVal raising_callback(NplVal env, int64_t argc, NplVal *argv)
{
    (void)env;
    NplVal cont = argc > 0 ? argv[argc - 1] : npl_nil();
    NplVal err = npl_make_error_object_internal("error", "custom-cb",
                                                "boom from callback",
                                                npl_fixnum(74));
    npl_raise(err, cont, 0);
    return npl_unspecified();
}

static void test_port_and_custom_callback_status(void)
{
    int r0 = npl_gc_root_count_internal();
    int c0 = npl_cleanup_depth();
    NplVal out = npl_unspecified();

    /* Basic string port */
    NplVal s = npl_string_from_utf8((const uint8_t *)"A", 1, BOX_STRING);
    npl_gc_root(&s);
    NplVal port = npl_unspecified();
    check(npl_open_input_string_status(s, &port) == 0, "open-input-string ok");
    npl_gc_root(&port);
    check(npl_read_char_status(port, &out) == 0 && out == npl_char('A'),
          "read-char ok");
    check(npl_close_port_status(port, &out) == 0, "close-port ok");
    check(npl_read_char_status(port, &out) == 1 && is_error_record(out),
          "read-char closed port err");
    check(npl_open_input_string_status(npl_fixnum(5), &out) == 1 &&
              is_error_record(out),
          "open-input-string bad arg");
    npl_gc_unroot(&port);
    npl_gc_unroot(&s);

    /* Custom textual input port whose read! and get-pos callbacks raise */
    NplVal cb = npl_make_closure(raising_callback, npl_nil(), -1);
    npl_gc_root(&cb);
    NplVal cb_args[6] = { npl_false(), npl_false(), npl_false(), npl_false(), npl_false(), npl_false() };
    NplVal cbs = npl_make_vector(6, cb_args);
    npl_gc_root(&cbs);
    npl_vector_set(cbs, npl_fixnum(1), cb); /* read! */
    npl_vector_set(cbs, npl_fixnum(2), cb); /* get-position */
    NplVal custom = npl_unspecified();
    /* mode 1 = textual input (see port_custom.c: 1=in-text) */
    check(npl_make_custom_port_status(npl_fixnum(1), cbs, &custom) == 0,
          "make-custom-port ok");
    npl_gc_root(&custom);

    check(npl_read_char_status(custom, &out) == 1 && is_error_record(out),
          "custom port read! raise -> status 1");
    assert_balanced(r0 + 3, c0, "after custom port read! raise");

    check(npl_port_position_status(custom, &out) == 1 && is_error_record(out),
          "custom port get-position raise -> status 1");
    assert_balanced(r0 + 3, c0, "after custom port get-position raise");

    npl_gc_unroot(&custom);
    npl_gc_unroot(&cbs);
    npl_gc_unroot(&cb);

    /* IO primitives */
    check(npl_file_exists_status(npl_fixnum(0), &out) == 1 &&
              is_error_record(out),
          "file-exists? bad arg");
    check(npl_get_environment_variable_status(npl_fixnum(0), &out) == 1 &&
              is_error_record(out),
          "get-env bad arg");

    assert_balanced(r0, c0, "test_port_and_custom_callback_status");
}

/* ---- 3. FFI memory & reentrancy status ---- */

static void test_ffi_status_and_reentrancy(void)
{
    int r0 = npl_gc_root_count_internal();
    int c0 = npl_cleanup_depth();
    NplVal out = npl_unspecified();

    NplVal ptr = npl_unspecified();
    check(npl_ffi_alloc_status(npl_fixnum(16), npl_fixnum(8), &ptr) == 0,
          "ffi-alloc ok");
    npl_gc_root(&ptr);
    check(npl_ffi_foreign_size_status(ptr, &out) == 0 && out == npl_fixnum(16),
          "ffi-size ok");
    check(npl_ffi_pointer_set_status(ptr, npl_fixnum(0), npl_fixnum(0),
                                     npl_fixnum(123), &out) == 0,
          "ffi-set ok");
    check(npl_ffi_pointer_ref_status(ptr, npl_fixnum(0), npl_fixnum(0),
                                     &out) == 0 &&
              out == npl_fixnum(123),
          "ffi-ref ok");
    check(npl_ffi_pointer_ref_status(ptr, npl_fixnum(0), npl_fixnum(64),
                                     &out) == 1 &&
              is_error_record(out),
          "ffi-ref oob err");
    check(npl_ffi_foreign_free_status(ptr, &out) == 0, "ffi-free ok");
    check(npl_ffi_foreign_free_status(ptr, &out) == 0,
          "ffi-free idempotent on already-freed null");
    check(npl_ffi_foreign_free_status(npl_pointer((void *)(uintptr_t)0x1234), &out) == 1 &&
              is_error_record(out),
          "ffi-free non-owned pointer err");
    check(npl_ffi_pointer_ref_status(ptr, npl_fixnum(0), npl_fixnum(0), &out) == 1 &&
              is_error_record(out),
          "ffi-ref after free err");
    npl_gc_unroot(&ptr);

    /* FFI reentrancy: npl_apply_sync_status catches CPS raise without longjmp */
    NplVal cb = npl_make_closure(raising_callback, npl_nil(), -1);
    npl_gc_root(&cb);
    check(npl_apply_sync_status(cb, 0, NULL, &out) == 1 &&
              is_error_record(out),
          "npl_apply_sync_status catches raise");
    npl_gc_unroot(&cb);

    assert_balanced(r0, c0, "test_ffi_status_and_reentrancy");
}

/* ---- 4. Control, atomic, parameter, thread cancellation, root prompt ---- */

static NplVal spin_worker_thunk(NplVal env, int64_t argc, NplVal *argv)
{
    (void)env;
    (void)argc;
    (void)argv;
    for (;;) {
        npl_safepoint_poll();
#ifdef _WIN32
        Sleep(1);
#else
        const struct timespec pause = {0, 1000000};
        nanosleep(&pause, NULL);
#endif
    }
    return npl_unspecified();
}

static NplVal root_body_thunk(NplVal env, int64_t argc, NplVal *argv)
{
    (void)env;
    NplVal cont = argc > 0 ? argv[0] : npl_nil();
    NplVal result = npl_fixnum(7400);
    npl_tail_request_closure(cont, 1, &result);
    return npl_unspecified();
}

static NplVal root_halt_closure(NplVal env, int64_t argc, NplVal *argv)
{
    (void)env;
    return argc > 0 ? argv[0] : npl_unspecified();
}

static void test_control_and_thread_status(void)
{
    int r0 = npl_gc_root_count_internal();
    int c0 = npl_cleanup_depth();
    NplVal out = npl_unspecified();

    /* Atomic */
    NplVal fx = npl_unspecified();
    check(npl_atomic_fxbox_make_status(npl_fixnum(10), &fx) == 0,
          "atomic-fxbox make ok");
    npl_gc_root(&fx);
    check(npl_atomic_fxbox_make_status(npl_false(), &out) == 1 &&
              is_error_record(out),
          "atomic-fxbox make err");
    check(npl_atomic_fxbox_add_fetch_status(fx, npl_false(), npl_fixnum(5),
                                            &out) == 1 &&
              is_error_record(out),
          "atomic-fxbox add err");
    check(npl_atomic_fence_status(npl_fixnum(99), &out) == 1 &&
              is_error_record(out),
          "atomic-fence bad order");
    npl_gc_unroot(&fx);

    /* Parameter */
    NplVal p = npl_unspecified();
    check(npl_make_parameter_status(npl_nil(), npl_fixnum(1), &p) == 0,
          "make-parameter ok");
    npl_gc_root(&p);
    check(npl_parameter_ref_status(p, &out) == 0 && out == npl_fixnum(1),
          "parameter-ref ok");
    check(npl_parameter_ref_status(npl_fixnum(0), &out) == 1 &&
              is_error_record(out),
          "parameter-ref err");
    npl_gc_unroot(&p);

    /* Control / prompt / segment */
    check(npl_expect_one_status(npl_fixnum(5), &out) == 0 &&
              out == npl_fixnum(5),
          "expect-one ok");
    check(npl_handler_push_status(npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "handler-push err");
    check(npl_wind_push_status(npl_fixnum(1), npl_fixnum(2), &out) == 1 &&
              is_error_record(out),
          "wind-push err");
    check(npl_prompt_tag_status(npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "prompt-tag err");
    check(npl_segment_parent_status(npl_fixnum(1), &out) == 1 &&
              is_error_record(out),
          "segment-parent err");

    /* Native thread cancellation + status join */
    NplVal thunk = npl_make_closure(spin_worker_thunk, npl_nil(), 1);
    npl_gc_root(&thunk);
    NplVal thr = npl_unspecified();
    check(npl_thread_make_prim_status(thunk, npl_false(), &thr) == 0,
          "make-thread ok");
    npl_gc_root(&thr);
    check(npl_thread_start_status(thr, &out) == 0, "thread-start! ok");
    check(npl_thread_terminate_status(thr, &out) == 0, "thread-terminate! ok");
    check(npl_thread_join_status(thr, npl_false(), npl_false(), npl_fixnum(0),
                                 &out) == 1 &&
              !npl_is_false(npl_terminated_thread_exception_p(out)),
          "thread-join! cancelled -> status 1 terminated-thread-exception");
    npl_gc_unroot(&thr);
    npl_gc_unroot(&thunk);

    assert_balanced(r0, c0, "after native thread cancellation");

    /* Root prompt completion */
    NplVal body = npl_make_closure(root_body_thunk, npl_nil(), 1);
    NplVal halt = npl_make_closure(root_halt_closure, npl_nil(), 1);
    npl_gc_root(&body);
    npl_gc_root(&halt);
    NplVal res = npl_program_run(body, halt);
    check(res == npl_fixnum(7400), "npl_program_run root prompt completion");
    npl_gc_unroot(&halt);
    npl_gc_unroot(&body);

    assert_balanced(r0, c0, "after root prompt completion");
}

static void test_host_file_status(void)
{
    int roots = npl_gc_root_count_internal();
    int cleanup = npl_cleanup_depth();
    NplVal directory = npl_false();
    NplVal out = npl_false();

    check(npl_read_file_status(npl_fixnum(42), &out) == 1 &&
          is_error_record(out), "read-file status rejects non-path");
    if (npl_make_temporary_directory_status(&directory) != 0) {
        check(0, "make-temporary-directory returns a path");
        return;
    }
    npl_gc_root(&directory);
    check(npl_read_file_status(directory, &out) == 1 && is_error_record(out),
          "read-file status rejects a directory");
    check(npl_delete_directory_status(directory, &out) == 0,
          "delete temporary directory");
    check(npl_read_file_status(directory, &out) == 1 && is_error_record(out),
          "read-file status rejects a missing path");
    npl_gc_unroot(&directory);
    assert_balanced(roots, cleanup, "test_host_file_status");
}

int main(void)
{
    npl_runtime_init();
    npl_control_init();
    npl_io_init();
    test_data_status_primitives();
    test_keyword_parse_status();
    test_port_and_custom_callback_status();
    test_host_file_status();
    test_ffi_status_and_reentrancy();
    test_control_and_thread_status();
    if (failures == 0) {
        printf("status_primitives_test: PASS\n");
        return 0;
    }
    fprintf(stderr, "status_primitives_test: %d FAIL(s)\n", failures);
    return 1;
}
