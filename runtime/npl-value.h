/*
 * npl-value.h — Tagged value representation, boxed object layouts,
 * header flag helpers, and inline write barriers (split from npl.h).
 */
#ifndef NPL_VALUE_H
#define NPL_VALUE_H

#if defined(__clang__) || defined(__GNUC__)
#define NPL_TLS __thread
#else
#error "NPL requires a C99 thread-local storage extension (__thread)"
#endif

/*
 * NPL Runtime — Value representation and core types.
 *
 * Tagged pointer scheme (64-bit):
 * - Fixnum: value << 2 | 0 (inline, no allocation)
 * - Pointer: ptr | 1 (pointer to boxed NplVal)
 * - Immediate: enc | 2 (nil, bool, char)
 *
 * Boxed values (NplVal) have an 8-byte header:
 * - tag: value type (TAG_PAIR, TAG_STRING, TAG_VECTOR, etc.)
 * - flags: GC mark bit, etc.
 * - payload follows inline
 *
 * Memory layout:
 * [tag:32][flags:32][payload...]
 */

/* ---- Tagged pointer type ---- */
typedef uintptr_t NplVal;
typedef NplVal (*NplGenericFunction)(NplVal, int64_t, NplVal *);

/* ---- Tag bits (low 2/3 bits) ---- */
#define TAG_FIXNUM  0   /* fixnum: value in upper 62 bits (v & 3 == 0) */
#define TAG_PAIR    1   /* pointer to 16-byte headerless NplPair (v & 7 == 1) */
#define TAG_IMM     2   /* immediate (nil, bool, char) (v & 3 == 2) */
#define TAG_BOXED   5   /* pointer to boxed NplHeader object (v & 7 == 5) */
#define TAG_PTR     1   /* legacy alias: (v & 3) == 1 matches PAIR or BOXED */

/* Signed 62-bit fixnum range (the tag occupies the low two bits). */
#define NPL_FIXNUM_MIN (-(INT64_C(1) << 61))
#define NPL_FIXNUM_MAX ((INT64_C(1) << 61) - 1)

/* ---- Boxed value tags ---- */
#define BOX_PAIR    0
#define BOX_STRING  1
#define BOX_VECTOR  2
#define BOX_SYMBOL  3
#define BOX_CLOSURE 4
#define BOX_FLOAT   5
#define BOX_BYTEVECTOR 6
#define BOX_VALUES  7
#define BOX_WIND_FRAME 8
#define BOX_WIND_TRANSITION 9
#define BOX_HANDLER_FRAME 10
#define BOX_RAISE_CONTEXT 11
#define BOX_PARAMETER 12
#define BOX_PARAMETER_BINDING 13
#define BOX_PARAMETER_CONTEXT 14
#define BOX_PROMISE 15
#define BOX_PROMISE_CONTEXT 16
#define BOX_PORT 17
#define BOX_EOF 18
#define BOX_BIGNUM 19
#define BOX_RATIONAL 20
#define BOX_COMPLEX 21
#define BOX_RECORD 22   /* NplVector layout: data[0] = type, data[1..] = fields */
#define BOX_STRING_DATA 23  /* out-of-line wide string characters (string.c) */
#define BOX_POINTER 24  /* C address (ffi.c); references an ffi block */
#define BOX_HASHTABLE 25  /* NplHashTable (hashtable.c) */
#define BOX_FFI_BLOCK 26 /* FfiBlock shared by an allocation and its views */
/* T2 (SRFI 18) objects; layouts live in runtime/thread-sched.h. */
#define BOX_THREAD 27
#define BOX_MUTEX 28
#define BOX_CONDVAR 29
#define BOX_TIME 30
#define BOX_THREAD_EXCEPTION 31
/* SRFI 18: a call/cc continuation's saved dynamic environment. */
#define BOX_DYNAMIC_CONTEXT 32
/* a virtual thread's one-shot scheduler continuation and state. */
#define BOX_VIRTUAL_THREAD 33
/* SRFI 88 keyword objects; NplString layout, interned separately from symbols. */
#define BOX_KEYWORD 34
/* T3 (SRFI 230): opaque atomic-domain objects. Flags and fixnum boxes
 * carry no managed edges; plain boxes have one and pairs two. */
