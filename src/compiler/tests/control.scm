;; SRFI 226 control-system prototype suite (T4-A/T4-B subset).
;;
;; The base library's call/cc and call-with-current-continuation are shadowed
;; by the control component, so import the rest of (scheme base) explicitly.
;; The deterministic nplc/npli differential fixture is tests/fixtures/control.
(import (except (scheme base) call/cc call-with-current-continuation)
        (scheme write)
        (scheme process-context)
        (npl control))

(include "framework.scm")

(define-c-primitive (%prompt-override-total) any "npl_prompt_override_total")

(define (main)
  (test-assert "continuation prompt tag predicate"
               (let ((tag (make-continuation-prompt-tag 'tag)))
                 (and (continuation-prompt-tag? tag)
                      (continuation-prompt-tag?
                        (default-continuation-prompt-tag))
                      (not (continuation-prompt-tag? 'tag)))))
  (test-assert "call-with-continuation-prompt returns body values"
               (equal? (call-with-values
                         (lambda ()
                           (call-with-continuation-prompt
                             (lambda () (values 1 2))
                             (make-continuation-prompt-tag)))
                         list)
                       '(1 2)))
  (test-assert "abort handler receives objects"
               (let ((tag (make-continuation-prompt-tag)))
                 (equal? (call-with-continuation-prompt
                           (lambda ()
                             (abort-current-continuation tag 'a 'b))
                           tag
                           list)
                         '(a b))))
  (test-assert "explicit #f handler selects the default handler"
               (let ((tag (make-continuation-prompt-tag)))
                 (= (call-with-continuation-prompt
                      (lambda ()
                        (abort-current-continuation
                          tag (lambda () 27)))
                      tag
                      #f)
                    27)))
  (test-assert "default abort handler reinstalls the prompt"
               (let ((tag (make-continuation-prompt-tag)))
                 (= (call-with-continuation-prompt
                      (lambda ()
                        (abort-current-continuation
                          tag
                          (lambda ()
                            (abort-current-continuation tag
                                                        (lambda () 27)))))
                      tag)
                    27)))
  (test-assert "missing prompt raises a continuation violation"
               (let ((tag (make-continuation-prompt-tag)))
                 (let ((object (test-caught
                                 (lambda ()
                                   (abort-current-continuation tag)))))
                   (and (continuation-violation? object)
                        (eq? (continuation-violation-prompt-tag object)
                             tag)
                        (eq? &continuation '&continuation)))))
  (test-assert "make-continuation-violation"
               (let ((tag (make-continuation-prompt-tag)))
                 (let ((object (make-continuation-violation tag)))
                   (and (continuation-violation? object)
                        (eq? (continuation-violation-prompt-tag object)
                             tag)))))
  (test-assert "reset/shift"
               (equal? (list (+ 1 (reset 3))
                             (+ 1 (reset (* 2 (shift k 4))))
                             (+ 1 (reset (* 2 (shift k (k 4)))))
                             (+ 1 (reset (* 2 (shift k (k (k 4)))))))
                       '(4 5 9 17)))
  (test-assert "nested shift"
               (= (+ 1 (reset (* 2 (shift k1
                                     (* 3 (shift k2
                                                (k1 (k2 4))))))))
                  25))
  (test-assert "reset-at/shift-at"
               (let ((tag (make-continuation-prompt-tag)))
                 (= (+ 1 (reset-at tag (* 2 (shift-at tag k 4)))) 5)))
  (test-assert "composable continuation example"
               (let ((tag (make-continuation-prompt-tag)))
                 (= (* 2
                       (call-with-continuation-prompt
                         (lambda ()
                           (* 3
                              (call-with-composable-continuation
                                (lambda (k)
                                  (* 5
                                     (call-with-continuation-prompt
                                       (lambda () (* 7 (k 11)))
                                       tag)))
                                tag)))
                         tag))
                    6930)))
  (test-assert "non-composable continuation example"
               (let ((tag (make-continuation-prompt-tag)))
                 (= (* 2
                       (call-with-continuation-prompt
                         (lambda ()
                           (* 3
                              (call-with-non-composable-continuation
                                (lambda (k)
                                  (* 5
                                     (call-with-continuation-prompt
                                       (lambda () (* 7 (k 11)))
                                       tag)))
                                tag)))
                         tag))
                    990)))
  (test-assert "continuation predicates"
               (let ((tag (make-continuation-prompt-tag)))
                 (call-with-continuation-prompt
                   (lambda ()
                     (let ((k (call-with-composable-continuation
                                (lambda (continuation) continuation)
                                tag)))
                       (and (continuation? k)
                            (not (non-composable-continuation? k)))))
                   tag)))
  (test-assert "call/cc predicates"
               (call/cc
                 (lambda (k)
                   (and (continuation? k)
                        (non-composable-continuation? k)))))
  (test-assert "call-with-current-continuation predicate"
               (call-with-current-continuation
                 (lambda (k)
                   (and (continuation? k)
                        (non-composable-continuation? k)))))
  (test-assert "continuation-prompt-available?"
               (let ((tag (make-continuation-prompt-tag)))
                 (equal? (call-with-continuation-prompt
                           (lambda ()
                             (list
                               (continuation-prompt-available? tag)
                               (continuation-prompt-available?
                                 tag
                                 (call-with-non-composable-continuation
                                   values tag))
                               (continuation-prompt-available?
                                 tag
                                 (call-with-composable-continuation
                                   values tag))))
                           tag)
                         '(#t #t #f))))
  (test-assert "availability excludes prompts outside the delimiter"
               (let ((outer (make-continuation-prompt-tag))
                     (inner (make-continuation-prompt-tag)))
                 (call-with-continuation-prompt
                   (lambda ()
                     (call-with-continuation-prompt
                       (lambda ()
                         (let ((k (call-with-composable-continuation
                                    (lambda (continuation) continuation)
                                    inner)))
                           (and (not (continuation-prompt-available?
                                       outer k))
                                (not (continuation-prompt-available?
                                       inner k)))))
                       inner))
                   outer)))
  (test-assert "prompt frames are captured by call/cc"
               (let ((tag (make-continuation-prompt-tag))
                     (k #f)
                     (inside #f)
                     (outside #f))
                 (call-with-continuation-prompt
                   (lambda ()
                     (call/cc (lambda (continuation)
                                (set! k continuation)))
                     (set! inside (continuation-prompt-available? tag))
                     'done)
                   tag)
                 (set! outside (continuation-prompt-available? tag))
                 (if k
                     (let ((continuation k))
                       (set! k #f)
                       (continuation 'again))
                     #f)
                 (equal? (list outside inside) '(#f #t))))
  (test-assert "multiple values cross a composable prompt"
               (let ((tag (make-continuation-prompt-tag)))
                 (equal? (call-with-continuation-prompt
                           (lambda ()
                             (call-with-values
                               (lambda ()
                                 (call-with-composable-continuation
                                   (lambda (k)
                                     (abort-current-continuation
                                       tag (lambda () (k 1 2))))
                                   tag))
                               list))
                           tag)
                         '(1 2))))
  (test-assert "dynamic-wind"
               (let ((log '()))
                 (call-with-continuation-prompt
                   (lambda ()
                     (dynamic-wind
                       (lambda () (set! log (cons 'in log)))
                       (lambda () (set! log (cons 'body log)))
                       (lambda () (set! log (cons 'out log))))
                     (equal? (reverse log) '(in body out)))
                   (make-continuation-prompt-tag))))
  (test-assert "unwind-protect runs cleanup on abort"
               (let ((tag (make-continuation-prompt-tag))
                     (cleaned #f))
                 (call-with-continuation-prompt
                   (lambda ()
                     (unwind-protect
                       (abort-current-continuation tag 'aborted)
                       (set! cleaned #t)))
                   tag
                   (lambda (value) (and (eq? value 'aborted) cleaned)))))
  (test-assert "re-entrant winders across composition"
               (let ((log '()))
                 (equal?
                   (list
                     (reset
                       (dynamic-wind
                         (lambda () (set! log (cons 'in log)))
                         (lambda () (* 2 (shift k (k 5))))
                         (lambda () (set! log (cons 'out log)))))
                     (reverse log))
                   '(10 (in out in out)))))
  (test-assert "continuation barrier permits outward escape"
               (eq? 'ok
                    (call/cc
                      (lambda (continuation)
                        (call-with-continuation-barrier
                          (lambda () (continuation 'ok)))))))
  (test-assert "continuation barrier preserves multiple values"
               (equal? (call-with-values
                         (lambda ()
                           (call-with-continuation-barrier
                             (lambda () (values 1 2))))
                         list)
                       '(1 2)))
  (test-assert "continuation barrier rejects inward jumps"
               (continuation-violation?
                 (test-caught
                   (lambda ()
                     ((call-with-continuation-barrier
                        (lambda () (call/cc values))))))))
  (test-assert "composable capture across a barrier raises"
               (let ((tag (make-continuation-prompt-tag)))
                 (continuation-violation?
                   (test-caught
                     (lambda ()
                       (call-with-continuation-prompt
                         (lambda ()
                           (call-with-continuation-barrier
                             (lambda ()
                               (call-with-composable-continuation
                                 values tag))))
                         tag))))))
  (test-assert "call-in-continuation calls in the reinstated continuation"
               (let ((tag (make-continuation-prompt-tag)))
                 (= (call-with-continuation-prompt
                      (lambda ()
                        (call/cc
                          (lambda (continuation)
                            (call-in-continuation
                              continuation (lambda (x) (* x 2)) 21))))
                      tag)
                    42)))
  (test-assert "return-to"
               (let ((tag (make-continuation-prompt-tag)))
                 (= (call-with-continuation-prompt
                      (lambda ()
                        (call/cc (lambda (continuation)
                                   (return-to continuation 7))))
                      tag)
                    7)))
  (test-assert "call-in-continuation preserves multiple values"
               (let ((tag (make-continuation-prompt-tag)))
                 (equal? (call-with-values
                           (lambda ()
                             (call-with-continuation-prompt
                               (lambda ()
                                 (call/cc
                                   (lambda (continuation)
                                     (call-in-continuation
                                       continuation
                                       (lambda () (values 1 2))))))
                               tag))
                           list)
                         '(1 2))))
  (test-assert "call-in-continuation preserves zero values"
               (let ((tag (make-continuation-prompt-tag)))
                 (equal? (call-with-values
                           (lambda ()
                             (call-with-continuation-prompt
                               (lambda ()
                                 (call/cc
                                   (lambda (continuation)
                                     (call-in-continuation
                                       continuation
                                       (lambda () (values))))))
                               tag))
                           list)
                         '())))
  (test-assert "call-in runs captured winders in their own extent"
               (let ((tag (make-continuation-prompt-tag))
                     (log '())
                     (saved #f))
                 (let ((first
                        (call-with-continuation-prompt
                          (lambda ()
                            (dynamic-wind
                              (lambda () (set! log (cons 'in log)))
                              (lambda ()
                                (call-with-non-composable-continuation
                                  (lambda (continuation)
                                    (set! saved continuation)
                                    'first)
                                  tag))
                              (lambda () (set! log (cons 'out log)))))
                          tag)))
                   (set! log '())
                   (let ((second
                          (call-with-continuation-prompt
                            (lambda ()
                              (call-in-continuation
                                saved (lambda () 'second)))
                            tag)))
                     (and (eq? first 'first)
                          (eq? second 'second)
                          (equal? (reverse log) '(in out)))))))
  (test-assert "default prompt is available at the program root"
               (and (continuation-prompt-tag?
                      (default-continuation-prompt-tag))
                    (continuation-prompt-available?
                      (default-continuation-prompt-tag))))
  (test-assert "omitted-tag captures use the default prompt"
               (and (continuation?
                      (call-with-composable-continuation
                        (lambda (continuation) continuation)))
                    (non-composable-continuation?
                      (call-with-non-composable-continuation
                        (lambda (continuation) continuation)))))
  (test-assert "composable call-in composes at the capture point"
               (let ((tag (make-continuation-prompt-tag)))
                 (= (* 2
                       (call-with-continuation-prompt
                         (lambda ()
                           (* 3
                              (call-with-composable-continuation
                                (lambda (continuation)
                                  (* 5
                                     (call-in-continuation
                                       continuation
                                       (lambda (x) (* 7 x))
                                       11)))
                                tag)))
                         tag))
                    6930)))
  (test-assert "repeated composable call-in has independent returns"
               (let ((tag (make-continuation-prompt-tag))
                     (saved #f))
                 (let ((first
                        (call-with-continuation-prompt
                          (lambda ()
                            (call-with-composable-continuation
                              (lambda (continuation)
                                (set! saved continuation)
                                10)
                              tag))
                          tag)))
                   (and (= first 10)
                        (= (call-with-continuation-prompt
                             (lambda ()
                               (call-in-continuation
                                 saved (lambda (x) (+ x 1)) 10))
                             tag)
                           11)
                        (= (call-with-continuation-prompt
                             (lambda ()
                               (call-in-continuation
                                 saved (lambda (x) (* x 2)) 10))
                             tag)
                           20)))))
  (test-assert "nested composable call-in activations"
               (let ((tag (make-continuation-prompt-tag))
                     (saved #f))
                 (let ((first
                        (call-with-continuation-prompt
                          (lambda ()
                            (call-with-composable-continuation
                              (lambda (continuation)
                                (set! saved continuation)
                                10)
                              tag))
                          tag)))
                   (and (= first 10)
                        (= (call-with-continuation-prompt
                             (lambda ()
                               (call-in-continuation
                                 saved
                                 (lambda (x)
                                   (call-in-continuation
                                     saved (lambda (y) (+ x y)) x))
                                 10))
                             tag)
                           20)))))
  (test-assert "composable call-in runs in the captured parameterization"
               (let ((tag (make-continuation-prompt-tag))
                     (p (make-parameter 1)))
                 (parameterize ((p 5))
                   (= (call-with-continuation-prompt
                        (lambda ()
                          (call-with-composable-continuation
                            (lambda (continuation)
                              (parameterize ((p 10))
                                (call-in-continuation
                                  continuation
                                  (lambda (x) (+ (p) x))
                                  1)))
                            tag))
                        tag)
                      6))))
  (test-assert "composable call-in re-enters captured winders"
               (let ((tag (make-continuation-prompt-tag))
                     (log '())
                     (saved #f))
                 (let ((first
                        (call-with-continuation-prompt
                          (lambda ()
                            (dynamic-wind
                              (lambda () (set! log (cons 'in log)))
                              (lambda ()
                                (call-with-composable-continuation
                                  (lambda (continuation)
                                    (set! saved continuation)
                                    'first)
                                  tag))
                              (lambda () (set! log (cons 'out log)))))
                          tag)))
                   (set! log '())
                   (let ((second
                          (call-with-continuation-prompt
                            (lambda ()
                              (call-in-continuation
                                saved (lambda () 'second)))
                            tag)))
                     (and (eq? first 'first)
                          (eq? second 'second)
                          (equal? (reverse log) '(in out)))))))
  (test-assert "composable call-in preserves multiple values"
               (let ((tag (make-continuation-prompt-tag)))
                 (equal? (call-with-values
                           (lambda ()
                             (call-with-continuation-prompt
                               (lambda ()
                                 (call-with-composable-continuation
                                   (lambda (continuation)
                                     (call-in-continuation
                                       continuation
                                       (lambda () (values 1 2))))
                                   tag))
                               tag))
                           list)
                         '(1 2))))
  (test-assert "composable call-in preserves zero values"
               (let ((tag (make-continuation-prompt-tag)))
                 (equal? (call-with-values
                           (lambda ()
                             (call-with-continuation-prompt
                               (lambda ()
                                 (call-with-composable-continuation
                                   (lambda (continuation)
                                     (call-in-continuation
                                       continuation (lambda () (values))))
                                   tag))
                               tag))
                           list)
                         '())))
  (test-assert "composable call-in respects nested prompt boundaries"
               (let ((outer (make-continuation-prompt-tag))
                     (inner (make-continuation-prompt-tag)))
                 (= (call-with-continuation-prompt
                      (lambda ()
                        (call-with-continuation-prompt
                          (lambda ()
                            (call-with-composable-continuation
                              (lambda (continuation)
                                (call-in-continuation
                                  continuation (lambda (x) (+ x 1)) 41))
                              inner))
                          inner))
                      outer)
                    42)))
  (test-assert "aborted composable activation leaves no pending override"
               (let ((tag (make-continuation-prompt-tag))
                     (saved #f)
                     (phase 0)
                     (mode 'abort))
                 (letrec
                   ((attempt
                      (lambda ()
                        (call-with-continuation-prompt
                          (lambda ()
                            (call-with-composable-continuation
                              (lambda (continuation)
                                (set! saved continuation)
                                'captured)
                              tag)
                            (if (eq? mode 'abort)
                                (abort-current-continuation tag 'aborted)
                                'normal))
                          tag
                          (lambda (value) value))))
                    (run
                      (lambda ()
                        (let ((first (attempt)))
                          (if (= phase 0)
                              (begin
                                (set! phase 1)
                                (saved 'again)
                                'never)
                              (begin
                                (set! mode 'normal)
                                (and (= (%prompt-override-total) 0)
                                     (eq? (call-with-continuation-prompt
                                            (lambda ()
                                              (call-in-continuation
                                                saved values 9))
                                            tag)
                                          'normal))))))))
                   (run))))
  (test-assert "call-in reinstates a prompt-delimited prefix"
               (let ((tag (make-continuation-prompt-tag))
                     (saved #f))
                 (let ((first
                        (call-with-continuation-prompt
                          (lambda ()
                            (call-with-non-composable-continuation
                              (lambda (continuation)
                                (set! saved continuation)
                                'first)
                              tag))
                          tag)))
                   (and (eq? first 'first)
                        (= (call-with-continuation-prompt
                             (lambda ()
                               (call-in-continuation
                                 saved (lambda (x) (* x 10)) 4))
                             tag)
                           40)))))
  (test-assert "call-in-continuation respects a captured barrier"
               (let ((tag (make-continuation-prompt-tag))
                     (saved #f))
                 (call-with-continuation-prompt
                   (lambda ()
                     (call-with-continuation-barrier
                       (lambda ()
                         (call/cc
                           (lambda (continuation)
                             (set! saved continuation)
                             'captured)))))
                   tag)
                 (continuation-violation?
                   (test-caught
                     (lambda ()
                       (call-in-continuation saved values 1))))))
  (test-assert "composable call-in keeps the invoking prompt chain"
               (let ((tag (make-continuation-prompt-tag))
                     (saved #f))
                 (call-with-continuation-prompt
                   (lambda ()
                     (call-with-composable-continuation
                       (lambda (continuation)
                         (set! saved continuation)
                         0))
                     (continuation-prompt-available? tag))
                   (default-continuation-prompt-tag))
                 (eq? #t
                      (call-with-continuation-prompt
                        (lambda () (saved 0))
                        tag))))
  (test-assert "composable abort reaches the invoking prompt handler"
               (let ((origin (make-continuation-prompt-tag))
                     (caller (make-continuation-prompt-tag))
                     (saved #f)
                     (first #t))
                 (call-with-continuation-prompt
                   (lambda ()
                     (call-with-composable-continuation
                       (lambda (continuation)
                         (set! saved continuation)
                         0)
                       origin)
                     (if first
                         (begin (set! first #f) 'initial)
                         (abort-current-continuation
                           caller (lambda () 'prefix-abort))))
                   origin)
                 (eq? 'caller
                      (call-with-continuation-prompt
                        (lambda () (saved 0))
                        caller
                        (lambda objects 'caller)))))
  (test-assert "wind after thunk sees its own prompt environment"
               (let ((tag (make-continuation-prompt-tag))
                     (available #t))
                 (call/cc
                   (lambda (out)
                     (dynamic-wind
                       (lambda () #f)
                       (lambda ()
                         (call-with-continuation-prompt
                           (lambda () (out 'done)) tag))
                       (lambda ()
                         (set! available
                               (continuation-prompt-available? tag))))))
                 (not available)))
  (finish-tests "control"))

(main)
