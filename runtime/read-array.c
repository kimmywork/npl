#include "read-internal.h"

static int array_pair_p(NplVal value)
{
    return npl_is_pair(value);
}

static int array_proper_list_p(NplVal list)
{
    NplVal slow = list;
    NplVal fast = list;
    while (array_pair_p(fast) && array_pair_p(npl_pair_ptr(fast)->cdr)) {
        slow = npl_pair_ptr(slow)->cdr;
        fast = npl_pair_ptr(npl_pair_ptr(fast)->cdr)->cdr;
        if (slow == fast) return 0;
    }
    while (array_pair_p(list)) list = npl_pair_ptr(list)->cdr;
    return npl_is_nil(list);
}

static int shape_equal(NplVal left, NplVal right)
{
    while (array_pair_p(left) && array_pair_p(right)) {
        if (npl_fixnum_value(npl_pair_ptr(left)->car) !=
            npl_fixnum_value(npl_pair_ptr(right)->car))
            return 0;
        left = npl_pair_ptr(left)->cdr;
        right = npl_pair_ptr(right)->cdr;
    }
    return npl_is_nil(left) && npl_is_nil(right);
}

/* Returns the shape as a list of dimensions and appends the row-major data
 * to *flat_reversed. */
static NplVal array_collect(NplVal list, int64_t rank, NplVal *flat_reversed)
{
    if (!array_proper_list_p(list))
        npl_read_error("array literal row is not a proper list");
    if (rank == 1) {
        int64_t count = 0;
        NplVal cursor = list;
        while (array_pair_p(cursor)) {
            *flat_reversed =
                npl_cons(npl_pair_ptr(cursor)->car, *flat_reversed);
            count++;
            cursor = npl_pair_ptr(cursor)->cdr;
        }
        if (!npl_is_nil(cursor)) npl_read_error("improper array row");
        return npl_cons(npl_fixnum(count), npl_nil());
    }
    int64_t rows = 0;
    NplVal shape = npl_nil();
    NplVal cursor = list;
    while (array_pair_p(cursor)) {
        NplVal row = npl_pair_ptr(cursor)->car;
        if (!array_pair_p(row) && !npl_is_nil(row))
            npl_read_error("array literal row is not a list");
        NplVal row_shape = array_collect(row, rank - 1, flat_reversed);
        if (rows == 0)
            shape = row_shape;
        else if (!shape_equal(shape, row_shape))
            npl_read_error("array literal rows differ in shape");
        rows++;
        cursor = npl_pair_ptr(cursor)->cdr;
    }
    if (!npl_is_nil(cursor)) npl_read_error("improper array list");
    if (rows == 0) {
        for (int64_t i = 0; i < rank - 1; i++)
            shape = npl_cons(npl_fixnum(0), shape);
    }
    return npl_cons(npl_fixnum(rows), shape);
}

/* Build [npl-array-tag shape flat-data] from the list read after #nA. */
NplVal npl_read_array_from_items(NplVal list, int64_t rank)
{
    if (rank < 1) npl_read_error("array literal rank must be at least 1");
    if (rank > 32) npl_read_error("array literal rank is too large");
    if (rank == 1) {
        if (!array_proper_list_p(list))
            npl_read_error("array literal row is not a proper list");
        return npl_list_to_vector(list);
    }
    NplVal flat_reversed = npl_nil();
    NplVal shape = npl_list_to_vector(array_collect(list, rank, &flat_reversed));
    NplVal data = npl_list_to_vector(npl_reverse_onto(flat_reversed, npl_nil()));
    NplVal items[3];
    items[0] = npl_symbol("npl-array-literal-5f8d", 22);
    items[1] = shape;
    items[2] = data;
    return npl_make_vector(3, items);
}
