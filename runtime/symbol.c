/*
 * symbol.c — symbol and keyword interning.
 *
 * R7RS symbols with the same name are eq?. Every symbol, whether a static box
 * emitted by the compiler (registered at program start) or one created at run
 * time by read or string->symbol, is looked up in one table keyed by its
 * bytes. Interned symbols are never collected; the table marks its entries.
 *
 * The table is an immutable-capacity structure published through one atomic
 * pointer. A lookup loads that pointer and probes with acquire loads, so a
 * hit never takes npl_symbol_lock: symbol interning shows up in JSON and HTTP
 * parsing, where a process-wide mutex per string->symbol is pure contention.
 * Only a miss takes the lock, and it re-reads the pointer first because
 * another thread may have published a larger table in the meantime.
 *
 * Growing publishes a new table and retires the old one. A retired table is
 * freed one collection later rather than immediately: a mutator can hold the
 * pointer it loaded across the safepoint that parked it, so the table must
 * outlive the cycle that replaced it.
 */

#include "npl.h"
#include "heap.h"
#include "thread.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NPL_SYMBOL_TABLE_INITIAL 512u

typedef struct NplSymbolTable {
    size_t capacity;
    size_t count;
    NplVal slots[];
} NplSymbolTable;

static NplSymbolTable *g_symbol_table = NULL;   /* atomic publish */
static NplSymbolTable *g_keyword_table = NULL;  /* atomic publish */

/* Retired tables, freed one collection after they were replaced. */
static NplSymbolTable **g_retired[2];
static size_t g_retired_count[2];
static size_t g_retired_capacity[2];
static int g_retired_current = 0;

/* Newly heap-allocated symbols and keywords since the last GC cycle.
 * Minor GC only marks this small list (instead of scanning all old-gen
 * interned symbols and keywords); both minor and major GC clear it. */
static NplVal *g_young_interned = NULL;
static size_t g_young_interned_capacity = 0;
static size_t g_young_interned_count = 0;

static void record_young_interned(NplVal value)
{
    if (g_young_interned_count >= g_young_interned_capacity) {
        size_t next = g_young_interned_capacity
                          ? g_young_interned_capacity * 2 : 64;
        NplVal *grown = (NplVal *)realloc(g_young_interned,
                                          next * sizeof(NplVal));
        if (!grown) npl_runtime_oom_internal();
        g_young_interned = grown;
        g_young_interned_capacity = next;
    }
    g_young_interned[g_young_interned_count++] = value;
}

/* Symbols are keyed by their characters (string.c hashes and compares
 * independently of narrow/wide storage). A lookup key is a symbol or string
 * box; the table holds symbols only. */
static const NplString *symbol_box(NplVal symbol)
{
    return (const NplString *)npl_header(symbol);
}

/* Retired tables are freed during STW, so a GC-excluded thread (which keeps
 * running across STW without parking) must never probe or grow the lock-free
 * symbol/keyword tables. */
static void assert_not_gc_excluded(const char *where)
{
    NplThreadContext *ctx = npl_tls_current_context;
    if (ctx && __atomic_load_n(&ctx->gc_excluded, __ATOMIC_RELAXED)) {
        fprintf(stderr,
                "npl fatal: %s called on GC-excluded thread "
                "(unsafe vs STW retired-table free)\n",
                where);
        abort();
    }
}

/* Lock-free probe. Returns the interned value, or 0 when absent. The table
 * always keeps at least half its slots empty, so the probe terminates. */
static NplVal table_lookup(const NplSymbolTable *table, const NplString *key)
{
    assert_not_gc_excluded("table_lookup");
    if (!table) return 0;
    size_t mask = table->capacity - 1;
    size_t slot = (size_t)npl_string_hash_internal(key) & mask;
    for (;;) {
        NplVal value = __atomic_load_n(&table->slots[slot], __ATOMIC_ACQUIRE);
        if (value == 0) return 0;
        if (npl_string_same_chars_internal(symbol_box(value), key)) return value;
        slot = (slot + 1) & mask;
    }
}

