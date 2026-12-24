#ifndef NPL_RUNTIME_H
#define NPL_RUNTIME_H

#include <stdint.h>
#include <stddef.h>
#include <stdio.h>

/* Native thread-local storage. Runtime C is C99, so use the checked
 * __thread compiler extension (Clang/GCC) rather than requiring C11
 * _Thread_local; the compiler is verified at build time. pthread keys back
 * an alternative accessor only when a target lacks a proven direct TLS path.
 * The QBE-generated executable defines the npl_stack_limit TLS slot; the
 * runtime and every native package reach that one slot through this
 * declaration, never through an independent copy. */
#include "npl-value.h"
#include "npl-gc.h"

NplVal npl_current_input_port(void);
NplVal npl_current_output_port(void);
NplVal npl_current_error_port(void);
NplVal npl_open_input_file(NplVal path);
NplVal npl_open_output_file(NplVal path);
NplVal npl_open_binary_input_file(NplVal path);
NplVal npl_open_binary_output_file(NplVal path);
NplVal npl_open_input_bytevector(NplVal bytevector);
NplVal npl_open_output_bytevector(void);
NplVal npl_get_output_bytevector(NplVal port);
NplVal npl_open_input_string(NplVal string);
NplVal npl_open_output_string(void);
NplVal npl_get_output_string(NplVal port);
NplVal npl_close_port(NplVal port);
NplVal npl_close_input_port(NplVal port);
NplVal npl_close_output_port(NplVal port);
NplVal npl_flush_output_port(NplVal port);
NplVal npl_read_char(NplVal port);
NplVal npl_peek_char(NplVal port);
NplVal npl_write_char(NplVal character, NplVal port);
NplVal npl_read_byte(NplVal port);
NplVal npl_peek_byte(NplVal port);
NplVal npl_write_byte(NplVal byte, NplVal port);
NplVal npl_read_bytevector(int64_t argc, NplVal *argv);
NplVal npl_read_bytevector_into(int64_t argc, NplVal *argv);
NplVal npl_write_bytevector(int64_t argc, NplVal *argv);
NplVal npl_eof_object(void);
NplVal npl_eof_object_p(NplVal value);
NplVal npl_input_port_p(NplVal value);
NplVal npl_output_port_p(NplVal value);
NplVal npl_port_p(NplVal value);
NplVal npl_input_port_open_p(NplVal value);
NplVal npl_output_port_open_p(NplVal value);
NplVal npl_textual_port_p(NplVal value);
NplVal npl_binary_port_p(NplVal value);
NplVal npl_display_port(NplVal value, NplVal port);
NplVal npl_write_port(NplVal value, NplVal port);
NplVal npl_write_shared_port(NplVal value, NplVal port);
NplVal npl_write_simple_port(NplVal value, NplVal port);
NplVal npl_newline_port(NplVal port);


/* Initialize the runtime (call once at startup) */
void npl_runtime_init(void);

/* Allocate a pair (cons cell) */
NplVal npl_cons(NplVal car, NplVal cdr);

/* Allocate a string */
NplVal npl_string(const char *s, uint32_t len);

/* Allocate a symbol. */
NplVal npl_symbol(const char *s, uint32_t len);

/* Allocate a float. */
NplVal npl_float(double v);
NplVal npl_inexact_p(NplVal value);
/* IEEE binary64 payload as an exact unsigned decimal integer for static data. */
NplVal npl_inexact_bits(NplVal value);
NplVal npl_inexact_parse(NplVal value);
NplVal npl_inexact_string(NplVal value);
NplVal npl_inexact_op(NplVal operation, NplVal value);
NplVal npl_inexact_binary(NplVal operation, NplVal left, NplVal right);
NplVal npl_finite_p(NplVal value);
NplVal npl_nan_p(NplVal value);
NplVal npl_infinite_p(NplVal value);
NplVal npl_inexact_eqv(NplVal left, NplVal right);
int npl_is_inexact(NplVal value);
double npl_real_double(NplVal value);
NplVal npl_real_exact(NplVal value);
NplVal npl_inexact_arithmetic(NplVal left, NplVal right, char operation);
int32_t npl_inexact_compare(NplVal left, NplVal right);
int npl_is_complex(NplVal value);
NplVal npl_complex_arithmetic(NplVal left, NplVal right, char operation);


NplVal npl_make_vector(int64_t argc, NplVal *argv);
NplVal npl_make_record(int64_t argc, NplVal *argv);
NplVal npl_record_p(NplVal value, NplVal type);
NplVal npl_record_ref(NplVal value, NplVal type, NplVal index);
NplVal npl_record_set(NplVal value, NplVal type, NplVal index, NplVal field);
NplVal npl_record_type(NplVal name, NplVal fields);
int npl_record_type_p_internal(NplVal value);
NplVal npl_record_instance_type(NplVal value);
NplVal npl_record_length(NplVal value);
NplVal npl_record_update(int64_t argc, NplVal *argv);
NplVal npl_make_hash_table(NplVal kind, NplVal equivalence, NplVal hash,
                           NplVal capacity);
NplVal npl_hash_table_p(NplVal value);
NplVal npl_hash_table_ref(NplVal table, NplVal key, NplVal missing);
NplVal npl_hash_table_set(NplVal table, NplVal key, NplVal value);
NplVal npl_hash_table_delete(NplVal table, NplVal key);
NplVal npl_hash_table_contains_p(NplVal table, NplVal key);
NplVal npl_hash_table_size(NplVal table);
NplVal npl_hash_table_keys(NplVal table);
NplVal npl_hash_table_values(NplVal table);
NplVal npl_hash_table_items(NplVal table);
NplVal npl_hash_table_clear(NplVal table);
NplVal npl_hash_table_copy(NplVal table, NplVal mutable_p);
NplVal npl_hash_table_pop(NplVal table);
NplVal npl_hash_table_info(NplVal table, NplVal which);
NplVal npl_hash_value(NplVal kind, NplVal value);
NplVal npl_same_procedure_p(NplVal a, NplVal b);
/* Value-position call of any procedure; argc excludes the continuation
 * (trampoline.c). */
NplVal npl_apply_sync(NplVal procedure, int64_t argc, NplVal *argv);
int npl_apply_status(NplVal procedure, int64_t argc, NplVal *argv, NplVal *out);
int npl_call_sync_status(NplGenericFunction function, NplVal environment, int64_t argc, NplVal *argv, NplVal *out);
int npl_apply_sync_status(NplVal procedure, int64_t argc, NplVal *argv, NplVal *out);
NplVal npl_vector_length(NplVal vector);
NplVal npl_vector_ref(NplVal vector, NplVal index);
NplVal npl_vector_set(NplVal vector, NplVal index, NplVal value);
NplVal npl_vector_p(NplVal value);
NplVal npl_list_to_vector(NplVal list);
NplVal npl_make_bytevector(int64_t argc, NplVal *argv);
NplVal npl_bytevector_length(NplVal vector);
NplVal npl_bytevector_ref(NplVal vector, NplVal index);
NplVal npl_bytevector_set(NplVal vector, NplVal index, NplVal value);
NplVal npl_bytevector_p(NplVal value);
NplVal npl_char_p(NplVal value);
NplVal npl_char_to_integer(NplVal value);
NplVal npl_integer_to_char(NplVal value);
NplVal npl_append(NplVal left, NplVal right);
NplVal npl_make_values(int64_t argc, NplVal *argv);
NplVal npl_list_to_values(NplVal list);
NplVal npl_expect_one(NplVal value);
void npl_values_dispatch(NplVal consumer, NplVal continuation, NplVal value);
NplVal npl_current_wind(void);
NplVal npl_wind_push(NplVal before, NplVal after);
NplVal npl_wind_pop(NplVal frame);
NplVal npl_wind_exit_step(void);
NplVal npl_current_handler(void);
/* Capture the invoking thread's full dynamic environment for call/cc. */
NplVal npl_capture_dynamic_context(void);
NplVal npl_handler_push(NplVal procedure);
NplVal npl_handler_push_initial(NplVal procedure);
NplVal npl_handler_pop(NplVal frame);
NplVal npl_make_parameter(NplVal converter, NplVal value);
NplVal npl_make_parameter_kind(NplVal kind, NplVal converter, NplVal value);
NplVal npl_parameter_ref(NplVal parameter);
NplVal npl_parameter_set(NplVal parameter, NplVal value);
NplVal npl_parameter_converter(NplVal parameter);
void npl_parameter_dispatch(NplVal parameter, int64_t argc, NplVal *argv);
/* parameterization objects (parameter.c). */
NplVal npl_parameter_p(NplVal value);
NplVal npl_parameterization_capture(void);
NplVal npl_parameterization_p(NplVal value);
NplVal npl_parameterization_enter(NplVal value);
NplVal npl_parameterization_leave(NplVal value);
NplVal npl_parameterization_current(void);
NplVal npl_parameterization_root(void);
NplVal npl_parameterization_cells(NplVal parameterization);
NplVal npl_parameterization_make(NplVal bindings, NplVal cells,
                                 NplVal previous, int root);
