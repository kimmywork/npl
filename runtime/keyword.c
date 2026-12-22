/* SRFI 89 keyword-argument parser.
 *
 * The expander passes a spec list in formal order:
 *   (0 . #f)          required positional
 *   (1 . #f)          optional positional
 *   (2 . keyword)     optional named
 *   (4 . keyword)     required named
 *   (3 . #f)          rest
 *   (5 . #f)          allow other keywords; always first, not a slot
 *
 * The result is a vector with one (present . value) pair per spec entry,
 * excluding the leading allow-other-keys marker. Defaults and required-named
 * errors stay in generated Scheme code, where they can be evaluated in the
 * scope of the preceding parameters.
 */

#include "npl.h"
#include <stdlib.h>

static int keyword_value_p(NplVal value)
{
    return npl_is_boxed(value) && npl_header(value)->tag == BOX_KEYWORD;
}

static NplVal missing_pair(void)
{
    return npl_cons(npl_false(), npl_false());
}

static void set_present(NplVal *rooted_result, int64_t slot, NplVal value)
{
    NplVal binding = npl_cons(npl_true(), value);
    /* Reload the vector after cons: the allocation may have moved it. */
    npl_vector_set(*rooted_result, npl_fixnum(slot), binding);
}

/* The C status API accepts arbitrary values, not just generated lists. */
static int proper_list(NplVal fast)
{
    NplVal slow = fast;
    while (npl_is_pair(fast)) {
        fast = npl_pair_ptr(fast)->cdr;
        if (!npl_is_pair(fast)) break;
        fast = npl_pair_ptr(fast)->cdr;
        slow = npl_pair_ptr(slow)->cdr;
        if (slow == fast) return 0;
    }
    return npl_is_nil(fast);
}

static int spec_count_status(NplVal spec, const char *who, int64_t *count_out,
                             NplVal *err_out)
{
    int64_t count = 0;
    while (!npl_is_nil(spec)) {
        NplVal entry = npl_pair_ptr(spec)->car;
        if (npl_is_pair(entry)) {
            NplVal kind = npl_pair_ptr(entry)->car;
            NplVal name = npl_pair_ptr(entry)->cdr;
            if (((kind == npl_fixnum(0) || kind == npl_fixnum(1) ||
                  kind == npl_fixnum(3)) && name == npl_false()) ||
                ((kind == npl_fixnum(2) || kind == npl_fixnum(4)) &&
                 npl_is_boxed(name) && (npl_header(name)->tag == BOX_SYMBOL ||
                                        npl_header(name)->tag == BOX_KEYWORD))) {
                count++;
                spec = npl_pair_ptr(spec)->cdr;
                continue;
            }
        }
        *err_out = npl_make_error_object_internal(
            "error", who, "malformed parameter specification", entry);
        return 1;
    }
    *count_out = count;
    return 0;
}

static int keyword_name_equal(NplVal left, NplVal right)
{
    if (!npl_is_boxed(left) || !npl_is_boxed(right)) return 0;
    uint32_t left_tag = npl_header(left)->tag;
    uint32_t right_tag = npl_header(right)->tag;
    if ((left_tag != BOX_KEYWORD && left_tag != BOX_SYMBOL) ||
        (right_tag != BOX_KEYWORD && right_tag != BOX_SYMBOL))
        return 0;
    return npl_string_same_chars_internal(
        (const NplString *)npl_header(left),
        (const NplString *)npl_header(right));
}

static int64_t named_slot(NplVal spec, NplVal keyword)
{
    int64_t index = 0;
    while (!npl_is_nil(spec)) {
        NplVal entry = npl_car(spec);
        int64_t kind = npl_fixnum_value(npl_car(entry));
        if ((kind == 2 || kind == 4) &&
            keyword_name_equal(npl_cdr(entry), keyword))
            return index;
        index++;
        spec = npl_cdr(spec);
    }
    return -1;
}

/* A leading (5 . #f) entry tells the parser to skip unknown keywords. */
static int spec_allows_other_keys(NplVal spec)
{
    if (!npl_is_pair(spec)) return 0;
    NplVal entry = npl_car(spec);
    if (!npl_is_pair(entry)) return 0;
    return npl_pair_ptr(entry)->car == npl_fixnum(5) &&
           npl_pair_ptr(entry)->cdr == npl_false();
}

static int other_key_seen(NplVal keys, NplVal key)
{
    while (!npl_is_nil(keys)) {
        if (keyword_name_equal(npl_car(keys), key)) return 1;
        keys = npl_cdr(keys);
    }
    return 0;
}

static int note_other_key_status(NplVal *keys, NplVal key, const char *who,
                                 NplVal *err_out)
{
    if (other_key_seen(*keys, key)) {
        *err_out = npl_make_error_object_internal(
            "error", who, "duplicate keyword argument", key);
        return 1;
    }
    *keys = npl_cons(key, *keys);
    return 0;
}