#define BOX_ATOMIC_FLAG 35
#define BOX_ATOMIC_BOX 36
#define BOX_ATOMIC_FXBOX 37
#define BOX_ATOMIC_PAIR 38
/* a first-class parameterization snapshot (current binding chain). */
#define BOX_PARAMETERIZATION 39
/* A semantic prompt frame (runtime dynamic context, shared by compiler
 * and evaluator call/cc). */
#define BOX_PROMPT_FRAME 40
/* A compiler-emitted continuation segment. A segment wraps the local CPS
 * continuation closure and records its semantic parent frame. The frontend
 * emits one at every non-direct user procedure call boundary; the chain is
 * captured by NplDynamicContext and is the shared representation for prompt
 * delimiters, barrier identity and continuation marks. */
#define BOX_CONTINUATION_SEGMENT 41
/* B graft packet: invoke a continuation's prefix by calling a procedure
 * instead of delivering the transferred values. */
#define BOX_CONTINUATION_GRAFT 42
/* A user-visible continuation object. Its metadata lives in the runtime,
 * so continuations created by the compiled program and by an evaluated
 * library instance are shareable and inspectable across that boundary. */
#define BOX_CONTINUATION 43
/* A default prompt tag singleton (runtime-installed root prompt). */
#define BOX_PROMPT_TAG 44
/* B0 pending root-abort activation: prompt, default handler and objects. */
#define BOX_ROOT_ABORT 45
/* parameterization mapping cell and opaque thread local. */
#define BOX_PARAMETER_CELL 46
#define BOX_THREAD_LOCAL 47
#define BOX_CAPTURED_STACK 48
/* Root completion protocol selected by npl_default_prompt_set_root. */
#define NPL_PROMPT_ROOT_NONE 0
#define NPL_PROMPT_ROOT_PROGRAM 1
#define NPL_PROMPT_ROOT_NATIVE 2
#define NPL_PROMPT_ROOT_VIRTUAL 3

#include "npl-flags.h"
#define IMM_CHAR_TAG 14

/* ---- Immediate values ---- */
#define IMM_NIL     0
#define IMM_TRUE    1
#define IMM_FALSE   2
/* Result of procedures whose value R7RS leaves unspecified (vector-set!,
 * display, one-armed if, set!, ...). 3 is unusable: (3 << 2) | TAG_IMM
 * equals IMM_CHAR_TAG, the encoding of #\x0. */
#define IMM_UNSPECIFIED 4

/* ---- Boxed value header ---- */
typedef struct {
    uint32_t tag;      /* BOX_PAIR, BOX_STRING, etc. */
    uint32_t flags;    /* NPL_FLAG_* bits */
} NplHeader;

/* ---- Pair (16-byte headerless BIBOP cell) ---- */
typedef struct {
    NplVal car;
    NplVal cdr;
} NplPair;

/* ---- String ----
 * Layout is private to string.c (narrow bytes or wide code points); length
 * counts characters of the inline data. Use the string.c accessors. */
typedef struct {
    NplHeader header;
    uint32_t length;
    uint32_t capacity;
    char data[];  /* flexible array member */
} NplString;

/* ---- Symbol — same layout as string (tag BOX_SYMBOL) ---- */
typedef NplString NplSymbolLike;

/* ---- Vector ---- */
typedef struct {
    NplHeader header;
    uint32_t length;
    uint32_t capacity;
    NplVal data[];  /* flexible array member */
} NplVector;

typedef struct {
    NplHeader header;
    uint32_t length;
    uint32_t capacity;
    uint8_t data[];
} NplBytevector;

typedef struct {
    NplHeader header;
    uint32_t count;
    uint32_t capacity;
    NplVal data[];
} NplValues;

typedef struct {
    NplHeader header;
    NplVal parent;
    NplVal before;
    NplVal after;
    /* SRFI 18: the dynamic environment in effect in this extent, captured at
 * push time. A transfer reinstalls it before each before/after thunk.
 * extent_key is this parameterize's frames vector, or nil for a plain
 * dynamic-wind; it is the key into the per-thread extent mapping. */
    NplVal handler;
    NplVal parameters;
    /* the prompt chain and semantic segment of this extent. A wind
 * transfer reinstalls them before each before/after thunk, so a thunk
 * that captures or aborts observes the extent's own prompt environment. */
    NplVal prompts;
    NplVal prompt_splices;
    NplVal parameterization;
    NplVal segment;
    /* evaluator mark-scope frame in this extent. */
    NplVal marks;
    NplVal extent_key;
    uint64_t id;
} NplWindFrame;