NplVal npl_parameter_cell_new(NplVal value);
NplVal npl_parameter_cell_value(NplVal cell);
void npl_parameter_cell_set(NplVal cell, NplVal value);
NplVal npl_parameter_cells_push(NplVal cells, NplVal parameter,
                                NplVal cell);
/* Inheritance snapshot for a new native/virtual thread: the current explicit
 * parameterization, or a fresh root for the thread's initial one. */
NplVal npl_parameterization_inherit(void);
/* Thread cells for the current logical thread. */
NplVal npl_thread_cell_ref(NplVal key, NplVal initial);
NplVal npl_thread_cell_install(NplVal key, NplVal cell);
NplVal npl_thread_cell_for_key(NplVal key);
NplVal npl_thread_cells_snapshot(NplVal cells);
NplVal npl_parameterization_restore_thread_cells(NplParameterization *snapshot, int save);
/* SRFI 226 thread-local component primitives. */
NplVal npl_make_thread_local(NplVal value, NplVal inheritable);
NplVal npl_thread_local_p(NplVal value);
NplVal npl_thread_local_ref(NplVal value);
NplVal npl_thread_local_set(NplVal value, NplVal object);
/* runtime prompt frames (prompt.c). */
NplVal npl_prompt_make(NplVal tag, NplVal handler);
NplVal npl_prompt_enter(NplVal tag, NplVal handler, NplVal escape, NplVal barrier);
NplVal npl_prompt_leave(NplVal value);
NplVal npl_prompt_p(NplVal value);
NplVal npl_prompt_tag(NplVal value);
NplVal npl_prompt_handler(NplVal value);
NplVal npl_prompt_escape(NplVal value);
NplVal npl_prompt_set_escape(NplVal value, NplVal escape);
NplVal npl_prompt_return(NplVal value);
NplVal npl_prompt_set_return(NplVal value, NplVal return_value);
NplVal npl_prompt_push(NplVal value);
NplVal npl_prompt_pop(NplVal value);
NplVal npl_prompt_swap_chain(NplVal chain);
NplVal npl_prompt_find(NplVal tag);
NplVal npl_prompt_current(void);
NplVal npl_prompt_list_current(void);
NplVal npl_prompt_list_from(NplVal origin);
NplVal npl_prompt_install_override(NplVal prompt, NplVal target);
/* activation-local prompt splice: while a composable invocation runs
 * the captured prefix, the delimiter frame continues into the invoking
 * continuation's prompt chain instead of the captured outer chain. */
NplVal npl_prompt_install_splice(NplVal origin, NplVal tail);
NplVal npl_prompt_remove_splice(NplVal origin);
NplVal npl_prompt_splice_next(NplVal frame);
/* Diagnostic/cleanup support: number of pending one-shot overrides. */
NplVal npl_prompt_override_total(void);
/* The most recent one-shot override for PROMPT, or #f after removing it. */
NplVal npl_prompt_take_return(NplVal prompt);
NplVal npl_prompt_origin(NplVal value);
NplVal npl_prompt_inside_p(NplVal prompt, NplVal segment, NplVal splices);
NplVal npl_prompt_set_barrier(NplVal value, NplVal flag);
NplVal npl_prompt_barrier_p(NplVal value);
NplVal npl_prompt_root_p(NplVal value);
NplVal npl_default_prompt_tag(void);
NplVal npl_default_prompt_run(NplVal body, NplVal halt);
void npl_default_prompt_mark_roots(void);
NplVal npl_default_prompt_begin(void);
NplVal npl_default_prompt_finish(NplVal value);
NplVal npl_default_prompt_finish_value(NplVal value);
/* tag the runtime default prompt with the root kind whose completion
 * protocol %root-finish must use (see prompt.c). */
void npl_default_prompt_set_root(NplVal target, uint32_t kind);
NplVal npl_prompt_root_kind(NplVal value);
/* Abort path: transfer to the prompt's captured root environment and then
 * run the default handler there. */
NplVal npl_prompt_root_abort(NplVal prompt, NplVal handler);
NplVal npl_prompt_root_finish(NplVal prompt, NplVal values);
/* Program entry wrapper installed by generated main. */
NplVal npl_program_run(NplVal body, NplVal halt);
NplVal npl_program_exit_value(void);
NplVal npl_default_prompt_current(void);
/* continuation segments (segment.c). */
NplVal npl_segment_make(NplVal closure);
/* Unconditional frame for a runtime-created transition continuation (wind
 * thunk, parameter converter, promise step): unlike npl_segment_make it does
 * not depend on an active prompt. */
NplVal npl_segment_ensure(NplVal closure);
NplVal npl_segment_p(NplVal value);
NplVal npl_segment_current(void);
NplVal npl_segment_parent(NplVal value);
NplVal npl_segment_closure(NplVal value);
NplVal npl_segment_depth(NplVal value);
/* continuation marks: annotate the frame named by continuation with
 * (key . value) using copy-on-write, then make it the current segment. A
 * non-segment continuation gets a fresh semantic frame. */
NplVal npl_segment_mark(NplVal continuation, NplVal key, NplVal value);
NplVal npl_segment_marks(NplVal value);
NplVal npl_segment_id(NplVal value);
/* Evaluator adapter: install marks on the current frame for the dynamic
 * extent of an evaluated body. begin returns the previous segment. */
NplVal npl_mark_scope_begin(NplVal key, NplVal value);
NplVal npl_mark_scope_begin_frame(NplVal key, NplVal value);
NplVal npl_mark_scope_save(void);
NplVal npl_mark_scope_push(void);
NplVal npl_mark_scope_procedure(NplVal procedure);
NplVal npl_eval_callback(NplVal procedure);
NplVal npl_segment_relay(NplVal closure, NplVal continuation);
NplVal npl_mark_scope_end(NplVal saved);
/* Effective frame for mark queries: the evaluator scope frame when one is
 * installed, else the compiler-emitted current segment. */
NplVal npl_mark_scope_current(void);
NplVal npl_graft_make(NplVal procedure, NplVal arguments,
                      NplVal prompt, NplVal target, NplVal splice);
NplVal npl_graft_p(NplVal value);
NplVal npl_graft_procedure(NplVal value);
NplVal npl_graft_arguments(NplVal value);
NplVal npl_graft_prompt(NplVal value);
NplVal npl_graft_target(NplVal value);
NplVal npl_graft_splice(NplVal value);
/* shared continuation objects (segment.c). */
NplVal npl_continuation_make(NplVal procedure, NplVal kind, NplVal origin,
                             NplVal tag, NplVal prompts, NplVal graft);
NplVal npl_continuation_p(NplVal value);
NplVal npl_continuation_kind(NplVal value);
NplVal npl_continuation_origin(NplVal value);
NplVal npl_continuation_tag(NplVal value);
NplVal npl_continuation_prompts(NplVal value);
NplVal npl_continuation_splices(NplVal value);
NplVal npl_prompt_splices_capture(void);
NplVal npl_continuation_graft(NplVal value);
NplVal npl_continuation_segment(NplVal value);
NplVal npl_parameters_enter(NplVal parameters, NplVal values, NplVal frames);
NplVal npl_parameters_leave(NplVal frames);
NplVal npl_promise_op(int64_t argc, NplVal *argv);
void npl_force(NplVal value, NplVal continuation);
void npl_raise(NplVal value, NplVal continuation, int64_t continuable);
void npl_wind_transfer(NplVal target, NplVal target_handler,
                       NplVal continuation, NplVal value);

