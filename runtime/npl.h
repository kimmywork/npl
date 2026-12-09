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

/* ---- Tag bits (low 2 bits) ---- */
#define TAG_FIXNUM  0   /* fixnum: value in upper 62 bits */
#define TAG_PTR     1   /* pointer to boxed NplVal */
#define TAG_IMM     2   /* immediate (nil, bool, char) */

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
/* Root completion protocol selected by npl_default_prompt_set_root. */
#define NPL_PROMPT_ROOT_NONE 0
#define NPL_PROMPT_ROOT_PROGRAM 1
#define NPL_PROMPT_ROOT_NATIVE 2
#define NPL_PROMPT_ROOT_VIRTUAL 3

/* Static (data-segment) literal: immortal, never swept by GC, immutable. */
#define NPL_FLAG_LITERAL 1
/* Strings (string.c): 32-bit characters; characters in an out-of-line wide
 * buffer whose pointer is the first data word. */
#define NPL_FLAG_WIDE 2
#define NPL_FLAG_OUT_OF_LINE 4
/* Generations (alloc.c): an object that survived a collection is old; an
 * old object in the remembered set may point to young objects. Static
 * (data-segment) objects carry NPL_FLAG_LITERAL instead of NPL_FLAG_OLD and
 * are skipped by the write barrier alongside old objects. */
#define NPL_FLAG_OLD 8
#define NPL_FLAG_REMEMBERED 16
/* Handler frames (control.c): the thread's initial uncaught handler. A
 * captured handler chain keeps its user frames but this bottom frame is
 * resolved against the invoking thread (SRFI 18). */
#define NPL_FLAG_INITIAL_HANDLER 32
/* Opaque parameterize key: discard dead owner entries during marking. */
#define NPL_FLAG_PARAMETER_EXTENT 64
/* Heap-allocated immutable object (npl_freeze_literal, immutable hash-table,
 * default prompt tag). Unlike NPL_FLAG_LITERAL, it lives on the managed heap
 * and may be young, so write barriers must still remember stores of it. */
#define NPL_FLAG_IMMUTABLE 128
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

/* ---- Pair ---- */
typedef struct {
    NplHeader header;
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
    uint32_t reserved;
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
    return (v & 3) == TAG_PTR;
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
    return (NplHeader *)(v & ~(NplVal)3);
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
    return (npl_header_flags_load(header) &
            (NPL_FLAG_LITERAL | NPL_FLAG_IMMUTABLE)) != 0;
}

void npl_gc_remember_internal(NplHeader *object);
size_t npl_gc_remembered_count(void);
void npl_gc_write_barrier_value(NplVal holder, NplVal value);
/* Pointer store from a multi-writer atomic critical section. The flag
 * checks and remembered-set insertion happen under the heap mutex, unlike the
 * inline fast-path barrier's unlocked precheck. Lock order is always
 * atomic-domain lock -> heap lock; no poll may run while either is held. */
void npl_gc_write_barrier_atomic(void *object, NplVal value);
/* Every NplVal field of a heap object, for marking and verification. */
typedef void (*NplChildVisitor)(NplVal value);
void npl_gc_visit_children_internal(NplHeader *header, NplChildVisitor visit);

/* Write barrier: call after storing value into a field of an existing heap
 * object. Stores into an object the same function just allocated, before
 * any further allocation, need none. Static (data-segment) literals carry
 * NPL_FLAG_LITERAL and are never young, so they skip the slow path just
 * like old objects. */
static inline void npl_gc_write_barrier(void *object, NplVal value) {
    NplHeader *holder = (NplHeader *)object;
    uint32_t hflags = __atomic_load_n(&holder->flags, __ATOMIC_RELAXED);
    if ((hflags & (NPL_FLAG_OLD | NPL_FLAG_REMEMBERED)) == NPL_FLAG_OLD &&
        npl_is_ptr(value) &&
        !(__atomic_load_n(&npl_header(value)->flags, __ATOMIC_RELAXED) &
          (NPL_FLAG_OLD | NPL_FLAG_LITERAL)))
        npl_gc_remember_internal(holder);
}