/* Saved dynamic environment of a captured continuation (SRFI 18/T4). It
 * carries wind, handler, parameter, prompt and current-segment chains. The
 * source thread's initial handler frame is recorded so a transfer can
 * resolve it against the invoking thread instead of reusing a jmp_buf. */
typedef struct {
    NplHeader header;
    NplVal wind;
    NplVal handler;
    NplVal parameters;
    /* ordinary parameter cell mapping current at capture. */
    NplVal parameter_cells;
    NplVal prompts;
    NplVal prompt_overrides;
    /* activation-local composable prompt splices and the installed
 * parameterization snapshot. Both are part of the dynamic environment. */
    NplVal prompt_splices;
    NplVal parameterization;
    NplVal segment;
    /* effective evaluator mark-scope frame at capture. */
    NplVal marks;
    NplVal source_initial_handler;
} NplDynamicContext;

/* SRFI 230 atomic objects. The atomic-domain lock in atomic.c makes the
 * updates indivisible; the fields are ordinary NplVal storage so the
 * collector visits pointer contents. */
typedef struct {
    NplHeader header;
    int value;                 /* 0 = clear, nonzero = set */
} NplAtomicFlag;

typedef struct {
    NplHeader header;
    NplVal value;
} NplAtomicBox;

typedef struct {
    NplHeader header;
    int64_t value;             /* raw fixnum value, always in NPL fixnum range */
} NplAtomicFxbox;

typedef struct {
    NplHeader header;
    NplVal first;
    NplVal second;
} NplAtomicPair;

typedef struct {
    NplHeader header;
    uint32_t exit_count;
    uint32_t exit_index;
    uint32_t entry_count;
    uint32_t entry_index;
    NplVal target;
    NplVal target_handler;
    NplVal continuation;
    NplVal value;
    NplVal entering;
    /* SRFI 18: nil for a legacy (pre-relay) transfer; otherwise the captured
 * context driving per-thunk environment restoration. */
    NplVal context;
    NplVal target_parameters;
    NplVal target_prompts;
    NplVal target_prompt_overrides;
    NplVal target_prompt_splices;
    NplVal target_parameterization;
    NplVal target_segment;
    NplVal target_marks;
    /* (src-binding . localized-copy) map for this transfer. A binding shared
 * by a destination chain and a wind frame must resolve to ONE node, so a
 * parameter-set! in a before thunk is visible to the continuation body. */
    NplVal cache;
    NplVal frames[];
} NplWindTransition;

typedef struct {
    NplHeader header;
    NplVal parent;
    NplVal procedure;
} NplHandlerFrame;

typedef struct {
    NplHeader header;
    NplVal frame;
    NplVal continuation;
    NplVal value;
    uint32_t continuable;
    uint32_t reserved;
} NplRaiseContext;

/* parameter kinds. Legacy objects keep the SRFI 18/SRFI 39
 * per-thread copy-on-write binding chain. Ordinary SRFI 226 parameters use
 * shared cells in the current parameterization. Thread parameters use an
 * inheritable per-logical-thread cell. */
#define NPL_PARAMETER_LEGACY 0
#define NPL_PARAMETER_ORDINARY 1
#define NPL_PARAMETER_THREAD 2

typedef struct {
    NplHeader header;
    NplVal converter;
    NplVal value;                 /* initial value (never mutated) */
    uint32_t kind;
    uint32_t reserved;
} NplParameter;

/* A mutable value cell in a parameterization mapping. Ordinary parameter
 * cells are shared by every thread that installs the same parameterization;
 * thread parameter cells belong to one logical thread's cell table. */
typedef struct {
    NplHeader header;
    NplVal value;
} NplParameterCell;

/* SRFI 226 thread-local component. Cells live in the per-logical-thread
 * table; an inheritable local also seeds the table of a newly created
 * thread from its creator's current value. */
typedef struct {
    NplHeader header;
    NplVal value;                 /* initial value for new cells */
    uint32_t inheritable;
    uint32_t reserved;
} NplThreadLocal;