/* Get car/cdr of a pair */
NplVal npl_car(NplVal v);
NplVal npl_cdr(NplVal v);

/* Set car/cdr of a pair */
void npl_set_car(NplVal pair, NplVal val);
void npl_set_cdr(NplVal pair, NplVal val);

/* Generic NPL call ABI used by closures and the tail trampoline. */
NplVal npl_rest_arguments(int64_t argc, NplVal *argv, int64_t fixed,
                          int64_t trailing);
NplVal npl_make_closure(NplGenericFunction function, NplVal environment,
                        int64_t arity);
NplVal npl_make_flat_closure(NplGenericFunction function, int64_t arity,
                             int64_t count, NplVal *captures);
int32_t npl_guard_integer(NplVal value);
int32_t npl_guard_bool(NplVal value);
double npl_guard_float(NplVal value);
NplVal npl_guard_pair(NplVal value);
NplVal npl_guard_closure(NplVal value);
NplVal npl_box_integer(int32_t value);
NplVal npl_box_bool(int32_t value);
NplVal npl_box_float(double value);
NplVal npl_box_identity(NplVal value);
NplVal npl_apply(NplVal closure, int64_t argc, NplVal *argv);
/* Release argument buffers of trampoline frames skipped by a longjmp. */
void npl_trampoline_release_abandoned(void);
void npl_wrong_argument_count(int64_t argc);
void npl_apply_tail(int64_t argc, NplVal *argv);
void npl_tail_request_closure(NplVal closure, int64_t argc, NplVal *argv);
NplVal npl_call_cc(NplVal procedure);
NplVal npl_fiber_run(NplVal proc);
NplVal npl_fiber_call_cc(NplVal proc);
NplVal npl_fiber_active_p(void);
NplVal npl_trampoline(NplGenericFunction function, NplVal environment,
                      int64_t argc, NplVal *argv);
void npl_tail_request(NplGenericFunction function, NplVal environment,
                      int64_t argc, NplVal *argv);
/* Value-position call of a registered function; argc excludes the
 * continuation, which the call supplies (trampoline.c). */
NplVal npl_call_sync(NplGenericFunction function, NplVal environment,
                     int64_t argc, NplVal *argv);
/* Direct entries of compiled functions run their CPS entry through
 * npl_direct_fallback below this stack address (stack.c). This is a native
 * TLS slot: generated code loads it with QBE `thread $npl_stack_limit`, so
 * each OS thread has its own C-stack window. The executable owns the slot. */
extern NPL_TLS uintptr_t npl_stack_limit;
void npl_stack_init_internal(uintptr_t base);
/* An exact integer from base-10^9 limbs, least significant first; a
 * fixnum when it fits (numeric.c; number_read.c builds integers with it). */
NplVal npl_box_integer_limbs_internal(int32_t sign, const uint32_t *limbs,
                                      uint32_t count);
/* The direct entry of a closure called with argc arguments (the
 * continuation included), or 0 (value.c). */
NplVal npl_closure_direct(NplVal value, int64_t argc);
NplVal npl_closure_set_name(NplVal value, NplVal name);
/* Mark an evaluator constant immutable, deeply (value.c). */
NplVal npl_freeze_literal(NplVal value);
NplVal npl_direct_fallback(NplGenericFunction function, NplVal environment,
                           int64_t argc, NplVal *argv);
/* The same for a variadic function: argv holds the fixed arguments and then
 * the rest list, which is spread for the CPS entry. */
NplVal npl_direct_fallback_rest(NplGenericFunction function,
                                NplVal environment, int64_t fixed,
                                NplVal *argv);
NplVal npl_raise_direct(NplVal object);
/* Always 0. Compiled direct entries with a self jump combine each parameter
 * with it, so QBE does not keep the loop variables in the argument
 * registers (backend/program.scm emit-direct-function). */
extern uintptr_t npl_opaque_zero;
/* World-stop flag read by generated safepoint polls (program.scm). The
 * executable owns the slot; the coordinator sets it when a collection asks
 * every mutator to publish its context and park. */
/* C accesses use __atomic_load_n/__atomic_store_n. Generated QBE polls read
 * this naturally aligned word directly; target word loads/stores are
 * single-copy atomic, preserving the one-load common poll path. */
extern uintptr_t npl_gc_stop_requested;

extern NPL_TLS uintptr_t npl_exec_ctx;

#if defined(_WIN32)
void npl_win_register_slots(uintptr_t *gc_stop_ptr,
                            uintptr_t (*get_stack_limit)(void),
                            void (*set_stack_limit)(uintptr_t));
void npl_win_register_exec_ctx(void (*set_exec_ctx)(uintptr_t));
#endif

#if defined(_WIN32) && defined(NPL_RUNTIME_SHARED_DLL)
uintptr_t npl_win_get_stack_limit(void);
void npl_win_set_stack_limit(uintptr_t value);
void npl_win_set_exec_ctx(uintptr_t value);
uintptr_t *npl_win_gc_stop_ptr(void);
#define NPL_STACK_LIMIT_GET() npl_win_get_stack_limit()
#define NPL_STACK_LIMIT_SET(v) npl_win_set_stack_limit((v))
#define NPL_EXEC_CTX_SET(v) npl_win_set_exec_ctx((v))
#define NPL_GC_STOP_PTR() npl_win_gc_stop_ptr()
#else
#define NPL_STACK_LIMIT_GET() (npl_stack_limit)
#define NPL_STACK_LIMIT_SET(v) (npl_stack_limit = (v))
#define NPL_EXEC_CTX_SET(v) (npl_exec_ctx = (v))
#define NPL_GC_STOP_PTR() (&npl_gc_stop_requested)
#endif


/* Display a value and return the unspecified value. */
NplVal npl_display(NplVal v);

/* Print a single newline and return the unspecified value. */
NplVal npl_newline(void);

/* ---- Exact integer substrate (decimal conversion; no public tower policy) ---- */
NplVal npl_integer_from_string(NplVal v);
NplVal npl_integer_string_p(NplVal v);
/* Exact integer/rational conversion; invalid syntax returns #f. */
NplVal npl_number_from_string(NplVal v);
NplVal npl_number_from_string_radix(NplVal v, NplVal radix);
/* Canonical rectangular constructor: exact-zero imaginary parts demote. */
NplVal npl_complex_make(NplVal real, NplVal imag);
NplVal npl_complex_p(NplVal value);
NplVal npl_complex_real(NplVal value);
NplVal npl_complex_imag(NplVal value);
NplVal npl_exact_to_inexact(NplVal v);
NplVal npl_inexact_to_exact(NplVal v);
NplVal npl_integer_p(NplVal v);
NplVal npl_string_p(NplVal v);
NplVal npl_number_to_string(NplVal v);
NplVal npl_number_to_string_radix(NplVal v, NplVal radix);
NplVal npl_number_add(NplVal left, NplVal right);
NplVal npl_number_sub(NplVal left, NplVal right);
NplVal npl_number_mul(NplVal left, NplVal right);
NplVal npl_number_div(NplVal left, NplVal right);
NplVal npl_rational_make(NplVal numerator, NplVal denominator);
NplVal npl_rational_numerator(NplVal value);
NplVal npl_rational_denominator(NplVal value);
NplVal npl_number_quotient(NplVal left, NplVal right);
NplVal npl_number_remainder(NplVal left, NplVal right);
NplVal npl_number_gcd(NplVal left, NplVal right);
int32_t npl_number_compare(NplVal left, NplVal right);
NplVal npl_number_zero_p(NplVal value);
NplVal npl_number_p(NplVal v);
NplVal npl_eqv(NplVal left, NplVal right);