static void table_retire(NplSymbolTable *old)
{
    int index = g_retired_current;
    if (g_retired_count[index] == g_retired_capacity[index]) {
        size_t capacity = g_retired_capacity[index]
                              ? g_retired_capacity[index] * 2 : 8;
        NplSymbolTable **grown = (NplSymbolTable **)realloc(
            g_retired[index], capacity * sizeof(NplSymbolTable *));
        if (!grown) npl_runtime_oom_internal();
        g_retired[index] = grown;
        g_retired_capacity[index] = capacity;
    }
    g_retired[index][g_retired_count[index]++] = old;
}

/* Publish a table with twice the capacity and retire the old one. The caller
 * holds the symbol lock. */
static NplSymbolTable *table_grow(NplSymbolTable **published,
                                  const NplSymbolTable *old)
{
    size_t capacity = old ? old->capacity * 2 : NPL_SYMBOL_TABLE_INITIAL;
    NplSymbolTable *table = (NplSymbolTable *)calloc(
        1, sizeof(NplSymbolTable) + capacity * sizeof(NplVal));
    if (!table) npl_runtime_oom_internal();
    table->capacity = capacity;
    if (old) {
        size_t mask = capacity - 1;
        for (size_t i = 0; i < old->capacity; i++) {
            NplVal value = old->slots[i];
            if (value == 0) continue;
            size_t slot = (size_t)npl_string_hash_internal(symbol_box(value)) &
                          mask;
            while (table->slots[slot] != 0) slot = (slot + 1) & mask;
            table->slots[slot] = value;
        }
        table->count = old->count;
    }
    __atomic_store_n(published, table, __ATOMIC_RELEASE);
    if (old) table_retire((NplSymbolTable *)old);
    return table;
}

/* Find the slot for `key` in the current table, growing first when the load
 * factor would exceed one half. The caller holds the symbol lock and has
 * already re-read the published pointer. */
static NplSymbolTable *table_slot_for_insert(NplSymbolTable **published,
                                             const NplString *key,
                                             size_t *slot_out)
{
    NplSymbolTable *table = *published;
    if (!table || table->count * 2 >= table->capacity)
        table = table_grow(published, table);
    size_t mask = table->capacity - 1;
    size_t slot = (size_t)npl_string_hash_internal(key) & mask;
    while (table->slots[slot] != 0) {
        if (npl_string_same_chars_internal(symbol_box(table->slots[slot]), key))
            break;
        slot = (slot + 1) & mask;
    }
    *slot_out = slot;
    return table;
}

/* Intern the characters of key (a string or symbol box): the canonical
 * symbol, created from a copy of key's characters when absent. */
static NplVal intern_characters(NplVal key)
{
    NplSymbolTable *table = __atomic_load_n(&g_symbol_table,
                                            __ATOMIC_ACQUIRE);
    NplVal found = table_lookup(table, symbol_box(key));
    if (found != 0) return found;
    /* Miss: take the lock and re-check, because another thread may have
     * interned it or published a larger table since the lookup above. */
    npl_symbol_lock();
    table = __atomic_load_n(&g_symbol_table, __ATOMIC_ACQUIRE);
    found = table_lookup(table, symbol_box(key));
    if (found != 0) {
        npl_symbol_unlock();
        return found;
    }
    npl_gc_root(&key);
    uint32_t count = npl_string_char_count_internal(symbol_box(key));
    uint32_t *chars = (uint32_t *)malloc(((size_t)count + 1) * sizeof(uint32_t));
    if (!chars) npl_runtime_oom_internal();
    npl_cleanup_push(free, chars);
    for (uint32_t i = 0; i < count; i++)
        chars[i] = npl_string_char_at_internal(symbol_box(key), i);
    NplVal symbol = npl_string_from_chars_internal(chars, count, BOX_SYMBOL);
    npl_cleanup_pop();
    free(chars);
    npl_gc_unroot(&key);
    /* Allocation may collect; the table is only a root set and its slots are
     * never removed, so re-reading the published pointer is enough. */
    size_t slot = 0;
    table = table_slot_for_insert(&g_symbol_table, symbol_box(key), &slot);
    if (table->slots[slot] != 0) {
        /* Another thread interned the same name while we allocated. */
        npl_symbol_unlock();
        return table->slots[slot];
    }
    __atomic_store_n(&table->slots[slot], symbol, __ATOMIC_RELEASE);
    table->count++;
    record_young_interned(symbol);
    npl_symbol_unlock();
    return symbol;
}