typedef struct {
    NplHeader header;
    NplVal parent;
    NplVal parameter;
    NplVal cell;                /* shared by reparented local nodes */
    /* Logical thread that created this binding. A thread may mutate a
 * binding it owns in place (continuation re-entry semantics); a binding
 * owned by another thread must be shadowed by a fresh copy instead of
 * written, so parameter-set! cannot leak across threads . */
    uintptr_t owner;
} NplParameterBinding;

typedef struct {
    NplHeader header;
    NplVal parameter;
    NplVal continuation;
    uint32_t update;
    uint32_t reserved;
} NplParameterContext;

/* A parameterization owns ordinary cells, or references their mapping when
 * capturing legacy/thread state. Derived mappings use previous as their
 * enclosing mapping; private enter/leave tokens use it as the restore target. */
typedef struct {
    NplHeader header;
    NplVal bindings;
    NplVal cells;
    NplVal mapping;             /* nil for a mapping owner */
    /* Thread parameters bound by a parameterize extent (not values: those
 * are per logical thread and localized on entry). */
    NplVal thread_parameters;
    /* (thread-parameter . cell) entries belonging to the creating logical
 * thread. Reinstalling the snapshot on that same thread restores them;
 * another thread keeps its own cells. */
    NplVal thread_cells;
    /* Enclosing mapping for overrides; caller state for a restore token. */
    NplVal previous;
    /* Logical thread that created the mapping. It decides whether a
 * captured thread-parameter cell table belongs to this thread. */
    uintptr_t owner;
    /* 1 for the per-thread initial parameterization. A new thread inherits
 * an explicitly installed parameterization but gets a fresh root one, so
 * a temporary top-level mutation is not visible to the child. */
    uint32_t root;
    uint32_t legacy_count;      /* nodes introduced by this extent */
} NplParameterization;

/* A prompt segment/frame. The frame chain is part of the runtime dynamic
 * context, so a captured call/cc reinstates the same semantic prompt frames
 * on the invoking thread. escape/return values are NPL closures; the
 * per-thread prompt_overrides list carries a one-shot meta-continuation for
 * a same-thread composable/non-composable invocation. */
typedef struct {
    NplHeader header;
    NplVal tag;
    NplVal handler;
    NplVal escape;
    NplVal return_;
    NplVal parent;
    /* Synchronization point where the prompt was installed. The captured
 * prefix is an end segment at this frame; barrier frames use identity in
 * the captured/current prompt chain to reject inward jumps. */
    NplVal origin;
    /* captured root environment for the runtime default prompt. The
 * root abort path transfers here before running the default handler, so
 * the handler observes the root parameters/handlers/prompts and every
 * intervening dynamic-wind has already been unwound. */
    NplVal root_context;
    NplVal root_target;
    uint32_t barrier;
    uint32_t root;
    uint32_t root_kind;
} NplPromptFrame;

/* Local CPS continuation plus persistent semantic frame. closure is the
 * ordinary CPS continuation; parent is the segment of the continuation that
 * receives this frame's result. Segments are immutable: multi-shot and
 * concurrent invocations share them. origin_prompt snapshots the nearest
 * enclosing prompt at creation. */
typedef struct {
    NplHeader header;
    NplVal closure;
    NplVal parent;
    NplVal origin_prompt;
    /* persistent continuation-mark metadata for this semantic frame.
 * The list is (key . value) in most-recent-first order with one entry per
 * key (object identity). A copy-on-write update creates a new segment with
 * the same id, so a tail mark replaces metadata without growing the
 * frame; snapshots and multi-shot continuations keep the old list. */
    NplVal marks;
    uint64_t id;
    uint64_t depth; /* immutable parent chain; a root has depth 1 */
} NplContinuationSegment;

/* A graft carries a procedure and its argument list through the ordinary
 * continuation-transfer path. The captured continuation calls the procedure
 * with its saved successor as the continuation. */
typedef struct {
    NplHeader header;
    /* procedure == nil means "deliver arguments as values to the captured
 * successor"; otherwise call procedure with arguments there. */
    NplVal procedure;
    NplVal arguments;
    /* When prompt is non-nil, install an one-shot override after the wind
 * transfer has reinstated the target dynamic environment. */
    NplVal prompt;
    NplVal target;
    /* invoking continuation's prompt chain, spliced onto the captured
 * prefix for a composable call-in; nil for non-composable. */
    NplVal splice;
} NplContinuationGraft;