/* ---- String & symbol builtins ---- */
NplVal npl_string_append(NplVal a, NplVal b);
NplVal npl_string_append_n(int64_t argc, NplVal *argv);
int64_t npl_string_length(NplVal s);
NplVal npl_string_ref(NplVal s, NplVal i);   /* fixnum byte (stage0, string-byte-ref) */
NplVal npl_string_char_ref(NplVal s, NplVal i); /* R7RS string-ref: a char */
NplVal npl_make_string(NplVal count, NplVal fill);
NplVal npl_string_set(NplVal s, NplVal index, NplVal character);
NplVal npl_string_fill_range(NplVal s, NplVal character, NplVal start,
                             NplVal end);
int npl_string_equal(NplVal a, NplVal b);    /* raw 0/1 */

NplVal npl_symbol_to_string(NplVal s);
NplVal npl_symbol_predicate(NplVal s);
NplVal npl_procedure_p(NplVal value);
/* Symbols are interned (runtime/symbol.c): equal names are eq?. */
NplVal npl_string_to_symbol(NplVal string);
NplVal npl_intern_static_symbol(NplVal symbol);
/* SRFI 88 keyword objects are interned separately from symbols. */
NplVal npl_keyword(const char *s, uint32_t len);
NplVal npl_string_to_keyword(NplVal string);
NplVal npl_keyword_to_string(NplVal keyword);
NplVal npl_keyword_predicate(NplVal value);
NplVal npl_keyword_parse(NplVal spec, NplVal args);
NplVal npl_keyword_missing(NplVal key, NplVal named);
NplVal npl_intern_static_keyword(NplVal keyword);
void npl_keyword_mark_roots(void);
NplVal npl_substring(NplVal s, NplVal i, NplVal j); /* bytes [i,j) as new box */
NplVal npl_int_to_string_char(NplVal code);         /* 1-byte string */

/* ---- bootstrap I/O & control ---- */
void npl_store_args(int argc, char **argv);   /* called from emitted $main */
NplVal npl_program_arguments(void);           /* list of arg strings, argv[1..] */
NplVal npl_command_line(void);                /* R7RS: command name + arguments */
NplVal npl_set_command_line(NplVal arguments);
NplVal npl_read_file(NplVal path);            /* whole file as string; raises on error */
int npl_read_file_status(NplVal path, NplVal *out);
NplVal npl_process_run(NplVal arguments, NplVal output_path);
/* Wall-clock deadline for spawned programs: exported to the child as
 * NPL_TEST_DEADLINE_SECONDS and armed by the child's runtime init. */
void npl_process_set_child_deadline(int seconds);
/* Arm the deadline the environment asks for, if any. Called once at runtime
 * init. See runtime/test-deadline.c. */
void npl_test_arm_deadline(void);
NplVal npl_process_set_deadline_prim(NplVal seconds);
NplVal npl_process_run_full(NplVal arguments, NplVal input_path,
                           NplVal output_path, NplVal error_path);
NplVal npl_process_run_measured(NplVal arguments, NplVal input, NplVal output,
                                NplVal error, NplVal timeout);
NplVal npl_get_environment_variable(NplVal name);
NplVal npl_get_environment_variables(void);
NplVal npl_set_environment_variable(NplVal name, NplVal value);
NplVal npl_delete_environment_variable(NplVal name);
NplVal npl_file_exists(NplVal path);
NplVal npl_delete_file(NplVal path);
NplVal npl_ensure_directory(NplVal path);
NplVal npl_atomic_rename_file(NplVal src, NplVal dst);
NplVal npl_open_exclusive_temp_file(NplVal prefix);
NplVal npl_make_temporary_directory(void);
int npl_make_temporary_directory_status(NplVal *out);
NplVal npl_delete_directory(NplVal path);
NplVal npl_executable_path(void);
NplVal npl_try_open_file(NplVal path, NplVal kind); /* port or #f */
NplVal npl_port_parameter(NplVal kind); /* current-*-port parameter */
NplVal npl_port_fileno(NplVal port);
NplVal npl_port_reader_state(NplVal port);
NplVal npl_port_reader_state_set(NplVal port, NplVal state);
NplVal npl_port_reader_state_init(NplVal port, NplVal fresh);
NplVal npl_port_from_fd(int fd, int input, int output, int textual);
NplVal npl_port_ready_p(NplVal port);     /* char-ready? (a whole character) */
NplVal npl_make_custom_port(NplVal mode_val, NplVal callbacks);
NplVal npl_port_has_position_p(NplVal value);
NplVal npl_port_position(NplVal value);
NplVal npl_port_has_set_position_p(NplVal value);
NplVal npl_set_port_position(NplVal value, NplVal pos_val);
NplVal npl_byte_ready_p(NplVal port);     /* u8-ready? */
NplVal npl_jiffies_per_second(void);
NplVal npl_current_jiffy(void);
NplVal npl_current_second(void);

void npl_exit(NplVal code);                   /* R7RS exit status mapping */
void npl_profile_flush_on_exit(void);
NplVal npl_profile_start(NplVal interpreted);
NplVal npl_profile_register(NplVal path, NplVal hash, NplVal kind,
                            NplVal line, NplVal column, NplVal arm_count);
NplVal npl_profile_hit(NplVal handle);
NplVal npl_profile_test(NplVal handle, NplVal value);
NplVal npl_profile_arm(NplVal handle, NplVal arm);
NplVal npl_profile_choice(NplVal handle, NplVal yes, NplVal no, NplVal value);

/* bootstrap lexer hooks — all take TAGGED values */
NplVal npl_lex_class_w(NplVal cT, NplVal wantT);     /* PROPER bool */
NplVal npl_lex_scan_sym_end(NplVal sT, NplVal jT);   /* tagged index */
NplVal npl_tagged_num_to_string(NplVal v);           /* decimal of tagged bits */
NplVal npl_lex_number(NplVal sT, NplVal iT, NplVal jT);

/* Convert fixnum to string (for printing) */
char *npl_fixnum_to_string(int64_t v);

/* Internal module interfaces. */
void *npl_alloc_object(size_t size);
/* Same allocation without clearing the payload. Only for a constructor that
 * writes every field of the object it is building. */
void *npl_alloc_object_uninit(size_t size);
void npl_gc_collect_minor_internal(void);
int npl_gc_minor_due_internal(void);
void npl_runtime_oom_internal(void);
void npl_gc_mark_candidate_internal(NplVal value);
uintptr_t npl_gc_swap_stack_bottom(uintptr_t stack_bottom);
uintptr_t npl_gc_stack_bottom_internal(void);
uintptr_t npl_gc_stack_high_internal(void);
NplVal npl_box_bytes_internal(const char *bytes, uint32_t len,
                              uint32_t box_tag);
const NplString *npl_require_bytes_internal(NplVal value, const char *who);
char *npl_c_string_internal(const NplString *string);
/* Strings (string.c). */
NplVal npl_string_from_chars_internal(const uint32_t *chars, uint32_t length,
                                      uint32_t tag);
NplVal npl_string_from_utf8(const uint8_t *bytes, size_t length, uint32_t tag);
const char *npl_string_utf8(const NplString *string, size_t *length,
                            int *owned);
uint32_t npl_string_char_count_internal(const NplString *string);
uint32_t npl_string_char_at_internal(const NplString *string, uint32_t index);
void npl_string_store_internal(NplString *string, uint32_t index,
                               uint32_t code);
uint64_t npl_string_hash_internal(const NplString *string);
int npl_string_same_chars_internal(const NplString *a, const NplString *b);
NplVal npl_string_owned_buffer_internal(const NplString *string);
int npl_string_scalar_value_internal(uint32_t code);
uint32_t npl_utf8_decode_internal(const uint8_t *bytes, size_t length,
                                  size_t *index);