/* bytes are UTF-8 (ASCII for runtime-internal names). An ASCII name is
 * looked up through an unmanaged stack key, so finding an existing symbol
 * allocates nothing and takes no lock. */
NplVal npl_symbol(const char *bytes, uint32_t length)
{
    assert_not_gc_excluded("npl_symbol");
    int ascii = 1;
    for (uint32_t i = 0; i < length; i++)
        if ((unsigned char)bytes[i] >= 0x80) { ascii = 0; break; }
    if (ascii && length <= 256) {
        /* Aligned storage for a narrow NplString header plus its bytes. */
        uint64_t storage[(sizeof(NplString) + 257 + 7) / 8];
        NplString *probe = (NplString *)(void *)storage;
        probe->header.tag = BOX_STRING;
        probe->header.flags = 0;
        probe->length = length;
        probe->capacity = length;
        memcpy(probe->data, bytes, length);
        NplVal found = table_lookup(
            __atomic_load_n(&g_symbol_table, __ATOMIC_ACQUIRE), probe);
        if (found != 0) return found;
    }
    NplVal key = npl_string_from_utf8((const uint8_t *)bytes, length,
                                      BOX_STRING);
    return intern_characters(key);
}

/* Register a compiler-emitted static symbol. If a symbol with the same name
 * is already interned (another static box), keep the first so identity is
 * stable; the caller's slot is redirected to the canonical symbol. */
NplVal npl_intern_static_symbol(NplVal symbol)
{
    npl_symbol_lock();
    NplSymbolTable *table = __atomic_load_n(&g_symbol_table,
                                            __ATOMIC_ACQUIRE);
    NplVal result = table_lookup(table, symbol_box(symbol));
    if (result == 0) {
        size_t slot = 0;
        table = table_slot_for_insert(&g_symbol_table, symbol_box(symbol),
                                      &slot);
        __atomic_store_n(&table->slots[slot], symbol, __ATOMIC_RELEASE);
        table->count++;
        if (!npl_heap_find_managed_meta(npl_header(symbol)))
            npl_header_set_flag(npl_header(symbol), NPL_FLAG_LITERAL);
        if (!(npl_header_flags_load(npl_header(symbol)) & NPL_FLAG_LITERAL))
            record_young_interned(symbol);
        result = symbol;
    }
    npl_symbol_unlock();
    return result;
}

NplVal npl_string_to_symbol(NplVal string)
{
    if (!npl_is_ptr(string) || npl_header(string)->tag != BOX_STRING)
        npl_primitive_error("string->symbol", "expected a string", string);
    return intern_characters(string);
}

/* Free the tables retired one collection ago. Called from the collector with
 * the world stopped, so no mutator is mid-lookup. */
static void free_retired_tables(void)
{
    int old = 1 - g_retired_current;
    for (size_t i = 0; i < g_retired_count[old]; i++)
        free(g_retired[old][i]);
    g_retired_count[old] = 0;
    g_retired_current = old;
}

void npl_symbol_mark_minor_roots(void)
{
    free_retired_tables();
    for (size_t i = 0; i < g_young_interned_count; i++)
        npl_gc_mark_candidate_internal(g_young_interned[i]);
    g_young_interned_count = 0;
}

void npl_symbol_mark_roots(void)
{
    free_retired_tables();
    NplSymbolTable *table = __atomic_load_n(&g_symbol_table,
                                            __ATOMIC_ACQUIRE);
    if (table) {
        for (size_t i = 0; i < table->capacity; i++)
            if (table->slots[i] != 0)
                npl_gc_mark_candidate_internal(table->slots[i]);
    }
    g_young_interned_count = 0;
}

/* ---- SRFI 88 keyword objects ---- */