/* state carried through the root wind transfer. The handler runs
 * after the transfer has installed the captured root dynamic environment. */
typedef struct {
    NplHeader header;
    NplVal prompt;
    NplVal handler;
    NplVal arguments;
} NplRootAbort;

/* A callable continuation wrapper shared by every library instance. The
 * procedure field is the ordinary Scheme wrapper; graft is the call-in entry;
 * prompts is the captured prompt prefix and kind is 'composable or
 * 'non-composable. */
typedef struct {
    NplHeader header;
} NplPromptTag;

typedef struct {
    NplHeader header;
    NplVal procedure;
    NplVal kind;
    NplVal origin;
    NplVal tag;
    NplVal prompts;
    NplVal graft;
    /* the semantic frame chain at capture time (immutable snapshot for
 * continuation-marks). */
    NplVal segment;
    NplVal prompt_splices;
} NplContinuation;

typedef struct {
    NplHeader header;
    uint32_t state;
    uint32_t reserved;
    NplVal value;
} NplPromise;

typedef struct {
    NplHeader header;
    NplVal root;
    NplVal current;
    NplVal continuation;
} NplPromiseContext;

typedef struct {
    NplHeader header;
    FILE *stream;
    NplVal buffer;
    uint32_t mode;
    uint32_t position;
    uint32_t length;
    uint32_t pushed;        /* bytes in pushback (stream ports) */
    uint32_t read_fold_case;     /* #!fold-case state for this port */
    uint32_t read_keyword_colon; /* #!colon-keyword state (srfi-88 alias) */
    uint32_t read_neoteric;      /* #!curly-infix neoteric forms */
    uint8_t pushback[8];    /* read-ahead bytes, consumed first (io.c): at
 most one character of lookahead plus the
 tail of one invalid UTF-8 sequence */
} NplPort;

typedef struct {
    NplHeader header;
} NplEof;

/* A compiled lambda's captured values are stored in the closure itself
 * (npl_make_flat_closure); its environment is then the closure, so compiled
 * code reads capture i at a fixed offset (byte 48 + 8i). Runtime and FFI
 * closures have no captures and an arbitrary environment value. direct:
 * the lambda's direct entry (.agents/archive/design/design-calls.md C3), which takes the
 * closure's arguments without the continuation and returns the value;
 * NULL for every other closure. The collector does not visit it. Every
 * closure has one extra trailing slot at captures[capture_count] for an
 * optional display name (npl_closure_set_name); captures still begin at
 * byte 48, so compiled capture offsets are unchanged. */
typedef struct {
    NplHeader header;
    NplGenericFunction function;
    NplVal environment;
    int64_t arity;
    int64_t capture_count;
    NplGenericFunction direct;
    NplVal captures[];
} NplClosure;

/* ---- Float ---- */
typedef struct {
    NplHeader header;
    double value;
} NplFloat;

typedef struct {
    NplHeader header;
    NplVal real;
    NplVal imag;
} NplComplex;

typedef struct {
    NplHeader header;
    int32_t sign;
    uint32_t count;
    uint32_t capacity;
    uint32_t limbs[];
} NplBigint;

/* Shared state for a foreign-alloc block and every view of it. The owner
 * and views hold this object in their pointer box; the collector keeps it
 * alive, and freeing the owner flips live to 0. A fresh block is allocated
 * for every foreign-alloc, so an old view cannot revive when malloc reuses
 * the address. */
typedef struct {
    NplHeader header;
    void *base;
    size_t size;
    int live;
} NplFfiBlock;

/* A C address from a foreign call. External addresses have block = nil and
 * unknown size; foreign-alloc owners and views share an NplFfiBlock. */
typedef struct {
    NplHeader header;
    void *address;   /* current address (may be base + offset) */
    void *base;      /* allocation base, for pointer+offset views */
    size_t size;     /* remaining bytes, meaningful when sized */
    size_t offset;   /* address - base */
    int sized;       /* size/remaining length is known */
    int owned;       /* base was allocated by foreign-alloc */
    NplVal block;    /* BOX_FFI_BLOCK or nil */
} NplPointer;

