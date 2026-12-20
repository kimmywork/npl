; Decorate operands recognized by the built-in hygienic transformers. The
; original macro still owns evaluation order, short-circuiting, and hygiene.
(define PROFILE-PREDICATES (cell #f))

(define (profile-mark-predicate! form)
  (if (pair? form)
      (npl_hash_table_set (cell-get PROFILE-PREDICATES) form #t))
  form)

(define (profile-wrapper form)
  (if (pair? form) (npl_hash_table_ref (cell-get PROFILE-WRAPPERS) form #f) #f))

(define (profile-wrap-operand operand proc)
  (let ((form (cons (datum-symbol "%profile-operand") (cons operand ()))))
    (npl_hash_table_set (cell-get PROFILE-WRAPPERS) form proc)
    form))

(define (profile-builtin-kind transformer names)
  (if (null? names)
      #f
      (if (eq? transformer
                (lookup-macro-binding (datum-symbol (car names)) (cell-get LIBRARY-PRIMITIVE-MACROS)))
          (car names)
          (profile-builtin-kind transformer (cdr names)))))

(define (profile-operand-test operand fallback kind)
  (let* ((span (or (profile-span operand) fallback))
         (site (profile-new-site span (string-append "?" kind) (vector-ref span 3) 2)))
    (profile-wrap-operand (profile-mark-predicate! operand)
      (lambda (value) (list (datum-symbol "npl_profile_test") site value)))))

(define (profile-wrap-arm operand branch arm)
  (profile-wrap-operand operand
    (lambda (value)
      (list (datum-symbol "%profile-enter")
            (list (datum-symbol "npl_profile_arm") branch arm)
            value))))

(define (profile-when-use expression span kind)
  (let ((test (car (cdr expression)))
        (branch (profile-new-site span kind (vector-ref span 3) 2)))
    (cons (car expression)
      (cons (profile-wrap-operand (profile-operand-test test span "test")
              (lambda (value) (list (datum-symbol "npl_profile_test") branch value)))
            (cdr (cdr expression))))))

(define (profile-atomic? expr)
  (or (not (pair? expr)) (datum-symbol? expr) (datum-true? expr) (datum-false? expr)
      (datum-char? expr) (datum-string? expr) (datum-vector? expr) (datum-bytevector? expr)
      (datum-keyword? expr)))

(define (profile-logical-operands operands span kind test?)
  (if (null? operands)
      ()
      (let* ((x (car operands))
             (rest (cdr operands))
             (test-here (or test? (not (null? rest)) (profile-atomic? x))))
        ; Wrapping an application in the final, potentially tail operand
        ; would turn a proper tail call into a call with pending work.
        (cons (if test-here (profile-operand-test x span kind) x)
              (profile-logical-operands rest span kind test?)))))

(define (profile-clause-literal? name input transformer value-env)
  (literal-identifier-match? (datum-symbol name) input
    (transformer-definition-env transformer) value-env))

(define (profile-clause-count clauses)
  (cond
    ((null? clauses) 0)
    ((and (pair? clauses) (pair? (car clauses)))
     (let ((rest (profile-clause-count (cdr clauses))))
       (if rest (+ rest 1) #f)))
    (else #f)))

(define (profile-clauses-have-else? clauses transformer value-env)
  (and (pair? clauses)
       (or (profile-clause-literal? "else" (car (car clauses)) transformer value-env)
           (profile-clauses-have-else? (cdr clauses) transformer value-env))))

(define (profile-clause-selected-body body branch i transformer value-env)
  (cond
    ((not (pair? body)) body)
    ((profile-clause-literal? "=>" (car body) transformer value-env)
     (if (pair? (cdr body))
         (cons (car body)
               (cons (profile-wrap-arm (car (cdr body)) branch i) (cdr (cdr body))))
         body))
    (else (cons (profile-wrap-arm (car body) branch i) (cdr body)))))

(define (profile-cond-clauses clauses i branch span transformer value-env else?)
  (if (null? clauses)
      ()
      (let* ((clause (car clauses)) (test (car clause)) (body (cdr clause))
             (fallback (or (profile-span clause) span))
             (last (null? (cdr clauses)))
             (else-clause (profile-clause-literal? "else" test transformer value-env)))
        (cons
          (cond
            ((and else-clause (pair? body))
             (cons test (profile-clause-selected-body body branch i transformer value-env)))
            ((or else-clause (and last (null? body) (not (profile-atomic? test))))
             clause)
            (else
             (let* ((operand (profile-operand-test test fallback "test"))
                    (probe (profile-wrap-operand operand
                             (lambda (value)
                               (list (datum-symbol "npl_profile_choice") branch i
                                     (if (and last (not else?)) (+ i 1) -1) value)))))
               (cons probe body))))
          (profile-cond-clauses (cdr clauses) (+ i 1) branch span transformer value-env else?)))))

(define (profile-case-clauses clauses i branch transformer value-env insert-else?)
  (if (null? clauses)
      (if insert-else?
          (list (profile-case-fallback branch i transformer))
          ())
      (let ((clause (car clauses)))
        (cons (cons (car clause)
                    (profile-clause-selected-body (cdr clause) branch i transformer value-env))
              (profile-case-clauses (cdr clauses) (+ i 1) branch transformer value-env insert-else?)))))

(define (profile-case-fallback branch arm transformer)
  (let ((else-id (datum-symbol "else")))
    (set-identifier-mark! else-id (fresh-syntax-mark))
    (list (resolve-marked-identifier else-id "else"
            (transformer-definition-env transformer) ())
          (profile-wrap-operand (datum-false)
            (lambda (value)
              ; This is already expanded, so the core if never resolves
              ; against a user's local binding.
              (list (datum-symbol "%profile-enter")
                    (list (datum-symbol "npl_profile_arm") branch arm)
                    (list (datum-symbol "if") value (datum-false))))))))

(define (profile-clauses-use expression span kind transformer value-env)
  (let* ((case? (string=? kind "case"))
         (args (cdr expression))
         (clauses (if (and case? (pair? args)) (cdr args) args))
         (count (profile-clause-count clauses)))
    (if (or (not count) (and case? (not (pair? args))))
        expression
        (let* ((else? (profile-clauses-have-else? clauses transformer value-env))
               (branch (profile-new-site span kind (vector-ref span 3) (+ count (if else? 0 1)))))
          (if case?
              (cons (car expression)
                (cons (car args)
                  (profile-case-clauses clauses 0 branch transformer value-env
                    (not else?))))
              (cons (car expression)
                (profile-cond-clauses clauses 0 branch span transformer value-env else?)))))))

(define (profile-macro-use transformer expression value-env)
  (let* ((span (profile-span expression))
         (kind (if span (profile-builtin-kind transformer '("when" "unless" "and" "or" "cond" "case"))
                   #f)))
    (cond
      ((not kind) expression)
      ((or (string=? kind "when") (string=? kind "unless"))
       (if (pair? (cdr expression)) (profile-when-use expression span kind) expression))
      ((or (string=? kind "and") (string=? kind "or"))
       (cons (car expression)
         (profile-logical-operands (cdr expression) span kind
           (npl_hash_table_ref (cell-get PROFILE-PREDICATES) expression #f))))
      (else (profile-clauses-use expression span kind transformer value-env)))))
