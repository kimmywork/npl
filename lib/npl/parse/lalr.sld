;; (npl parse lalr) — Pure-NPL LALR(1) Parser Generator and Shift/Reduce Engine.
;;
;; Constructs LR(1) states, merges identical LR(0) cores into LALR(1) states,
;; resolves shift/reduce conflicts via operator precedence/associativity,
;; and runs a table-driven shift/reduce parser over a token thunk.
(define-library (npl parse lalr)
  (export make-lalr-parser
          lalr-parser?
          lalr-parse
          lalr-table-states
          lalr-conflicts
          make-lalr-token
          lalr-token?
          lalr-token-type
          lalr-token-value)
  (import (scheme base)
          (scheme cxr)
          (scheme case-lambda)
          (npl hashtable)
          (npl comparator))
  (begin
    (define-record-type <lalr-token>
      (make-lalr-token type value)
      lalr-token?
      (type lalr-token-type)
      (value lalr-token-value))

    (define-record-type <lalr-parser>
      (%make-lalr-parser rules action-table goto-table state-count conflicts)
      lalr-parser?
      (rules lalr-parser-rules)
      (action-table lalr-parser-action)
      (goto-table lalr-parser-goto)
      (state-count lalr-table-states)
      (conflicts lalr-conflicts))

    ;; ---- Set / List Utilities ----

    (define (lalr-memq? x xs) (and (memq x xs) #t))

    (define (lalr-adjoin-eq x xs)
      (if (memq x xs) xs (cons x xs)))

    (define (lalr-union-eq a b)
      (let loop ((xs a) (acc b))
        (if (null? xs) acc (loop (cdr xs) (lalr-adjoin-eq (car xs) acc)))))

    (define (lalr-list-drop xs n)
      (if (or (= n 0) (null? xs)) xs (lalr-list-drop (cdr xs) (- n 1))))

    ;; ---- Precedence Table ----
    ;; prec-spec: ((left + -) (left * /) (right ^)) -> table mapping sym -> (level . assoc)
    (define (lalr-build-prec prec-specs)
      (let ((tbl (make-hash-table (make-eq-comparator))))
        (let loop ((specs prec-specs) (lvl 1))
          (when (pair? specs)
            (let* ((spec (car specs))
                   (assoc (car spec))
                   (syms (cdr spec)))
              (for-each (lambda (s) (hash-table-set! tbl s (cons lvl assoc))) syms))
            (loop (cdr specs) (+ lvl 1))))
        tbl))

    (define (lalr-rule-prec rhs term-set prec-tbl)
      (let loop ((xs rhs) (last-p #f))
        (if (null? xs)
            last-p
            (let ((s (car xs)))
              (if (and (hash-table-contains? term-set s)
                       (hash-table-contains? prec-tbl s))
                  (loop (cdr xs) (hash-table-ref/default prec-tbl s #f))
                  (loop (cdr xs) last-p))))))

    ;; ---- FIRST Sets ----

    (define (lalr-compute-first rules term-set)
      (let ((first (make-hash-table (make-eq-comparator)))
            (nullable (make-hash-table (make-eq-comparator))))
        (let ((changed #t))
          (let iter ()
            (when changed
              (set! changed #f)
              (let rloop ((i 0))
                (when (< i (vector-length rules))
                  (let* ((rule (vector-ref rules i))
                         (lhs (vector-ref rule 0))
                         (rhs (vector-ref rule 1)))
                    (let sloop ((xs rhs))
                      (cond
                        ((null? xs)
                         (unless (hash-table-contains? nullable lhs)
                           (hash-table-set! nullable lhs #t)
                           (set! changed #t)))
                        ((hash-table-contains? term-set (car xs))
                         (let* ((cur (hash-table-ref/default first lhs '()))
                                (nxt (lalr-adjoin-eq (car xs) cur)))
                           (unless (= (length nxt) (length cur))
                             (hash-table-set! first lhs nxt)
                             (set! changed #t))))
                        (else
                         (let* ((sub (hash-table-ref/default first (car xs) '()))
                                (cur (hash-table-ref/default first lhs '()))
                                (nxt (lalr-union-eq sub cur)))
                           (unless (= (length nxt) (length cur))
                             (hash-table-set! first lhs nxt)
                             (set! changed #t)))
                         (when (hash-table-contains? nullable (car xs))
                           (sloop (cdr xs)))))))
                  (rloop (+ i 1))))
              (iter))))
        (values first nullable)))

    (define (lalr-first-of-seq seq term-set first-tbl nullable-tbl)
      (let loop ((xs seq) (acc '()))
        (cond
          ((null? xs) (values acc #t))
          ((hash-table-contains? term-set (car xs))
           (values (lalr-adjoin-eq (car xs) acc) #f))
          (else
           (let ((acc2 (lalr-union-eq (hash-table-ref/default first-tbl (car xs) '()) acc)))
             (if (hash-table-contains? nullable-tbl (car xs))
                 (loop (cdr xs) acc2)
                 (values acc2 #f)))))))

    ;; ---- LR(1) Item Sets & Closure ----
    ;; An LR(1) item is represented as a 3-element vector #(rule-idx dot lookahead).
    ;; A state is a hash-table mapping (rule-idx . dot) -> list of lookahead symbols.

    (define (lalr-state-add! st core la)
      (let ((cur (hash-table-ref/default st core '())))
        (if (memq la cur)
            #f
            (begin
              (hash-table-set! st core (cons la cur))
              #t))))

    (define (lalr-closure! st rules rules-by-lhs term-set first-tbl nullable-tbl)
      (let ((changed #t))
        (let iter ()
          (when changed
            (set! changed #f)
            (for-each
              (lambda (core)
                (let* ((ridx (car core))
                       (dot (cdr core))
                       (rule (vector-ref rules ridx))
                       (rhs (vector-ref rule 1))
                       (rest (lalr-list-drop rhs dot)))
                  (when (pair? rest)
                    (let ((sym (car rest)))
                      (unless (hash-table-contains? term-set sym)
                        (let ((beta (cdr rest))
                              (las (hash-table-ref/default st core '()))
                              (prods (hash-table-ref/default rules-by-lhs sym '())))
                          (let-values (((beta-first beta-null?)
                                        (lalr-first-of-seq beta term-set first-tbl nullable-tbl)))
                            (let ((new-las (if beta-null?
                                               (lalr-union-eq beta-first las)
                                               beta-first)))
                              (for-each
                                (lambda (pidx)
                                  (let ((pcore (cons pidx 0)))
                                    (for-each
                                      (lambda (la)
                                        (when (lalr-state-add! st pcore la)
                                          (set! changed #t)))
                                      new-las)))
                                prods)))))))))
              (hash-table-keys st))
            (iter))))
      st)

    (define (lalr-goto st sym rules rules-by-lhs term-set first-tbl nullable-tbl)
      (let ((next (make-hash-table (make-default-comparator)))
            (any? #f))
        (for-each
          (lambda (core)
            (let* ((ridx (car core))
                   (dot (cdr core))
                   (rhs (vector-ref (vector-ref rules ridx) 1))
                   (rest (lalr-list-drop rhs dot)))
              (when (and (pair? rest) (eq? (car rest) sym))
                (set! any? #t)
                (let ((ncore (cons ridx (+ dot 1))))
                  (for-each (lambda (la) (lalr-state-add! next ncore la))
                            (hash-table-ref/default st core '()))))))
          (hash-table-keys st))
        (and any? (lalr-closure! next rules rules-by-lhs term-set first-tbl nullable-tbl))))

    ;; Canonical sorted list of LR(0) cores for LALR state merging.
    (define (lalr-core-key st)
      (let ((cores (hash-table-keys st)))
        ;; Simple insertion sort by (ridx, dot)
        (let loop ((xs cores) (sorted '()))
          (if (null? xs)
              sorted
              (let ((c (car xs)))
                (loop (cdr xs)
                      (let ins ((ys sorted))
                        (cond
                          ((null? ys) (list c))
                          ((or (< (car c) (caar ys))
                               (and (= (car c) (caar ys))
                                    (< (cdr c) (cdar ys))))
                           (cons c ys))
                          (else (cons (car ys) (ins (cdr ys))))))))))))

    (define (lalr-merge-state! target src)
      (let ((changed #f))
        (for-each
          (lambda (core)
            (for-each
              (lambda (la)
                (when (lalr-state-add! target core la)
                  (set! changed #t)))
              (hash-table-ref/default src core '())))
          (hash-table-keys src))
        changed))

    ;; ---- Parser Generator ----

    (define make-lalr-parser
      (case-lambda
        ((terminals rules-spec) (make-lalr-parser terminals rules-spec '()))
        ((terminals rules-spec prec-specs)
         (when (null? rules-spec)
           (error 'make-lalr-parser "grammar must contain at least one rule"))
         (let* ((start-sym (caar rules-spec))
                (aug-start '%lalr-start%)
                (eof-sym '$eof$)
                (term-set (make-hash-table (make-eq-comparator)))
                (prec-tbl (lalr-build-prec prec-specs))
                (all-rules-list
                 (cons (vector aug-start (list start-sym) (lambda (v) v) #f)
                       (map (lambda (r)
                              (let ((lhs (car r))
                                    (rhs (cadr r))
                                    (act (caddr r)))
                                (vector lhs rhs act #f)))
                            rules-spec)))
                (rules (list->vector all-rules-list))
                (rules-by-lhs (make-hash-table (make-eq-comparator))))
           (hash-table-set! term-set eof-sym #t)
           (for-each (lambda (t) (hash-table-set! term-set t #t)) terminals)
           ;; Fill rule precedences and lhs index
           (let rloop ((i 0))
             (when (< i (vector-length rules))
               (let* ((r (vector-ref rules i))
                      (lhs (vector-ref r 0))
                      (rhs (vector-ref r 1)))
                 (vector-set! r 3 (lalr-rule-prec rhs term-set prec-tbl))
                 (hash-table-set! rules-by-lhs lhs
                                  (cons i (hash-table-ref/default rules-by-lhs lhs '()))))
               (rloop (+ i 1))))

           (let-values (((first-tbl nullable-tbl) (lalr-compute-first rules term-set)))
             ;; Build LALR(1) states by merging identical LR(0) cores and
             ;; propagating lookaheads to a fixed point.
             (let* ((init-st (make-hash-table (make-default-comparator)))
                    (_ (lalr-state-add! init-st (cons 0 0) eof-sym))
                    (_ (lalr-closure! init-st rules rules-by-lhs term-set first-tbl nullable-tbl))
                    (states (vector init-st))
                    (state-count 1)
                    (core->id (make-hash-table (make-default-comparator)))
                    (transitions (make-hash-table (make-default-comparator))))
               (hash-table-set! core->id (lalr-core-key init-st) 0)

               (let ((ensure-capacity!
                      (lambda (idx)
                        (when (>= idx (vector-length states))
                          (let ((nv (make-vector (* (vector-length states) 2) #f)))
                            (let cp ((k 0))
                              (when (< k (vector-length states))
                                (vector-set! nv k (vector-ref states k))
                                (cp (+ k 1))))
                            (set! states nv))))))

               ;; Worklist propagation
               (let ((queue (list 0)))
                 (let wloop ()
                   (when (pair? queue)
                     (let* ((sid (car queue))
                            (st (vector-ref states sid))
                            (next-syms '()))
                       (set! queue (cdr queue))
                       (for-each
                         (lambda (core)
                           (let ((rest (lalr-list-drop (vector-ref (vector-ref rules (car core)) 1)
                                                       (cdr core))))
                             (when (pair? rest)
                               (set! next-syms (lalr-adjoin-eq (car rest) next-syms)))))
                         (hash-table-keys st))
                       (for-each
                         (lambda (sym)
                           (let ((nxt (lalr-goto st sym rules rules-by-lhs
                                                 term-set first-tbl nullable-tbl)))
                             (when nxt
                               (let* ((ckey (lalr-core-key nxt))
                                      (existing (hash-table-ref/default core->id ckey #f)))
                                 (if existing
                                     (begin
                                       (hash-table-set! transitions (cons sid sym) existing)
                                       (when (lalr-merge-state! (vector-ref states existing) nxt)
                                         (unless (memv existing queue)
                                           (set! queue (append queue (list existing))))))
                                     (let ((nid state-count))
                                       (ensure-capacity! nid)
                                       (vector-set! states nid nxt)
                                       (set! state-count (+ state-count 1))
                                       (hash-table-set! core->id ckey nid)
                                       (hash-table-set! transitions (cons sid sym) nid)
                                       (set! queue (append queue (list nid)))))))))
                         next-syms)
                       (wloop)))))

               ;; Construct ACTION & GOTO tables
               (let ((action-tbl (make-hash-table (make-default-comparator)))
                     (goto-tbl (make-hash-table (make-default-comparator)))
                     (conflicts 0))
                 ;; Shifts and Gotos
                 (for-each
                   (lambda (edge)
                     (let* ((sid (car edge))
                            (sym (cdr edge))
                            (target (hash-table-ref/default transitions edge #f)))
                       (if (hash-table-contains? term-set sym)
                           (hash-table-set! action-tbl edge (cons 'shift target))
                           (hash-table-set! goto-tbl edge target))))
                   (hash-table-keys transitions))

                 ;; Reductions and Accept
                 (let sloop ((sid 0))
                   (when (< sid state-count)
                     (let ((st (vector-ref states sid)))
                       (for-each
                         (lambda (core)
                           (let* ((ridx (car core))
                                  (dot (cdr core))
                                  (rule (vector-ref rules ridx))
                                  (rhs (vector-ref rule 1)))
                             (when (= dot (length rhs))
                               (for-each
                                 (lambda (la)
                                   (let* ((key (cons sid la))
                                          (act (if (= ridx 0)
                                                   (cons 'accept 0)
                                                   (cons 'reduce ridx)))
                                          (prev (hash-table-ref/default action-tbl key #f)))
                                     (cond
                                       ((not prev)
                                        (hash-table-set! action-tbl key act))
                                       ((equal? prev act) #f)
                                       ((and (eq? (car prev) 'shift) (eq? (car act) 'reduce))
                                        ;; Resolve shift/reduce using precedence if available
                                        (let ((sp (hash-table-ref/default prec-tbl la #f))
                                              (rp (vector-ref rule 3)))
                                          (cond
                                            ((and sp rp (> (car rp) (car sp)))
                                             (hash-table-set! action-tbl key act))
                                            ((and sp rp (= (car rp) (car sp)) (eq? (cdr rp) 'left))
                                             (hash-table-set! action-tbl key act))
                                            ((and sp rp) #f) ; shift wins
                                            (else (set! conflicts (+ conflicts 1))))))
                                       (else
                                        (set! conflicts (+ conflicts 1))))))
                                 (hash-table-ref/default st core '())))))
                         (hash-table-keys st)))
                     (sloop (+ sid 1))))

                 (%make-lalr-parser rules action-tbl goto-tbl state-count conflicts)))))))))

    ;; ---- Table-Driven Shift/Reduce Driver ----

    (define (lalr-next-token lexer)
      (let ((tok (lexer)))
        (cond
          ((or (eof-object? tok) (not tok) (eq? tok 'eof) (eq? tok '$eof$))
           (values '$eof$ #f))
          ((lalr-token? tok)
           (values (lalr-token-type tok) (lalr-token-value tok)))
          ((pair? tok)
           (values (car tok) (cdr tok)))
          ((symbol? tok)
           (values tok tok))
          (else
           (error 'lalr-parse "invalid token from lexer" tok)))))

    (define (lalr-parse parser lexer)
      (unless (lalr-parser? parser)
        (error 'lalr-parse "expected lalr-parser" parser))
      (let ((rules (lalr-parser-rules parser))
            (action-tbl (lalr-parser-action parser))
            (goto-tbl (lalr-parser-goto parser)))
        (let-values (((tok-type tok-val) (lalr-next-token lexer)))
          (let loop ((sstack (list 0))
                     (vstack '())
                     (ttype tok-type)
                     (tval tok-val))
            (let* ((state (car sstack))
                   (act (hash-table-ref/default action-tbl (cons state ttype) #f)))
              (unless act
                (error 'lalr-parse "syntax error: unexpected token" ttype tval state))
              (case (car act)
                ((shift)
                 (let-values (((nt nv) (lalr-next-token lexer)))
                   (loop (cons (cdr act) sstack)
                         (cons tval vstack)
                         nt nv)))
                ((reduce)
                 (let* ((rule (vector-ref rules (cdr act)))
                        (lhs (vector-ref rule 0))
                        (rhs-len (length (vector-ref rule 1)))
                        (proc (vector-ref rule 2)))
                   (let pop ((k rhs-len) (ss sstack) (vs vstack) (args '()))
                     (if (= k 0)
                         (let* ((res (apply proc args))
                                (top (car ss))
                                (gstate (hash-table-ref/default goto-tbl (cons top lhs) #f)))
                           (unless gstate
                             (error 'lalr-parse "internal GOTO error" top lhs))
                           (loop (cons gstate ss) (cons res vs) ttype tval))
                         (pop (- k 1) (cdr ss) (cdr vs) (cons (car vs) args))))))
                ((accept)
                 (car vstack))
                (else
                 (error 'lalr-parse "invalid action" act))))))))))