static NplVal intern_keyword_characters(NplVal key)
{
    NplSymbolTable *table = __atomic_load_n(&g_keyword_table,
                                            __ATOMIC_ACQUIRE);
    NplVal found = table_lookup(table, symbol_box(key));
    if (found != 0) return found;
    npl_symbol_lock();
    table = __atomic_load_n(&g_keyword_table, __ATOMIC_ACQUIRE);
    found = table_lookup(table, symbol_box(key));
    if (found != 0) {
        npl_symbol_unlock();
        return found;
    }
    npl_gc_root(&key);
    uint32_t count = npl_string_char_count_internal(symbol_box(key));
    uint32_t *chars = (uint32_t *)malloc(((size_t)count + 1) * sizeof(uint32_t));
    if (!chars) npl_runtime_oom_internal();
    npl_cleanup_push(free, chars);
    for (uint32_t i = 0; i < count; i++)
        chars[i] = npl_string_char_at_internal(symbol_box(key), i);
    NplVal keyword = npl_string_from_chars_internal(chars, count, BOX_KEYWORD);
    npl_cleanup_pop();
    free(chars);
    npl_gc_unroot(&key);
    size_t slot = 0;
    table = table_slot_for_insert(&g_keyword_table, symbol_box(key), &slot);
    if (table->slots[slot] != 0) {
        npl_symbol_unlock();
        return table->slots[slot];
    }
    __atomic_store_n(&table->slots[slot], keyword, __ATOMIC_RELEASE);
    table->count++;
    record_young_interned(keyword);
    npl_symbol_unlock();
    return keyword;
}

NplVal npl_keyword(const char *bytes, uint32_t length)
{
    assert_not_gc_excluded("npl_keyword");
    int ascii = 1;
    for (uint32_t i = 0; i < length; i++)
        if ((unsigned char)bytes[i] >= 0x80) { ascii = 0; break; }
    if (ascii && length <= 256) {
        uint64_t storage[(sizeof(NplString) + 257 + 7) / 8];
        NplString *probe = (NplString *)(void *)storage;
        probe->header.tag = BOX_STRING;
        probe->header.flags = 0;
        probe->length = length;
        probe->capacity = length;
        memcpy(probe->data, bytes, length);
        NplVal found = table_lookup(
            __atomic_load_n(&g_keyword_table, __ATOMIC_ACQUIRE), probe);
        if (found != 0) return found;
    }
    NplVal key = npl_string_from_utf8((const uint8_t *)bytes, length,
                                      BOX_STRING);
    return intern_keyword_characters(key);
}

NplVal npl_string_to_keyword(NplVal string)
{
    if (!npl_is_ptr(string) || npl_header(string)->tag != BOX_STRING)
        npl_primitive_error("string->keyword", "expected a string", string);
    return intern_keyword_characters(string);
}

NplVal npl_intern_static_keyword(NplVal keyword)
{
    npl_symbol_lock();
    NplSymbolTable *table = __atomic_load_n(&g_keyword_table,
                                            __ATOMIC_ACQUIRE);
    NplVal result = table_lookup(table, symbol_box(keyword));
    if (result == 0) {
        size_t slot = 0;
        table = table_slot_for_insert(&g_keyword_table, symbol_box(keyword),
                                      &slot);
        __atomic_store_n(&table->slots[slot], keyword, __ATOMIC_RELEASE);
        table->count++;
        if (!npl_heap_find_managed_meta(npl_header(keyword)))
            npl_header_set_flag(npl_header(keyword), NPL_FLAG_LITERAL);
        if (!(npl_header_flags_load(npl_header(keyword)) & NPL_FLAG_LITERAL))
            record_young_interned(keyword);
        result = keyword;
    }
    npl_symbol_unlock();
    return result;
}

void npl_keyword_mark_roots(void)
{
    NplSymbolTable *table = __atomic_load_n(&g_keyword_table,
                                            __ATOMIC_ACQUIRE);
    if (table) {
        for (size_t i = 0; i < table->capacity; i++)
            if (table->slots[i] != 0)
                npl_gc_mark_candidate_internal(table->slots[i]);
    }
}