int npl_utf8_sequence_length_internal(uint8_t lead);
size_t npl_utf8_encode_internal(uint32_t code, uint8_t *out);
NplVal npl_string_to_utf8(NplVal string, NplVal start, NplVal end);
/* (scheme char) table lookups (unicode.c). */
NplVal npl_char_property(NplVal character, NplVal kind);
NplVal npl_char_digit_value(NplVal character);
NplVal npl_char_case(NplVal character, NplVal kind);
NplVal npl_char_full_case(NplVal character, NplVal kind);
NplVal npl_string_full_case(NplVal string, NplVal kind);
NplVal npl_little_endian_p(void);
void npl_raise_record(NplVal object);
NplVal npl_make_error_object_internal(const char *kind, const char *who,
                                      const char *message, NplVal irritant);
NplVal npl_make_posix_error_object_internal(const char *who, int code,
                                            NplVal irritant);
/* Status-code primitive error propagation (Issue #41): return 0 on success
 * with result in *out, or non-zero on error with the R7RS error record in *out
 * without longjmping. */
int npl_car_status(NplVal v, NplVal *out);
int npl_cdr_status(NplVal v, NplVal *out);
int npl_vector_length_status(NplVal value, NplVal *out);
int npl_vector_ref_status(NplVal value, NplVal index, NplVal *out);
int npl_vector_set_status(NplVal value, NplVal index, NplVal element,
                          NplVal *out);
int npl_record_ref_status(NplVal value, NplVal type, NplVal index, NplVal *out);
int npl_record_set_status(NplVal value, NplVal type, NplVal index, NplVal field,
                          NplVal *out);
int npl_record_length_status(NplVal value, NplVal *out);
int npl_record_update_status(int64_t argc, NplVal *argv, NplVal *out);
int npl_list_to_vector_status(NplVal list, NplVal *out);
int npl_char_to_integer_status(NplVal value, NplVal *out);
int npl_integer_to_char_status(NplVal value, NplVal *out);
int npl_append_status(NplVal left, NplVal right, NplVal *out);
int npl_rest_arguments_status(int64_t argc, NplVal *argv, int64_t fixed,
                              int64_t trailing, NplVal *out);
int npl_set_car_status(NplVal pair, NplVal val, NplVal *out);
int npl_set_cdr_status(NplVal pair, NplVal val, NplVal *out);
int npl_require_bytes_status_internal(NplVal v, const char *who,
                                      const NplString **out_str,
                                      NplVal *err_out);
int npl_string_append_status(NplVal a, NplVal b, NplVal *out);
int npl_string_append_n_status(int64_t argc, NplVal *argv, NplVal *out);
int npl_string_length_status(NplVal s, NplVal *out);
int npl_string_ref_status(NplVal s, NplVal i, NplVal *out);
int npl_make_string_status(NplVal count, NplVal fill, NplVal *out);
int npl_string_fill_range_status(NplVal value, NplVal character, NplVal start,
                                 NplVal end, NplVal *out);
int npl_string_set_status(NplVal value, NplVal index, NplVal character,
                          NplVal *out);
int npl_string_char_ref_status(NplVal s, NplVal i, NplVal *out);
int npl_string_equal_status(NplVal a, NplVal b, NplVal *out);
int npl_symbol_to_string_status(NplVal s, NplVal *out);
int npl_keyword_to_string_status(NplVal keyword, NplVal *out);
int npl_substring_status(NplVal s, NplVal i, NplVal j, NplVal *out);
int npl_int_to_string_char_status(NplVal code, NplVal *out);
int npl_string_to_utf8_status(NplVal value, NplVal start, NplVal end,
                              NplVal *out);
int npl_utf8_to_string_status(NplVal value, NplVal start, NplVal end,
                              NplVal *out);
int npl_string_to_symbol_status(NplVal string, NplVal *out);
int npl_string_to_keyword_status(NplVal string, NplVal *out);
int npl_make_bytevector_status(int64_t argc, NplVal *argv, NplVal *out);
int npl_bytevector_length_status(NplVal value, NplVal *out);
int npl_bytevector_ref_status(NplVal value, NplVal index, NplVal *out);
int npl_bytevector_set_status(NplVal value, NplVal index, NplVal element,
                              NplVal *out);
int npl_char_property_status(NplVal character, NplVal kind, NplVal *out);
int npl_char_digit_value_status(NplVal character, NplVal *out);
int npl_char_case_status(NplVal character, NplVal kind, NplVal *out);
int npl_char_full_case_status(NplVal character, NplVal kind, NplVal *out);
int npl_string_full_case_status(NplVal string, NplVal kind, NplVal *out);
int npl_keyword_parse_status(NplVal spec, NplVal args, NplVal *out);
int npl_keyword_missing_status(NplVal key, NplVal named, NplVal *out);
int npl_complex_make_status(NplVal real, NplVal imag, NplVal *out);
int npl_current_jiffy_status(NplVal *out);
int npl_current_second_status(NplVal *out);
int npl_inexact_bits_status(NplVal value, NplVal *out);
int npl_integer_from_string_status(NplVal value, NplVal *out);
int npl_exact_to_inexact_status(NplVal value, NplVal *out);
int npl_inexact_to_exact_status(NplVal value, NplVal *out);
int npl_rational_numerator_status(NplVal value, NplVal *out);
int npl_rational_denominator_status(NplVal value, NplVal *out);
int npl_rational_make_status(NplVal numerator, NplVal denominator, NplVal *out);
int npl_number_add_status(NplVal left, NplVal right, NplVal *out);
int npl_number_sub_status(NplVal left, NplVal right, NplVal *out);
int npl_number_mul_status(NplVal left, NplVal right, NplVal *out);
int npl_number_div_status(NplVal left, NplVal right, NplVal *out);
int npl_number_compare_status(NplVal left, NplVal right, NplVal *out);
int npl_number_quotient_status(NplVal left, NplVal right, NplVal *out);
int npl_number_remainder_status(NplVal left, NplVal right, NplVal *out);
int npl_number_gcd_status(NplVal left, NplVal right, NplVal *out);
int npl_number_to_string_radix_status(NplVal value, NplVal radix, NplVal *out);
int npl_hash_value_status(NplVal kind, NplVal value, NplVal *out);
int npl_make_hash_table_status(NplVal kind, NplVal equivalence, NplVal hash,
                               NplVal capacity, NplVal *out);
int npl_hash_table_ref_status(NplVal value, NplVal key, NplVal missing,
                              NplVal *out);
int npl_hash_table_set_status(NplVal value, NplVal key, NplVal element,
                              NplVal *out);
int npl_hash_table_delete_status(NplVal value, NplVal key, NplVal *out);
int npl_hash_table_contains_p_status(NplVal value, NplVal key, NplVal *out);
int npl_hash_table_size_status(NplVal value, NplVal *out);
int npl_hash_table_keys_status(NplVal value, NplVal *out);
int npl_hash_table_values_status(NplVal value, NplVal *out);
int npl_hash_table_items_status(NplVal value, NplVal *out);
int npl_hash_table_clear_status(NplVal value, NplVal *out);
int npl_hash_table_copy_status(NplVal value, NplVal mutable_p, NplVal *out);
int npl_hash_table_pop_status(NplVal value, NplVal *out);
int npl_hash_table_info_status(NplVal value, NplVal which, NplVal *out);
/* SRFI 230 (atomic.c). Orders are 0=relaxed, 1=acquire, 2=release,
 * 3=acquire-release, 4=sequentially-consistent; the NPL wrapper validates
 * and maps the public symbols. Nevertheless every entry validates its order
 * before taking the atomic-domain lock. CAS returns the observed old value
 * (or pair) on success and failure. */
NplVal npl_atomic_flag_make(void);
NplVal npl_atomic_flag_p(NplVal value);
NplVal npl_atomic_flag_test_and_set(NplVal value, NplVal order);
NplVal npl_atomic_flag_clear(NplVal value, NplVal order);
NplVal npl_atomic_box_make(NplVal value);
NplVal npl_atomic_box_p(NplVal value);
NplVal npl_atomic_box_ref(NplVal value, NplVal order);
NplVal npl_atomic_box_set(NplVal value, NplVal object, NplVal order);
NplVal npl_atomic_box_swap(NplVal value, NplVal object, NplVal order);
NplVal npl_atomic_box_compare_and_swap(NplVal value, NplVal expected,
                                       NplVal desired, NplVal order);
