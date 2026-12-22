; Inline primitives (.agents/archive/design/design-data.md sections 1 and 2): the type test
; and the memory access are emitted in place; the runtime function is called
; only on the failing branch, where it raises the same error object as
; before.
;
; Layout (runtime/npl.h): a heap value is its address | 1. The header's
; first word is the box tag (BOX_PAIR 0, BOX_VECTOR 2, BOX_RECORD 22); a
; pair's car and cdr are the words at 8 and 16; a vector's length is the
; 32-bit word at 8 and its elements start at 16. Offsets below are from the
; tagged value, so they subtract the 1.

; jnz to ok when op is a heap object whose box tag is tag; fail otherwise.
(define (emit-box-test op tag ok fail)
  (let ((low (new-tmp)) (is-pointer (new-tmp)) (on-pointer (new-label)))
    (func-line (string-append low " =l and " op ", 7"))
    (func-line (string-append is-pointer " =w ceql " low ", 5"))
    (func-line (string-append "jnz " is-pointer ", " on-pointer ", " fail))
    (func-line on-pointer)
    (let ((address (new-tmp)) (header (new-tmp)) (match (new-tmp)))
      (func-line (string-append address " =l sub " op ", 5"))
      (func-line (string-append header " =w loadw " address))
      (func-line (string-append match " =w ceqw " header ", " tag))
      (func-line (string-append "jnz " match ", " ok ", " fail)))))

(define (field-address op offset)
  (let ((address (new-tmp)))
    (func-line (string-append address " =l add " op ", "
                              (number->string (- offset 5))))
    address))

; The failing branch calls fn, which raises; its result is never used, but
; the merge needs a definition of result on every incoming edge.
(define (emit-failing-call result fn ops done)
  (func-line (string-append result " =l call $" fn "("
                            (args-join ops) ")"))
  (func-line (string-append "jmp " done)))