/* SRFI 125 hash table (hashtable.c): open addressing with linear probing
 * over entries, a vector of capacity triples (hash key value). The hash
 * slot is #f for an empty slot, #t for a deleted one, and the key's hash
 * as a fixnum otherwise. The NPL_FLAG_LITERAL bit marks an immutable
 * table. */
typedef struct {
    NplHeader header;
    uint32_t kind;          /* NPL_HASH_EQ ... NPL_HASH_GENERAL */
    uint32_t count;         /* live associations */
    uint32_t used;          /* live and deleted slots */
    uint32_t capacity;      /* slots, a power of two */
    uint32_t cursor;        /* hash-table-pop! scan position */
    uint32_t hash_epoch;
    NplVal entries;
    NplVal equivalence;     /* NPL_HASH_EQUAL, NPL_HASH_GENERAL: the predicate */
    NplVal hash;            /* NPL_HASH_GENERAL: the hash procedure */
} NplHashTable;

#define NPL_HASH_EQ 0
#define NPL_HASH_EQV 1
#define NPL_HASH_EQUAL 2
#define NPL_HASH_STRING 3
#define NPL_HASH_GENERAL 4

/* Reduced exact fraction; denominator > 1 and numerator is nonzero. */
typedef struct {
    NplHeader header;
    NplVal numerator;
    NplVal denominator;
} NplRational;

/* ---- Constructor/destructor macros ---- */

static inline NplVal npl_fixnum(int64_t v) {
    return (NplVal)((uint64_t)v << 2) | TAG_FIXNUM;
}

static inline int64_t npl_fixnum_value(NplVal v) {
    return ((int64_t)v) >> 2;
}

static inline NplVal npl_nil(void) {
    return (NplVal)(IMM_NIL << 2) | TAG_IMM;
}

static inline NplVal npl_true(void) {
    return (NplVal)(IMM_TRUE << 2) | TAG_IMM;
}

static inline NplVal npl_false(void) {
    return (NplVal)(IMM_FALSE << 2) | TAG_IMM;
}

static inline NplVal npl_unspecified(void) {
    return (NplVal)(IMM_UNSPECIFIED << 2) | TAG_IMM;
}

static inline int npl_is_fixnum(NplVal v) {
    return (v & 3) == TAG_FIXNUM;
}

static inline int npl_is_char(NplVal v) {
    return (v & 0xff) == IMM_CHAR_TAG;
}

static inline NplVal npl_char(uint32_t codepoint) {
    return ((NplVal)codepoint << 8) | IMM_CHAR_TAG;
}

static inline uint32_t npl_char_value(NplVal v) {
    return (uint32_t)(v >> 8);
}

static inline int npl_is_ptr(NplVal v) {
    return (v & 3) == 1;
}

static inline int npl_is_pair(NplVal v) {
    return (v & 7) == TAG_PAIR;
}

static inline int npl_is_boxed(NplVal v) {
    return (v & 7) == TAG_BOXED;
}

static inline int npl_is_nil(NplVal v) {
    return v == npl_nil();
}

static inline int npl_is_true(NplVal v) {
    return v == npl_true();
}

static inline int npl_is_false(NplVal v) {
    return v == npl_false();
}

static inline NplHeader *npl_header(NplVal v) {
    return (NplHeader *)(v & ~(NplVal)7);
}

static inline NplVal npl_make_pair_val(NplPair *p) {
    return (NplVal)(uintptr_t)p | TAG_PAIR;
}

static inline NplVal npl_make_boxed_val(void *p) {
    return (NplVal)(uintptr_t)p | TAG_BOXED;
}

/* Atomic header flag helpers: header->flags can be updated concurrently by
 * mutators (string promotion, literal freezing, write barriers) and must
 * never use plain non-atomic RMW outside fresh object initialization. */
static inline uint32_t npl_header_flags_load(const NplHeader *header) {
    return __atomic_load_n(&header->flags, __ATOMIC_RELAXED);
}

static inline uint32_t npl_header_set_flag(NplHeader *header, uint32_t bit) {
    return __atomic_fetch_or(&header->flags, bit, __ATOMIC_RELEASE);
}