NplVal npl_atomic_fxbox_make(NplVal value);
NplVal npl_atomic_fxbox_p(NplVal value);
NplVal npl_atomic_fxbox_ref(NplVal value, NplVal order);
NplVal npl_atomic_fxbox_set(NplVal value, NplVal object, NplVal order);
NplVal npl_atomic_fxbox_swap(NplVal value, NplVal object, NplVal order);
NplVal npl_atomic_fxbox_compare_and_swap(NplVal value, NplVal expected,
                                         NplVal desired, NplVal order);
NplVal npl_atomic_fxbox_add_fetch(NplVal value, NplVal object, NplVal order);
NplVal npl_atomic_fxbox_sub_fetch(NplVal value, NplVal object, NplVal order);
NplVal npl_atomic_fxbox_and_fetch(NplVal value, NplVal object, NplVal order);
NplVal npl_atomic_fxbox_ior_fetch(NplVal value, NplVal object, NplVal order);
NplVal npl_atomic_fxbox_xor_fetch(NplVal value, NplVal object, NplVal order);
NplVal npl_atomic_pair_make(NplVal first, NplVal second);
NplVal npl_atomic_pair_p(NplVal value);
NplVal npl_atomic_pair_ref(NplVal value, NplVal order);
NplVal npl_atomic_pair_set(NplVal value, NplVal first, NplVal second,
                           NplVal order);
NplVal npl_atomic_pair_swap(NplVal value, NplVal first, NplVal second,
                            NplVal order);
NplVal npl_atomic_pair_compare_and_swap(NplVal value, NplVal expected_first,
                                        NplVal expected_second,
                                        NplVal desired_first,
                                        NplVal desired_second, NplVal order);
NplVal npl_atomic_fence(NplVal order);
NplVal npl_platform_feature(NplVal name);
NplVal npl_platform_features(void);
NplVal npl_platform_triple(void);
NplVal npl_symbol_fold_internal(NplVal symbol);
NplVal npl_utf8_to_string(NplVal bytevector, NplVal start, NplVal end);
void npl_control_init(void);
/* Longjmp-safe C scratch buffers (thread.c): push a free callback that runs
 * if a cancellation / primitive error unwinds past the frame. Pop on normal
 * completion; npl_shared_release_all runs any remaining frames. */
void npl_cleanup_push(void (*function)(void *), void *argument);
void npl_cleanup_pop(void);
int npl_cleanup_depth(void);
void npl_cleanup_release_to(int depth);
void npl_cleanup_release_all(void);
/* Shared dynamic-state helpers (control.c, dynamic-context.c). */
NplWindFrame *require_wind_frame(NplVal value, const char *who);
NplParameter *require_parameter(NplVal value, const char *who);
/* order-preserving parameter-chain clone for a new virtual thread, and
 * ownership re-stamping when it migrates to a different carrier. The owner
 * identity must be per-LOGICAL-thread, not the carrier's context id: two
 * virtual threads on one carrier otherwise share an owner and break COW. */
NplVal npl_clone_parameter_bindings(NplVal chain);
uintptr_t npl_binding_owner(void);
void npl_parameter_extents_prune(NplHeader *header);
/* heap-rooted suspended scheduler tokens (virtual-thread.c). */
void npl_virtual_thread_mark_roots(void);
/* Startup rooting handshake (thread-start-root.c). */
void npl_pending_thread_mark_roots(void);
void npl_pending_thread_add(NplVal value);
void npl_pending_thread_remove(NplVal value);
/* control-transfer intrinsics emitted by the backend in tail position.
 * They store the raw CPS continuation and return WITHOUT a tail request, so
 * the trampoline breaks and the carrier loop regains control. Await also
 * submits the work thunk to the helper-worker pool. */
void npl_vthread_park(NplVal continuation);
void npl_vthread_await(NplVal work, NplVal continuation);
/* Parameter object application in CPS (control.c, trampoline.c). */
void npl_parameter_dispatch(NplVal parameter, int64_t argc, NplVal *argv);
void npl_control_mark_roots(void);
int npl_gc_root_count_internal(void);
void npl_gc_restore_root_count_internal(int count);
void npl_gc_prepare_exact_root_slots_internal(void);
const uintptr_t *npl_gc_exact_root_slots_from_internal(uintptr_t address, size_t *count);
void npl_gc_exempt_range_internal(uintptr_t low, uintptr_t high, int root_watermark);
int npl_gc_exempt_count_internal(void);
const uintptr_t *npl_gc_exempt_ranges_from_internal(uintptr_t address, size_t *pair_count);
/* Catchable primitive errors (error.c, trampoline.c). */
int npl_raise_from_primitive(NplVal object);
/* C pointers (ffi.c, docs/ffi.md): boxed addresses compared by address. */
NplVal npl_pointer(void *address);
int npl_is_pointer(NplVal value);
void *npl_pointer_address(NplVal value, const char *who);
NplVal npl_pointer_p(NplVal value);
NplVal npl_pointer_null_p(NplVal value);
NplVal npl_null_pointer(void);
NplVal npl_pointer_to_integer(NplVal value);
NplVal npl_ffi_load_library(NplVal path);
NplVal npl_ffi_procedure(NplVal symbol, NplVal count);

/* C type conversions for stubs generated by nplc --emit=c-stubs
 * (define-c-function; src/compiler/backend/c-stubs.scm writes the calls).
 * who names the NPL procedure in error objects; ctype names the C type. */
int64_t npl_ffi_to_int64(NplVal value, int64_t minimum, int64_t maximum,
                         const char *ctype, const char *who);
uint64_t npl_ffi_to_uint64(NplVal value, uint64_t maximum, const char *ctype,
                           const char *who);
double npl_ffi_to_double(NplVal value, const char *who);
int npl_ffi_to_bool(NplVal value);
void *npl_ffi_to_pointer(NplVal value, const char *who);
void npl_ffi_check_string(NplVal value, const char *who);
char *npl_ffi_copy_string(NplVal value);
void npl_ffi_free(void *memory);

/* Explicit C memory (ffi-memory.c). */
NplVal npl_ffi_alloc(NplVal size, NplVal alignment);
NplVal npl_ffi_foreign_free(NplVal pointer);
NplVal npl_ffi_foreign_size(NplVal pointer);
NplVal npl_ffi_foreign_copy(NplVal pointer, NplVal size, NplVal alignment);
NplVal npl_ffi_pointer_add(NplVal pointer, NplVal offset);
NplVal npl_ffi_pointer_offset(NplVal pointer);
NplVal npl_ffi_type_size(NplVal code);
NplVal npl_ffi_pointer_ref(NplVal pointer, NplVal code, NplVal offset);
NplVal npl_ffi_pointer_set(NplVal pointer, NplVal code, NplVal offset,
                           NplVal value);
/* A (npl ffi) c-struct view is a record (type pointer descriptor). */
void *npl_ffi_struct_pointer(NplVal value, const char *expected,
                             const char *who);
NplVal npl_ffi_from_int64(int64_t value);
NplVal npl_ffi_from_uint64(uint64_t value);
NplVal npl_ffi_from_double(double value);
NplVal npl_ffi_from_bool(int value);
NplVal npl_ffi_from_string(const char *text);
NplVal npl_ffi_from_pointer(void *address);
NplVal npl_ffi_unspecified(void);
NplVal npl_ffi_values(int64_t count, NplVal *values);

void npl_primitive_error(const char *who, const char *message,
                         NplVal irritant);
void npl_report_error_object(NplVal object);
void npl_debug_register_descriptors(const void *descs_ptr, int64_t count);
void npl_debug_capture_backtrace(void);
void npl_debug_print_backtrace(FILE *out);
NplVal npl_debug_backtrace(void);
int npl_qbe_compile_ssa_file(const char *ssa_path, const char *asm_path);
NplVal npl_qbe_compile_ssa(NplVal ssa_val, NplVal asm_val);
void npl_primitive_file_error(const char *who, const char *message,
                              NplVal irritant);