/* parameter cells and legacy bindings can be read by another thread's
 * continuation transfer while their owner mutates them. A pointer-sized
 * acquire/release load/store is the compatible synchronization boundary; the
 * slow write barrier takes the heap lock (atomic-domain lock first when a
 * caller already holds it). */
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
    return (NplPair *)(v & ~(NplVal)3);
}

static inline uint32_t npl_box_tag(NplVal v) {
    return npl_header(v)->tag;
}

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
NplVal npl_read_datum(NplVal port);
NplVal npl_read_result(NplVal port);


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

#if defined(_WIN32)
void npl_win_register_slots(uintptr_t *gc_stop_ptr,
                            uintptr_t (*get_stack_limit)(void),
                            void (*set_stack_limit)(uintptr_t));
#endif

#if defined(_WIN32) && defined(NPL_RUNTIME_SHARED_DLL)
uintptr_t npl_win_get_stack_limit(void);
void npl_win_set_stack_limit(uintptr_t value);
uintptr_t *npl_win_gc_stop_ptr(void);
#define NPL_STACK_LIMIT_GET() npl_win_get_stack_limit()
#define NPL_STACK_LIMIT_SET(v) npl_win_set_stack_limit((v))
#define NPL_GC_STOP_PTR() npl_win_gc_stop_ptr()
#else
#define NPL_STACK_LIMIT_GET() (npl_stack_limit)
#define NPL_STACK_LIMIT_SET(v) (npl_stack_limit = (v))
#define NPL_GC_STOP_PTR() (&npl_gc_stop_requested)
#endif

/* Garbage collection */
void npl_gc_collect(void);
void npl_gc_maybe_collect(void);

/* ---- T1.3 stop-the-world coordinator (runtime/coordinator.c) ----
 * The coordinator lock is separate from the heap mutex: a collector never
 * waits for mutators to park while holding a mutex a mutator needs to reach
 * a safepoint. Generated polls call npl_safepoint_poll(); the collector
 * brackets mark/sweep with npl_gc_stop_world / npl_gc_start_world. */
void npl_safepoint_poll(void);
/* Live counts for the diagnostic snapshot. Read without the locks a hung
 * process may be holding. */
int npl_thread_diag_attached(void);
int npl_coordinator_diag_blocked(void);
int npl_vthread_diag_parked(void);
size_t npl_io_poller_diag_waiters(void);
/* Install whatever the NPL_STATS / NPL_PROFILE / NPL_CRASH_BACKTRACE
 * environment asks for. See runtime/diag.h. */
void npl_diag_init(void);
void npl_gc_stop_world(void);
void npl_gc_start_world(void);
void npl_gc_mark_parked_stacks(void);
void npl_heap_lock(void);
void npl_heap_unlock(void);
/* An unwrapped C call keeps GC excluded; a wrapped blocking call publishes
 * its snapshot and parks before it releases exclusion. */
void npl_gc_exclude(void);
void npl_gc_include(void);
void npl_gc_block_begin(void);
void npl_gc_block_end(void);
int npl_try_collect_lock(void);
void npl_collect_unlock(void);
void npl_gc_mark_words_internal(uintptr_t begin, uintptr_t end);
/* Subsystem and per-port locks (runtime/shared-lock.c, P1a/P1b).
 * Ports use striped per-port locks; symbol interning and FFI/directory
 * lifetimes each use their own domain lock. Every acquisition pushes onto
 * the thread's LIFO lock stack so npl_shared_release_to / release_all
 * unwinds all held locks cleanly on longjmp. */