static inline uint32_t npl_header_clear_flag(NplHeader *header, uint32_t bit) {
    return __atomic_fetch_and(&header->flags, ~bit, __ATOMIC_RELAXED);
}

static inline int npl_header_is_immutable(const NplHeader *header) {
    return (npl_header_flags_load(header) & NPL_FLAG_LITERAL) != 0;
}

void npl_gc_remember_internal(NplHeader *object);
size_t npl_gc_remembered_count(void);
void npl_gc_write_barrier_value(NplVal holder, NplVal value);
/* Pointer store from a multi-writer atomic critical section. Performs the
 * flag checks and lock-free append to the calling thread's remembered set
 * (merged at STW). No poll may run while the caller holds an atomic-domain
 * lock; the store and remembered-set append are separate operations ordered
 * by STW safepoints. */
void npl_gc_write_barrier_atomic(void *object, NplVal value);
/* Every NplVal field of a heap object, for marking and verification. */
typedef void (*NplChildVisitor)(NplVal value);
void npl_gc_visit_children_internal(NplHeader *header, NplChildVisitor visit);

/* Write barrier: call after storing value into a field of an existing heap
 * object. Stores into an object the same function just allocated, before
 * any further allocation, need none. Only objects explicitly marked with
 * NPL_FLAG_STATIC skip the slow path alongside old objects; young
 * heap-frozen NPL_FLAG_LITERAL objects (and any data-segment literal without
 * NPL_FLAG_STATIC) still trigger the barrier. */
int npl_gc_is_young_value_internal(NplVal value);
void npl_gc_pair_write_barrier_internal(NplPair *pair, NplVal value);

static inline void npl_gc_write_barrier(void *object, NplVal value) {
    NplHeader *holder = (NplHeader *)object;
    uint32_t hflags = __atomic_load_n(&holder->flags, __ATOMIC_RELAXED);
    if ((hflags & (NPL_FLAG_OLD | NPL_FLAG_REMEMBERED)) == NPL_FLAG_OLD &&
        npl_is_ptr(value) &&
        npl_gc_is_young_value_internal(value))
        npl_gc_remember_internal(holder);
}

static inline void npl_gc_pair_write_barrier(NplPair *pair, NplVal value) {
    if (npl_is_ptr(value))
        npl_gc_pair_write_barrier_internal(pair, value);
}

/* parameter cells and legacy bindings can be read by another thread's
 * continuation transfer while their owner mutates them. A pointer-sized
 * acquire/release load/store is the compatible synchronization boundary,
 * followed by npl_gc_write_barrier_atomic (which appends to the calling
 * thread's remembered set without taking the heap lock; merged at STW). */
static inline NplVal npl_parameter_value_load(NplVal *slot)
{
    return (NplVal)__atomic_load_n(slot, __ATOMIC_ACQUIRE);
}

static inline void npl_parameter_value_store(void *object, NplVal *slot,
                                             NplVal value)
{
    __atomic_store_n(slot, value, __ATOMIC_RELEASE);
    npl_gc_write_barrier_atomic(object, value);
}

static inline NplPair *npl_pair_ptr(NplVal v) {
    return (NplPair *)(v & ~(NplVal)7);
}

static inline uint32_t npl_box_tag(NplVal v) {
    return npl_header(v)->tag;
}

typedef struct {
#if defined(__aarch64__)
    uint64_t regs[13];
    uint64_t fpregs[8];
#else
    uint64_t rbx, rbp, r12, r13, r14, r15, rsp, rip;
#endif
} NplFiberRegs;

typedef struct {
    NplHeader header;
    NplFiberRegs regs;
    uintptr_t orig_stack_top, saved_stack_limit;
    size_t used_bytes;
    NplVal stack_bv;
    NplVal wind, handler, parameters, prompts, prompt_overrides;
    NplVal prompt_splices, parameterization, parameter_cells;
    NplVal thread_cells, default_prompt, marks;
    void *saved_tail_context, *saved_tail_buffers, *saved_sync_frame;
    void *saved_handle_scope;
    NplVal handles;
    uint64_t thread_id;
    int saved_escape_depth, root_base, local_roots, handle_base;
    uintptr_t roots[];
} NplCapturedStack;

#endif /* NPL_VALUE_H */
