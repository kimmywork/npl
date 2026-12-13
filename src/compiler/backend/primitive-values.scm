; Registered primitives as first-class values.
;
; A registered primitive used as a value (for example (map car xs)) becomes a
; closure over a wrapper function generated once per program. The wrapper
; follows the CPS closure ABI: argv holds the arguments followed by the
; continuation; it applies the primitive through the ordinary emission path
; and sends the result to the continuation. Control-transfer names (values,
; call/cc, dynamic-wind, raise, ...) are not table rows; (scheme base)
; defines those as ordinary procedures.

; Largest argument count beyond the minimum that an unbounded inline
; primitive accepts when called through its value form.
(define PRIMITIVE-VALUE-SPREAD 6)

; A wrapper is named by its row's C symbol, which is unique in the table, so
; the name does not depend on row order (moving rows out of the table leaves
; emitted SSA unchanged). Rows without a C symbol (+, null?, exit, ...) use
; the sanitized row name under a separate prefix. sanitize escapes every _,
; so neither form can equal a sanitized user function name.
(define (primitive-wrapper-symbol name)
  (let ((symbol (primitive-row-symbol (primitive-row name))))
    (if (> (string-length symbol) 0)
        (string-append "_npl_prim_" symbol)
        (string-append "_npl_op_" (sanitize name 0 "")))))

; Closure arity in the runtime convention, counting the continuation:
; n >= 0 exact, -(m + 1) for at least m.
(define (primitive-closure-arity row)
  (let ((required (primitive-row-required row))
        (optional (primitive-row-optional row)))
    (if (= optional 0)
        (+ required 1)
        (- 0 (+ required 2)))))

(define (primitive-closure name)
  (if (not (assigned-name? name (cell-get PRIMITIVE-VALUES)))
      (cell-set! PRIMITIVE-VALUES (cons name (cell-get PRIMITIVE-VALUES))))
  (label-ref-op
    (intern-static-closure
      (string-append "p:" name)
      (primitive-wrapper-symbol name)
      (primitive-closure-arity (primitive-row name))
      name
      #t)))

; Operand temporaries for argv[0..count-1] as core symbol references.
(define (primitive-wrapper-operands index count env)
  (if (= index count)
      (cons () env)
      (let ((name (string-append "_npl_prim_argument_"
                                 (number->string index))))
        (let ((rest (primitive-wrapper-operands
                      (+ index 1) count
                      (env-extend-value env name (load-argv index)))))
          (cons (cons (control-symbol name) (car rest)) (cdr rest))))))

(define (primitive-wrapper-call name count)
  (let ((bound (primitive-wrapper-operands 0 count ())))
    (let ((value (route-call name (car bound) (cdr bound))))
      (let ((argv (argv-op (cons value ()))))
        (func-line
          (string-append "call $npl_tail_request_closure(l "
                         (load-argv count) ", l 1, l " argv ")"))
        (func-line "ret 2")))))

; Fixed-arity wrappers know their operand count; optional and variadic ones
; dispatch on argc for each count the primitive accepts.
(define (primitive-wrapper-dispatch name count last)
  (if (> count last)
      (begin
        (func-line "call $npl_wrong_argument_count(l %npl_argc)")
        (func-line "ret 2"))
      (let ((this-label (new-label)) (next-label (new-label))
            (test (new-tmp)))
        (func-line (string-append test " =w ceql %npl_argc, "
                                  (number->string (+ count 1))))
        (func-line (string-append "jnz " test ", " this-label ", " next-label))
        (func-line this-label)
        (primitive-wrapper-call name count)
        (func-line next-label)
        (primitive-wrapper-dispatch name (+ count 1) last))))

; Variadic `count` primitives take (argc, argv) directly: pass the closure's
; argv minus the trailing continuation, so any argument count works.
(define (emit-primitive-count-wrapper row)
  (let ((count (new-tmp)) (value (new-tmp)))
    (func-line (string-append count " =l sub %npl_argc, 1"))
    (func-line (string-append value " =l call $" (primitive-row-symbol row)
                              "(l " count ", l %npl_argv)"))
    (let ((argv (argv-op (cons value ()))))
      (func-line
        (string-append "call $npl_tail_request_closure(l "
                       (load-last-argv) ", l 1, l " argv ")"))
      (func-line "ret 2"))))

(define (emit-primitive-wrapper name)
  (let ((row (primitive-row name)))
    (func-line
      (string-append "function l $" (primitive-wrapper-symbol name)
                     "(l %npl_env, l %npl_argc, l %npl_argv) {"))
    (func-line "@start")
    (let ((required (primitive-row-required row))
          (optional (primitive-row-optional row)))
      (cond
        ((= optional 0) (primitive-wrapper-call name required))
        ((> optional 0)
         (primitive-wrapper-dispatch name required (+ required optional)))
        ((string=? (primitive-row-kind row) "count")
         (emit-primitive-count-wrapper row))
        ((string=? name "apply")
         ; argv is already procedure, arguments..., list, continuation
         (func-line "call $npl_apply_tail(l %npl_argc, l %npl_argv)")
         (func-line "ret 2"))
        ; Unbounded inline arithmetic and comparisons (+ < ...): dispatch on
        ; argc up to a fixed bound; (scheme base) re-exports library
        ; procedures for user code, so only internal fast paths reach here.
        (else
         (primitive-wrapper-dispatch name required
                                     (+ required PRIMITIVE-VALUE-SPREAD)))))
    (func-line "}")))

(define (emit-primitive-wrappers names)
  (if (null? names)
      0
      (begin
        (emit-primitive-wrapper (car names))
        (emit-primitive-wrappers (cdr names)))))