; Status-code error propagation (Issue #41): call fn_status(..., &out) without
; longjmping, restore exact GC root count if inside a direct entry, then raise
; the returned R7RS error record through npl_raise_record.
(define (emit-failing-call-status result fn-status ops done)
  (let ((out-slot (new-tmp)) (status (new-tmp)) (err-obj (new-tmp))
        (saved (cell-get DIRECT-SAVED-ROOTS)))
    (emit-alloc8 out-slot "8")
    (func-line (string-append status " =w call $" fn-status "("
                              (args-join (append ops (cons out-slot ())))
                              ")"))
    (func-line (string-append err-obj " =l loadl " out-slot))
    (if saved
        (func-line (string-append "call $npl_gc_restore_root_count_internal(w "
                                  saved ")"))
        0)
    (func-line (string-append "call $npl_raise_record(l " err-obj ")"))
    (func-line (string-append result " =l copy 2"))
    (func-line (string-append "jmp " done))))

; Status-code slow path that may either succeed (status == 0, result in *out)
; or fail (status != 0, R7RS error record in *out).
(define (emit-call-status result fn-status ops done)
  (let ((out-slot (new-tmp)) (status (new-tmp)) (val (new-tmp))
        (saved (cell-get DIRECT-SAVED-ROOTS))
        (on-ok (new-label)) (on-err (new-label)))
    (emit-alloc8 out-slot "8")
    (func-line (string-append status " =w call $" fn-status "("
                              (args-join (append ops (cons out-slot ())))
                              ")"))
    (func-line (string-append val " =l loadl " out-slot))
    (func-line (string-append "jnz " status ", " on-err ", " on-ok))
    (func-line on-err)
    (if saved
        (func-line (string-append "call $npl_gc_restore_root_count_internal(w "
                                  saved ")"))
        0)
    (func-line (string-append "call $npl_raise_record(l " val ")"))
    (func-line (string-append result " =l copy 2"))
    (func-line (string-append "jmp " done))
    (func-line on-ok)
    (func-line (string-append result " =l copy " val))
    (func-line (string-append "jmp " done))))

(define (inline-pair-field fn offset args env)
  (check-arity args 1 1)
  (let ((op (emit-expr (car args) env)) (result (new-tmp))
        (low (new-tmp)) (is-pair (new-tmp))
        (ok (new-label)) (fail (new-label)) (done (new-label)))
    (func-line (string-append low " =l and " op ", 7"))
    (func-line (string-append is-pair " =w ceql " low ", 1"))
    (func-line (string-append "jnz " is-pair ", " ok ", " fail))
    (func-line ok)
    (let ((addr (new-tmp)))
      (func-line (string-append addr " =l add " op ", "
                                (number->string (- offset 1))))
      (func-line (string-append result " =l loadl " addr)))
    (func-line (string-append "jmp " done))
    (func-line fail)
    (emit-failing-call-status result (string-append fn "_status") (cons op ()) done)
    (func-line done)
    result))

(define (inline-car args env) (inline-pair-field "npl_car" 0 args env))
(define (inline-cdr args env) (inline-pair-field "npl_cdr" 8 args env))

; jnz to ok when index (a tagged value) is a fixnum below the vector's
; length. One unsigned compare covers both bounds: a negative fixnum is a
; huge unsigned number.
(define (emit-index-test vector index ok fail)
  (let ((low (new-tmp)) (is-fixnum (new-tmp)) (on-fixnum (new-label)))
    (func-line (string-append low " =l and " index ", 3"))
    (func-line (string-append is-fixnum " =w ceql " low ", 0"))
    (func-line (string-append "jnz " is-fixnum ", " on-fixnum ", " fail))
    (func-line on-fixnum)
    (let ((length (new-tmp)) (tagged-length (new-tmp)) (in-range (new-tmp)))
      (func-line (string-append length " =l loaduw "
                                (field-address vector 8)))
      (func-line (string-append tagged-length " =l shl " length ", 2"))
      (func-line (string-append in-range " =w cultl " index ", "
                                tagged-length))
      (func-line (string-append "jnz " in-range ", " ok ", " fail)))))

; Address of element index (tagged: index is the element number times 4).
(define (element-address vector index)
  (let ((scaled (new-tmp)) (base (new-tmp)) (address (new-tmp)))
    (func-line (string-append scaled " =l shl " index ", 1"))
    (func-line (string-append base " =l add " vector ", 11"))
    (func-line (string-append address " =l add " base ", " scaled))
    address))

(define (inline-vector-ref args env)
  (check-arity args 2 2)
  (let ((ops (eval-args-fixed args env 2 ())))
    (let ((vector (car ops)) (index (car (cdr ops))) (result (new-tmp))
          (on-vector (new-label)) (ok (new-label)) (fail (new-label))
          (done (new-label)))
      (emit-box-test vector "2" on-vector fail)
      (func-line on-vector)
      (emit-index-test vector index ok fail)
      (func-line ok)
      (func-line (string-append result " =l loadl "
                                (element-address vector index)))
      (func-line (string-append "jmp " done))
      (func-line fail)
      (emit-failing-call-status result "npl_vector_ref_status" ops done)
      (func-line done)
      result)))

(define (inline-vector-length args env)
  (check-arity args 1 1)
  (let ((vector (emit-expr (car args) env)) (result (new-tmp))
        (ok (new-label)) (fail (new-label)) (done (new-label)))
    (emit-box-test vector "2" ok fail)
    (func-line ok)
    (let ((length (new-tmp)))
      (func-line (string-append length " =l loaduw "
                                (field-address vector 8)))
      (func-line (string-append result " =l shl " length ", 2")))
    (func-line (string-append "jmp " done))
    (func-line fail)
    (emit-failing-call-status result "npl_vector_length_status" (cons vector ()) done)
    (func-line done)
    result))

; Inline write barrier fast-path filter matching runtime/npl.h:
;   1. value must be a heap pointer (value & 3 == 1)
;   2. holder must be old and not yet remembered (hflags & 24 == 8)
;   3. value must be neither old nor static (vflags & 136 == 0)
; Only the cold path calls $npl_gc_write_barrier_value.
(define (emit-inline-write-barrier holder value done)
  (let ((vtag (new-tmp)) (is-ptr (new-tmp)) (check-holder (new-label))
        (hflags (new-tmp)) (hmasked (new-tmp)) (is-old (new-tmp))
        (slow (new-label)))
    (func-line (string-append vtag " =l and " value ", 3"))
    (func-line (string-append is-ptr " =w ceql " vtag ", 1"))
    (func-line (string-append "jnz " is-ptr ", " check-holder ", " done))
    (func-line check-holder)
    (func-line (string-append hflags " =w loaduw " (field-address holder 4)))
    (func-line (string-append hmasked " =w and " hflags ", 24"))
    (func-line (string-append is-old " =w ceqw " hmasked ", 8"))
    (func-line (string-append "jnz " is-old ", " slow ", " done))
    (func-line slow)
    (func-line (string-append "call $npl_gc_write_barrier_value(l "
                              holder ", l " value ")"))
    (func-line (string-append "jmp " done))))

; The store needs the vector to be mutable (NPL_FLAG_LITERAL = 1 in the flags
; word at offset 4) and is followed by the inline write barrier.
(define (inline-vector-set args env)
  (check-arity args 3 3)
  (let ((ops (eval-args-fixed args env 3 ())))
    (let ((vector (car ops)) (index (car (cdr ops)))
          (element (car (cdr (cdr ops))))
          (on-vector (new-label)) (mutable (new-label)) (ok (new-label))
          (fail (new-label)) (done (new-label)))
      (emit-box-test vector "2" on-vector fail)
      (func-line on-vector)
      (let ((flags (new-tmp)) (literal (new-tmp)))
        (func-line (string-append flags " =w loaduw "
                                  (field-address vector 4)))
        (func-line (string-append literal " =w and " flags ", 1"))
        (func-line (string-append "jnz " literal ", " fail ", " mutable)))
      (func-line mutable)
      (emit-index-test vector index ok fail)
      (func-line ok)
      (func-line (string-append "storel " element ", "
                                (element-address vector index)))
      (emit-inline-write-barrier vector element done)
      (func-line fail)
      (emit-failing-call-status (new-tmp) "npl_vector_set_status" ops done)
      (func-line done)
      "18")))

; Records (design-data section 2): a BOX_RECORD (22) with the NplVector
; layout whose slot 0, the first element, is the record type.  The fast path
; checks the type and the 1-based field index; an invalid call falls back to
; npl_record_ref/npl_record_set, which raise a catchable error.
(define (emit-record-test record type ok fail)
  (let ((on-record (new-label)) (slot (new-tmp)) (match (new-tmp)))
    (emit-box-test record "22" on-record fail)
    (func-line on-record)
    (func-line (string-append slot " =l loadl " (field-address record 16)))
    (func-line (string-append match " =w ceql " slot ", " type))
    (func-line (string-append "jnz " match ", " ok ", " fail))))

(define (inline-record-p args env)
  (check-arity args 2 2)
  (let ((ops (eval-args-fixed args env 2 ())))
    (let ((raw (new-tmp)) (ok (new-label)) (fail (new-label))
          (done (new-label)))
      (emit-record-test (car ops) (car (cdr ops)) ok fail)
      (func-line ok)
      (func-line (string-append raw " =w copy 1"))
      (func-line (string-append "jmp " done))
      (func-line fail)
      (func-line (string-append raw " =w copy 0"))
      (func-line done)
      (bool-from-raw raw))))

(define (inline-record-ref args env)
  (check-arity args 3 3)
  (let ((ops (eval-args-fixed args env 3 ())))
    (let ((record (car ops)) (type (car (cdr ops)))
          (index (car (cdr (cdr ops)))) (result (new-tmp))
          (on-record (new-label)) (in-range (new-label)) (positive (new-label))
          (zero (new-tmp)) (fail (new-label)) (done (new-label)))
      (emit-record-test record type on-record fail)
      (func-line on-record)
      (emit-index-test record index in-range fail)
      (func-line in-range)
      (func-line (string-append zero " =w ceql " index ", 0"))
      (func-line (string-append "jnz " zero ", " fail ", " positive))
      (func-line positive)
      (func-line (string-append result " =l loadl "
                                (element-address record index)))
      (func-line (string-append "jmp " done))
      (func-line fail)
      (emit-failing-call-status result "npl_record_ref_status" ops done)
      (func-line done)
      result)))

(define (inline-record-set args env)
  (check-arity args 4 4)
  (let ((ops (eval-args-fixed args env 4 ())))
    (let ((record (car ops)) (type (car (cdr ops)))
          (index (car (cdr (cdr ops)))) (field (car (cdr (cdr (cdr ops)))))
          (on-record (new-label)) (in-range (new-label)) (positive (new-label))
          (zero (new-tmp)) (fail (new-label)) (done (new-label)))
      (emit-record-test record type on-record fail)
      (func-line on-record)
      (emit-index-test record index in-range fail)
      (func-line in-range)
      (func-line (string-append zero " =w ceql " index ", 0"))
      (func-line (string-append "jnz " zero ", " fail ", " positive))
      (func-line positive)
      (func-line (string-append "storel " field ", "
                                (element-address record index)))
      (emit-inline-write-barrier record field done)
      (func-line fail)
      (emit-failing-call-status (new-tmp) "npl_record_set_status" ops done)
      (func-line done)
      "18")))

; Zero-check field loads emitted only after mir/types.scm proves the operand tag.
(define (inline-unsafe-car args env)
  (check-arity args 1 1)
  (let ((pair (emit-expr (car args) env))
        (address (new-tmp)) (result (new-tmp)))
    (func-line (string-append address " =l sub " pair ", 1"))
    (func-line (string-append result " =l loadl " address))
    result))

(define (inline-unsafe-cdr args env)
  (check-arity args 1 1)
  (let ((pair (emit-expr (car args) env))
        (address (new-tmp)) (result (new-tmp)))
    (func-line (string-append address " =l add " pair ", 7"))
    (func-line (string-append result " =l loadl " address))
    result))

(define (inline-unsafe-vector-length args env)
  (check-arity args 1 1)
  (let ((vec (emit-expr (car args) env))
        (len (new-tmp)) (result (new-tmp)))
    (func-line (string-append len " =l loaduw " (field-address vec 8)))
    (func-line (string-append result " =l shl " len ", 2"))
    result))

(define (inline-unsafe-bytevector-length args env)
  (check-arity args 1 1)
  (let ((bv (emit-expr (car args) env))
        (len (new-tmp)) (result (new-tmp)))
    (func-line (string-append len " =l loaduw " (field-address bv 8)))
    (func-line (string-append result " =l shl " len ", 2"))
    result))