/* kind "posix" with the symbolic errno name as the first irritant. */
void npl_primitive_posix_error(const char *who, int code, NplVal irritant);
void npl_symbol_mark_roots(void);
void npl_symbol_mark_minor_roots(void);
void npl_io_init(void);
uint64_t npl_cont_capture_epoch(void);
void npl_bump_cont_capture_epoch(void);
NplVal npl_orgasm_bump_prim_epoch(void);
NplVal npl_orgasm_make_closure(NplVal chunk, NplVal env, NplVal unbound);
int npl_orgasm_make_closure_status(NplVal chunk, NplVal env, NplVal unbound, NplVal *out);



/* I/O poller & process/filesystem status primitives (io-poller.c, io.c). */
int npl_io_require_events_status(NplVal value, const char *who,
                                 int *events_out, NplVal *err_out);
int npl_io_require_timeout_status(NplVal value, const char *who,
                                  int *timeout_out, NplVal *err_out);
int npl_io_arm_wait_status(NplVal fd_val, NplVal events_val,
                           NplVal timeout_val, NplVal *out);
int npl_io_wait_native_prim_status(NplVal fd_val, NplVal events_val,
                                   NplVal timeout_val, NplVal *out);
int npl_process_set_deadline_prim_status(NplVal seconds, NplVal *out);
int npl_process_run_status(NplVal arguments, NplVal output, NplVal *out);
int npl_process_run_full_status(NplVal arguments, NplVal input, NplVal output,
                                NplVal error, NplVal *out);
int npl_process_run_measured_status(NplVal arguments, NplVal input, NplVal output,
                                    NplVal error, NplVal timeout, NplVal *out);
int npl_get_environment_variable_status(NplVal name_value, NplVal *out);
int npl_set_environment_variable_status(NplVal name_value, NplVal value_value,
                                        NplVal *out);
int npl_delete_environment_variable_status(NplVal name_value, NplVal *out);
int npl_file_exists_status(NplVal path_value, NplVal *out);
int npl_delete_file_status(NplVal path_value, NplVal *out);
int npl_delete_directory_status(NplVal path_value, NplVal *out);
int npl_ensure_directory_status(NplVal path_value, NplVal *out);
int npl_atomic_rename_file_status(NplVal src_value, NplVal dst_value, NplVal *out);

/* Port & custom port status primitives (port.c, port_custom.c). */
int npl_try_open_file_status(NplVal path, NplVal kind, NplVal *out);
int npl_port_reader_state_set_status(NplVal value, NplVal state, NplVal *out);
int npl_port_reader_state_init_status(NplVal value, NplVal fresh, NplVal *out);
int npl_port_from_fd_status(int fd, int input, int output, int textual,
                            NplVal *out);
int npl_port_parameter_status(NplVal kind, NplVal *out);
int npl_open_input_bytevector_status(NplVal value, NplVal *out);
int npl_get_output_bytevector_status(NplVal value, NplVal *out);
int npl_open_input_string_status(NplVal value, NplVal *out);
int npl_get_output_string_status(NplVal value, NplVal *out);
int npl_close_input_port_status(NplVal port, NplVal *out);
int npl_close_output_port_status(NplVal port, NplVal *out);
int npl_close_port_status(NplVal value, NplVal *out);
int npl_flush_output_port_status(NplVal value, NplVal *out);
NplVal npl_port_mid_line_p(NplVal value);
int npl_read_char_status(NplVal value, NplVal *out);
int npl_peek_char_status(NplVal value, NplVal *out);
int npl_write_char_status(NplVal character, NplVal value, NplVal *out);
int npl_read_byte_status(NplVal value, NplVal *out);
int npl_peek_byte_status(NplVal value, NplVal *out);
int npl_write_byte_status(NplVal byte, NplVal value, NplVal *out);
int npl_read_bytevector_status(int64_t argc, NplVal *argv, NplVal *out);
int npl_read_bytevector_into_status(int64_t argc, NplVal *argv, NplVal *out);
int npl_write_bytevector_status(int64_t argc, NplVal *argv, NplVal *out);
int npl_make_custom_port_status(NplVal mode_val, NplVal callbacks, NplVal *out);
int npl_port_has_position_p_status(NplVal value, NplVal *out);
int npl_port_position_status(NplVal value, NplVal *out);
int npl_port_has_set_position_p_status(NplVal value, NplVal *out);
int npl_set_port_position_status(NplVal value, NplVal pos_val, NplVal *out);

/* FFI & explicit C memory status primitives (ffi.c, ffi-memory.c). */
int npl_pointer_address_status(NplVal value, const char *who,
                               void **address_out, NplVal *err_out);
int npl_pointer_null_p_status(NplVal value, NplVal *out);
int npl_pointer_to_integer_status(NplVal value, NplVal *out);
int npl_ffi_to_int64_status(NplVal value, int64_t minimum, int64_t maximum,
                            const char *ctype, const char *who,
                            int64_t *val_out, NplVal *err_out);
int npl_ffi_to_uint64_status(NplVal value, uint64_t maximum,
                             const char *ctype, const char *who,
                             uint64_t *val_out, NplVal *err_out);
int npl_ffi_to_double_status(NplVal value, const char *who,
                             double *val_out, NplVal *err_out);
int npl_ffi_to_pointer_status(NplVal value, const char *who,
                              void **val_out, NplVal *err_out);
int npl_ffi_check_string_status(NplVal value, const char *who, NplVal *err_out);
int npl_ffi_struct_pointer_status(NplVal value, const char *expected,
                                  const char *who, void **val_out,
                                  NplVal *err_out);
int npl_ffi_load_library_status(NplVal path_value, NplVal *out);
int npl_ffi_procedure_status(NplVal symbol_value, NplVal count_value,
                             NplVal *out);
int npl_ffi_alloc_status(NplVal size_value, NplVal alignment_value, NplVal *out);
int npl_ffi_foreign_free_status(NplVal value, NplVal *out);
int npl_ffi_foreign_size_status(NplVal value, NplVal *out);
int npl_ffi_foreign_copy_status(NplVal value, NplVal size_value,
                                NplVal alignment_value, NplVal *out);
int npl_ffi_pointer_add_status(NplVal value, NplVal offset_value, NplVal *out);
int npl_ffi_pointer_offset_status(NplVal value, NplVal *out);
int npl_ffi_type_size_status(NplVal code_value, NplVal *out);
int npl_ffi_pointer_ref_status(NplVal value, NplVal code_value,
                               NplVal offset_value, NplVal *out);
int npl_ffi_pointer_set_status(NplVal value, NplVal code_value,
                               NplVal offset_value, NplVal item, NplVal *out);


/* Control flow, prompt, segment, fiber, parameter, atomic & thread status primitives. */
int npl_expect_one_status(NplVal value, NplVal *out);
int npl_values_dispatch_status(NplVal consumer_value, NplVal continuation,
                               NplVal produced, NplVal *out);
int npl_promise_op_status(int64_t argc, NplVal *argv, NplVal *out);
int npl_handler_push_status(NplVal procedure, NplVal *out);
int npl_wind_push_status(NplVal before, NplVal after, NplVal *out);
int npl_fiber_call_cc_status(NplVal proc, NplVal *out);
int npl_segment_parent_status(NplVal value, NplVal *out);
int npl_segment_closure_status(NplVal value, NplVal *out);
int npl_segment_marks_status(NplVal value, NplVal *out);
int npl_segment_id_status(NplVal value, NplVal *out);
int npl_graft_procedure_status(NplVal value, NplVal *out);
int npl_graft_arguments_status(NplVal value, NplVal *out);
int npl_graft_prompt_status(NplVal value, NplVal *out);
int npl_graft_target_status(NplVal value, NplVal *out);
int npl_graft_splice_status(NplVal value, NplVal *out);
int npl_continuation_kind_status(NplVal value, NplVal *out);
int npl_continuation_origin_status(NplVal value, NplVal *out);
int npl_continuation_tag_status(NplVal value, NplVal *out);
int npl_continuation_prompts_status(NplVal value, NplVal *out);
int npl_continuation_graft_status(NplVal value, NplVal *out);
int npl_continuation_segment_status(NplVal value, NplVal *out);
int npl_continuation_splices_status(NplVal value, NplVal *out);
int npl_prompt_tag_status(NplVal value, NplVal *out);
int npl_prompt_handler_status(NplVal value, NplVal *out);
int npl_prompt_escape_status(NplVal value, NplVal *out);
int npl_prompt_set_escape_status(NplVal value, NplVal escape, NplVal *out);
int npl_prompt_return_status(NplVal value, NplVal *out);
int npl_prompt_set_return_status(NplVal value, NplVal return_value, NplVal *out);
int npl_prompt_push_status(NplVal value, NplVal *out);
int npl_prompt_pop_status(NplVal value, NplVal *out);
int npl_prompt_leave_status(NplVal value, NplVal *out);
int npl_prompt_install_splice_status(NplVal origin, NplVal tail, NplVal *out);
int npl_prompt_origin_status(NplVal value, NplVal *out);
int npl_prompt_inside_p_status(NplVal prompt, NplVal segment, NplVal splices,
                               NplVal *out);