void npl_shared_lock(void);
void npl_shared_unlock(void);
void npl_symbol_lock(void);
void npl_symbol_unlock(void);
void npl_ffi_lock(void);
void npl_ffi_unlock(void);
void npl_port_lock(NplVal port);
void npl_port_unlock(NplVal port);
int npl_shared_depth(void);
void npl_shared_release_to(int depth);
void npl_shared_release_all(void);

/* Scoped lock guards: one guard per function scope. A cleanup attribute
 * unlocks on every normal return; a primitive error's longjmp is covered by
 * npl_shared_release_all / npl_shared_release_to at the landing pad. */
static inline void npl_shared_unlock_guard(int *unused)
{
    (void)unused;
    npl_shared_unlock();
}
#define NPL_SHARED_GUARD()                                                    \
    npl_shared_lock();                                                        \
    __attribute__((cleanup(npl_shared_unlock_guard))) int npl_shared_guard_ = 0
#define NPL_FFI_GUARD()                                                       \
    npl_ffi_lock();                                                           \
    __attribute__((cleanup(npl_shared_unlock_guard))) int npl_ffi_guard_ = 0
#define NPL_PORT_GUARD(port_val)                                              \
    npl_port_lock(port_val);                                                  \
    __attribute__((cleanup(npl_shared_unlock_guard))) int npl_port_guard_ = 0

/* Cooperative cancellation, observed at the same polls. */
void npl_thread_request_cancel(void *context);
void npl_cancel_consumed(void);
int npl_thread_cancel_pending(void);

/* Register a GC root (global variable, stack slot, etc.) */
void npl_gc_root(NplVal *root);

/* Unregister a GC root */
void npl_gc_unroot(NplVal *root);

/* Get memory stats */
size_t npl_gc_allocated(void);
size_t npl_gc_threshold(void);
size_t npl_gc_live_objects(void);
size_t npl_gc_collections(void);
size_t npl_gc_minor_collections(void);
/* The young-bytes budget the next minor collection aims at. It follows the
 * survival rate of the previous one (see gc-sweep.c). */
size_t npl_gc_nursery_bytes(void);
/* Hand a detaching thread's remembered set to the collector. Heap lock held. */
void npl_gc_take_remembered_internal(NplHeader **entries, size_t count);
/* Old objects holding a young pointer outside the remembered set (a missed
 * write barrier); NPL_GC_VERIFY=1 checks this before every collection. */
size_t npl_gc_verify_barriers(int report);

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
NplVal npl_read_file(NplVal path);            /* whole file as string; aborts on error */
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
NplVal npl_get_environment_variable(NplVal name);
NplVal npl_get_environment_variables(void);
NplVal npl_file_exists(NplVal path);
NplVal npl_delete_file(NplVal path);
NplVal npl_make_temporary_directory(void);
NplVal npl_delete_directory(NplVal path);
NplVal npl_executable_path(void);
NplVal npl_try_open_file(NplVal path, NplVal kind); /* port or #f */
NplVal npl_port_parameter(NplVal kind); /* current-*-port parameter */
NplVal npl_port_fileno(NplVal port);
NplVal npl_port_from_fd(int fd, int input, int output, int textual);
NplVal npl_port_ready_p(NplVal port);     /* char-ready? (a whole character) */
NplVal npl_byte_ready_p(NplVal port);     /* u8-ready? */
NplVal npl_jiffies_per_second(void);
NplVal npl_current_jiffy(void);
NplVal npl_current_second(void);

void npl_exit(NplVal code);                   /* R7RS exit status mapping */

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
void npl_primitive_file_error(const char *who, const char *message,
                              NplVal irritant);
/* kind "posix" with the symbolic errno name as the first irritant. */
void npl_primitive_posix_error(const char *who, int code, NplVal irritant);
void npl_primitive_read_error(const char *message);
void npl_symbol_mark_roots(void);
void npl_symbol_mark_minor_roots(void);
void npl_io_init(void);

#endif /* NPL_RUNTIME_H */