int npl_keyword_parse_status(NplVal spec, NplVal args, NplVal *out)
{
    const char *who = "keyword-arguments";
    if (!proper_list(spec)) {
        *out = npl_make_error_object_internal(
            "error", who, "malformed parameter specification", spec);
        return 1;
    }
    if (!proper_list(args)) {
        *out = npl_make_error_object_internal(
            "error", who, "expected a proper argument list", args);
        return 1;
    }
    int allow_other_keys = spec_allows_other_keys(spec);
    if (allow_other_keys) spec = npl_cdr(spec);
    int64_t count = 0;
    if (spec_count_status(spec, who, &count, out) != 0)
        return 1;
    NplVal full_spec = spec;
    npl_gc_root(&full_spec);
    npl_gc_root(&spec);
    npl_gc_root(&args);
    NplVal *initial = (NplVal *)calloc((size_t)count, sizeof(NplVal));
    if (count && !initial) npl_runtime_oom_internal();
    if (initial) npl_cleanup_push(free, initial);
    NplVal result = npl_make_vector(count, initial);
    if (initial) npl_cleanup_pop();
    free(initial);
    NplVal other_keys = npl_nil();
    npl_gc_root(&result);
    npl_gc_root(&other_keys);

    int status = 0;
    for (int64_t i = 0; i < count; i++) {
        NplVal binding = missing_pair();
        npl_vector_set(result, npl_fixnum(i), binding);
    }

    int64_t index = 0;
    int named_done = 0;
    while (!npl_is_nil(spec) && status == 0) {
        NplVal entry = npl_car(spec);
        int64_t kind = npl_fixnum_value(npl_car(entry));
        if (kind == 0 || kind == 1) {
            if (!npl_is_nil(args) && !keyword_value_p(npl_car(args))) {
                NplVal value = npl_car(args);
                args = npl_cdr(args);
                set_present(&result, index, value);
            }
        } else if (kind == 2 || kind == 4) {
            if (!named_done) {
                named_done = 1;
                while (!npl_is_nil(args) && keyword_value_p(npl_car(args))) {
                    NplVal key = npl_car(args);
                    if (npl_is_nil(npl_cdr(args))) {
                        *out = npl_make_error_object_internal(
                            "error", who, "keyword argument has no value", key);
                        status = 1;
                        break;
                    }
                    NplVal value = npl_car(npl_cdr(args));
                    int64_t slot = named_slot(full_spec, key);
                    if (slot < 0) {
                        if (!allow_other_keys) {
                            *out = npl_make_error_object_internal(
                                "error", who, "unknown keyword argument", key);
                            status = 1;
                            break;
                        }
                        if (note_other_key_status(&other_keys, key, who, out) != 0) {
                            status = 1;
                            break;
                        }
                    } else {
                        NplVal present = npl_car(npl_vector_ref(
                            result, npl_fixnum(slot)));
                        if (!npl_is_false(present)) {
                            *out = npl_make_error_object_internal(
                                "error", who, "duplicate keyword argument", key);
                            status = 1;
                            break;
                        }
                        set_present(&result, slot, value);
                    }
                    args = npl_cdr(npl_cdr(args));
                }
            }
        } else if (kind == 3) {
            set_present(&result, index, args);
            args = npl_nil();
        }
        index++;
        spec = npl_cdr(spec);
    }

    /* #:allow-other-keys without any #:key parameters still accepts and
     * ignores trailing keyword pairs. */
    if (status == 0 && allow_other_keys) {
        while (!npl_is_nil(args) && keyword_value_p(npl_car(args))) {
            NplVal key = npl_car(args);
            if (npl_is_nil(npl_cdr(args))) {
                *out = npl_make_error_object_internal(
                    "error", who, "keyword argument has no value", key);
                status = 1;
                break;
            }
            if (note_other_key_status(&other_keys, key, who, out) != 0) {
                status = 1;
                break;
            }
            args = npl_cdr(npl_cdr(args));
        }
    }

    if (status == 0 && !npl_is_nil(args)) {
        *out = npl_make_error_object_internal(
            "error", who, "too many arguments", args);
        status = 1;
    }

    npl_gc_unroot(&other_keys);
    npl_gc_unroot(&result);
    npl_gc_unroot(&args);
    npl_gc_unroot(&spec);
    npl_gc_unroot(&full_spec);
    if (status == 0) *out = result;
    return status;
}

NplVal npl_keyword_parse(NplVal spec, NplVal args)
{
    NplVal out = npl_nil();
    if (npl_keyword_parse_status(spec, args, &out) != 0)
        npl_raise_record(out);
    return out;
}

/* Generated lambda* code reports a missing parameter without depending on
 * the caller's (possibly renamed or shadowed) error binding. */
int npl_keyword_missing_status(NplVal key, NplVal named, NplVal *out)
{
    const char *message = named == npl_false()
        ? "missing required argument"
        : "missing required keyword argument";
    *out = npl_make_error_object_internal("error", "keyword-arguments",
                                          message, key);
    return 1;
}

NplVal npl_keyword_missing(NplVal key, NplVal named)
{
    NplVal out = npl_nil();
    if (npl_keyword_missing_status(key, named, &out) != 0)
        npl_raise_record(out);
    return out;
}