int npl_prompt_set_barrier_status(NplVal value, NplVal flag, NplVal *out);
int npl_prompt_barrier_p_status(NplVal value, NplVal *out);
int npl_prompt_root_p_status(NplVal value, NplVal *out);
int npl_prompt_install_override_status(NplVal prompt, NplVal target,
                                       NplVal *out);
int npl_prompt_take_return_status(NplVal prompt, NplVal *out);
int npl_prompt_root_kind_status(NplVal value, NplVal *out);
int npl_prompt_root_abort_status(NplVal prompt, NplVal handler, NplVal *out);
int npl_prompt_root_finish_status(NplVal prompt, NplVal values, NplVal *out);
int npl_parameter_cell_value_status(NplVal cell, NplVal *out);
int npl_parameter_cell_set_status(NplVal cell, NplVal value, NplVal *out);
int npl_parameterization_enter_status(NplVal value, NplVal *out);
int npl_parameterization_leave_status(NplVal value, NplVal *out);
int npl_make_parameter_kind_status(NplVal kind_value, NplVal converter,
                                   NplVal value, NplVal *out);
int npl_make_parameter_status(NplVal converter, NplVal value, NplVal *out);
int npl_parameter_ref_status(NplVal parameter_value, NplVal *out);
int npl_parameter_set_status(NplVal parameter_value, NplVal value, NplVal *out);
int npl_parameter_converter_status(NplVal parameter_value, NplVal *out);
int npl_thread_local_ref_status(NplVal value, NplVal *out);
int npl_thread_local_set_status(NplVal value, NplVal object, NplVal *out);
int npl_atomic_flag_test_and_set_status(NplVal value, NplVal order,
                                        NplVal *out);
int npl_atomic_flag_clear_status(NplVal value, NplVal order, NplVal *out);
int npl_atomic_box_ref_status(NplVal value, NplVal order, NplVal *out);
int npl_atomic_box_set_status(NplVal value, NplVal object, NplVal order,
                              NplVal *out);
int npl_atomic_box_swap_status(NplVal value, NplVal object, NplVal order,
                               NplVal *out);
int npl_atomic_box_compare_and_swap_status(NplVal value, NplVal expected,
                                           NplVal desired, NplVal order,
                                           NplVal *out);
int npl_atomic_fxbox_make_status(NplVal value, NplVal *out);
int npl_atomic_fxbox_ref_status(NplVal value, NplVal order, NplVal *out);
int npl_atomic_fxbox_set_status(NplVal value, NplVal object, NplVal order,
                                NplVal *out);
int npl_atomic_fxbox_swap_status(NplVal value, NplVal object, NplVal order,
                                 NplVal *out);
int npl_atomic_fxbox_compare_and_swap_status(NplVal value, NplVal expected,
                                             NplVal desired, NplVal order,
                                             NplVal *out);
int npl_atomic_fxbox_add_fetch_status(NplVal value, NplVal object,
                                      NplVal order, NplVal *out);
int npl_atomic_fxbox_sub_fetch_status(NplVal value, NplVal object,
                                      NplVal order, NplVal *out);
int npl_atomic_fxbox_and_fetch_status(NplVal value, NplVal object,
                                      NplVal order, NplVal *out);
int npl_atomic_fxbox_ior_fetch_status(NplVal value, NplVal object,
                                      NplVal order, NplVal *out);
int npl_atomic_fxbox_xor_fetch_status(NplVal value, NplVal object,
                                      NplVal order, NplVal *out);
int npl_atomic_pair_ref_status(NplVal value, NplVal order, NplVal *out);
int npl_atomic_pair_set_status(NplVal value, NplVal first, NplVal second,
                               NplVal order, NplVal *out);
int npl_atomic_pair_swap_status(NplVal value, NplVal first, NplVal second,
                                NplVal order, NplVal *out);
int npl_atomic_pair_compare_and_swap_status(NplVal value, NplVal expected_first,
                                            NplVal expected_second,
                                            NplVal desired_first,
                                            NplVal desired_second,
                                            NplVal order, NplVal *out);
int npl_atomic_fence_status(NplVal order, NplVal *out);
int npl_thread_name_status(NplVal value, NplVal *out);
int npl_thread_specific_status(NplVal value, NplVal *out);
int npl_thread_specific_set_status(NplVal value, NplVal object, NplVal *out);
int npl_mutex_name_status(NplVal value, NplVal *out);
int npl_mutex_specific_status(NplVal value, NplVal *out);
int npl_mutex_specific_set_status(NplVal value, NplVal object, NplVal *out);
int npl_condvar_name_status(NplVal value, NplVal *out);
int npl_condvar_specific_status(NplVal value, NplVal *out);
int npl_condvar_specific_set_status(NplVal value, NplVal object, NplVal *out);
int npl_mutex_state_status(NplVal value, NplVal *out);
int npl_current_time_status(NplVal *out);
int npl_time_seconds_status(NplVal value, NplVal *out);
int npl_seconds_time_status(NplVal value, NplVal *out);
int npl_uncaught_exception_reason_status(NplVal value, NplVal *out);
int npl_thread_make_prim_status(NplVal thunk, NplVal name, NplVal *out);
int npl_thread_start_status(NplVal value, NplVal *out);
int npl_thread_join_status(NplVal value, NplVal timeout, NplVal timeout_val,
                           NplVal supplied, NplVal *out);
int npl_thread_sleep_status(NplVal timeout, NplVal *out);
int npl_thread_terminate_status(NplVal value, NplVal *out);
int npl_thread_wake_status(NplVal value, NplVal *out);
int npl_mutex_lock_status(NplVal value, NplVal timeout, NplVal thread_value,
                          NplVal supplied, NplVal *out);
int npl_mutex_unlock_status(NplVal value, NplVal condvar_value, NplVal timeout,
                            NplVal supplied, NplVal *out);
int npl_condvar_signal_status(NplVal value, NplVal *out);
int npl_condvar_broadcast_status(NplVal value, NplVal *out);
int npl_vthread_make_status(NplVal thunk, NplVal name, NplVal parameters,
                            NplVal *out);
int npl_vthread_name_status(NplVal value, NplVal *out);
int npl_vthread_end_exception_status(NplVal value, NplVal *out);
int npl_vthread_park_count_status(NplVal value, int *count_out, NplVal *err_out);
int npl_vthread_resume_count_status(NplVal value, int *count_out,
                                    NplVal *err_out);
int npl_vthread_migration_count_status(NplVal value, int *count_out,
                                       NplVal *err_out);
int npl_vthread_park_status(NplVal continuation, NplVal *out);
int npl_vthread_await_status(NplVal work, NplVal continuation, NplVal *out);
int npl_vthread_start_status(NplVal value, NplVal *out);
int npl_vthread_join_status(NplVal value, NplVal *out);
int npl_vthread_try_join_status(NplVal value, NplVal sentinel, NplVal *out);
int npl_vthread_arm_join_status(NplVal target_val, NplVal *out);
int npl_vthread_arm_sleep_status(NplVal timeout, NplVal *out);

#endif /* NPL_RUNTIME_H */
