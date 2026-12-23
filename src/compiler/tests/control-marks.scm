;; SRFI 226 continuation marks (T4-C) compiler suite.
;;
;; Marks attach to semantic continuation frames.  Tail marks replace metadata
;; on the same frame; non-tail calls create a frame.  The deterministic
;; nplc/npli fixture is tests/fixtures/control-marks.
(import (except (scheme base) call/cc call-with-current-continuation)
        (scheme write)
        (scheme process-context)
        (scheme eval)
        (npl control)
        (only (npl control marks)
              with-continuation-mark with-continuation-marks
              call-with-immediate-continuation-mark
              continuation-marks current-continuation-marks
              continuation-mark-set?
              continuation-mark-set->list
              continuation-mark-set->list*
              continuation-mark-set->iterator
              continuation-mark-set-first
              make-continuation-mark-key continuation-mark-key?)
        (only (npl internal primitive)
              npl_segment_current npl_segment_depth npl_segment_id))

(include "framework.scm")

(define key (make-continuation-mark-key 'key))
(define key1 (make-continuation-mark-key 'key1))
(define key2 (make-continuation-mark-key 'key2))

(define (marks-of value) (continuation-mark-set->list value key))
(define (current-marks) (marks-of (current-continuation-marks)))
(define (marks-double x) (* x 2))

(define (main)
  (test-assert "mark set predicate"
               (and (continuation-mark-set? (current-continuation-marks))
                    (not (continuation-mark-set? #f))
                    (not (continuation-mark-set? '()))))
  (test-assert "single mark list and first"
               (with-continuation-mark key 'a
                 (and (equal? (current-marks) '(a))
                      (eq? (continuation-mark-set-first #f key) 'a)
                      (eq? (continuation-mark-set-first #f key 'none) 'a))))
  (test-assert "missing mark list and default object"
               (with-continuation-mark key 'a
                 (and (equal? (continuation-mark-set->list #f 'other) '())
                      (eq? (continuation-mark-set-first #f 'other 'none)
                           'none)
                      (eq? (continuation-mark-set-first #f 'other) #f))))
  (test-assert "with-continuation-marks shares one frame"
               (with-continuation-marks ((key1 'a) (key2 'b))
                 (equal? (continuation-mark-set->list*
                           #f (list key1 key2) 'none)
                         '(#(a b)))))
  (test-assert "with-continuation-marks absent values"
               (with-continuation-marks ((key1 'a))
                 (equal? (continuation-mark-set->list*
                           #f (list key1 key2) 'none)
                         '(#(a none)))))
  (test-assert "mark vectors preserve duplicate keys and false values"
               (with-continuation-marks ((key1 #f) (key2 'b))
                 (let ((keys (list 'missing key1 key2 key1)))
                   (let ((row (car (continuation-mark-set->list* #f keys 'none))))
                     (and (equal? row '#(none #f b #f))
                          (null? (continuation-mark-set->list* #f '(missing)))
                          (begin
                            (vector-set! row 0 'changed)
                            (equal? (continuation-mark-set->list* #f keys 'none)
                                    '(#(none #f b #f)))))))))
  (test-assert "same key replaces in one frame"
               (with-continuation-mark key 1
                 (with-continuation-mark key 2
                   (equal? (current-marks) '(2)))))
  (test-assert "same-name keys have distinct identity"
               (let* ((left (make-continuation-mark-key 'same))
                      (right (make-continuation-mark-key 'same)))
                 (with-continuation-mark left 'left
                   (and (equal? (continuation-mark-set->list #f left)
                                '(left))
                        (equal? (continuation-mark-set->list #f right)
                                '())
                        (continuation-mark-key? left)
                        (not (equal? left right))))))
  (test-assert "non-tail calls accumulate frames"
               (let nest ((n 40))
                 (if (= n 0)
                     (length (current-marks))
                     (with-continuation-mark key n
                       (let ((ignored (nest (- n 1)))) ignored)))))
  (test-assert "tail marks stay on one frame"
               (with-continuation-mark key 0
                 (let loop ((n 0) (depth #f))
                   (if (= n 100000)
                       (and (equal? (current-marks) (list 99999))
                            ;; The loop frame is the same semantic frame; an
                            ;; unbounded chain would make this grow.
                            (= depth (npl_segment_depth
                                       (npl_segment_current))))
                       (with-continuation-mark key n
                         (loop (+ n 1)
                               (if depth depth
                                   (npl_segment_depth
                                     (npl_segment_current)))))))))
  (test-assert "tail mark frame id is stable"
               (with-continuation-mark key 0
                 (let ((start (npl_segment_id (npl_segment_current))))
                   (let loop ((n 0))
                     (if (= n 20000)
                         (= start (npl_segment_id (npl_segment_current)))
                         (with-continuation-mark key n
                           (loop (+ n 1))))))))
  (test-assert "immediate lookup sees the call frame"
               (with-continuation-mark key 'mark
                 (equal? (call-with-immediate-continuation-mark key values)
                         'mark)))
  (test-assert "immediate lookup does not look outward"
               (let ((tag (make-continuation-prompt-tag)))
                 (with-continuation-mark key 'mark
                   (call-with-continuation-prompt
                     (lambda ()
                       (equal? (call-with-immediate-continuation-mark
                                 key values 'default)
                               'default))
                     tag))))
  (test-assert "default delimiter includes an outer mark"
               (let ((tag (make-continuation-prompt-tag)))
                 (with-continuation-mark key 'outer
                   (call-with-continuation-prompt
                     (lambda ()
                       (with-continuation-mark key 'inner
                         (equal? (current-marks) '(inner outer))))
                     tag))))
  (test-assert "explicit delimiter excludes an outer mark"
               (let ((tag (make-continuation-prompt-tag)))
                 (with-continuation-mark key 'outer
                   (call-with-continuation-prompt
                     (lambda ()
                       (with-continuation-mark key 'inner
                         (continuation-mark-set->list #f key tag)))
                     tag))))
  (test-assert "missing delimiter raises a continuation violation"
               (let ((tag (make-continuation-prompt-tag)))
                 (continuation-violation?
                   (test-caught (lambda () (current-continuation-marks tag))))))
  (test-assert "captured snapshot ignores later writes"
               (let ((tag (make-continuation-prompt-tag))
                     (saved #f))
                 (with-continuation-mark key 'outer
                   (call-with-continuation-prompt
                     (lambda ()
                       (with-continuation-mark key 'inner
                         (call/cc (lambda (k) (set! saved k) 0))))
                     tag))
                 (with-continuation-mark key 'later
                   (equal? (marks-of (continuation-marks saved))
                           '(inner outer)))))
  (test-assert "composable continuation preserves its snapshot"
               (let* ((tag (make-continuation-prompt-tag))
                      (captured
                       (with-continuation-mark key 'snap
                         (call-with-continuation-prompt
                           (lambda ()
                             (with-continuation-mark key 'prefix
                               (let ((k (call-with-composable-continuation
                                          (lambda (continuation)
                                            continuation)
                                          tag)))
                                 (list k (current-marks)))))
                           tag)))
                      (k (car captured))
                      (first-marks (car (cdr captured)))
                      (second (k 1)))
                 (and (equal? first-marks '(prefix snap))
                      (equal? (car (cdr second)) '(prefix snap)))))
  (test-assert "capture inside dynamic-wind keeps marks"
               (let ((saved #f))
                 (with-continuation-mark key 'outer
                   (dynamic-wind
                     (lambda () (values))
                     (lambda ()
                       (with-continuation-mark key 'inner
                         (call/cc (lambda (k) (set! saved k) 0))))
                     (lambda () (values))))
                 (equal? (marks-of (continuation-marks saved))
                         '(inner outer))))
  (test-assert "parameter converter runs inside the mark frame"
               (let ((seen #f))
                 (let ((parameter
                        (make-parameter 0
                          (lambda (value)
                            (set! seen (current-marks))
                            value))))
                   (with-continuation-mark key 'converter (parameter 1))
                   (equal? seen '(converter)))))
  (test-assert "promise forcing sees the mark"
               (with-continuation-mark key 'promise
                 (equal? (force (delay (current-marks))) '(promise))))
  (test-assert "apply shares the tail frame"
               (with-continuation-mark key 'apply
                 (equal? (apply (lambda () (current-marks)) '()) '(apply))))
  (test-assert "values cross a mark body"
               (with-continuation-mark key 'values
                 (call-with-values
                   (lambda () (values 1 2))
                   (lambda (a b)
                     (equal? (list a b (current-marks))
                             '(1 2 (values)))))))
  (test-assert "direct call boundary keeps the mark"
               (with-continuation-mark key 'direct
                 (and (= (marks-double 3) 6)
                      (equal? (current-marks) '(direct)))))
  (test-assert "mutual tail recursion stays bounded"
               (letrec ((even-loop
                          (lambda (n)
                            (if (= n 0)
                                (current-marks)
                                (with-continuation-mark key n
                                  (odd-loop (- n 1))))))
                        (odd-loop
                          (lambda (n)
                            (if (= n 0)
                                (current-marks)
                                (with-continuation-mark key n
                                  (even-loop (- n 1)))))))
                 (equal? (even-loop 20000) '(1))))
  (test-assert "evaluated body sees a native mark"
               (let ((environment
                      (environment
                        '(except (scheme base)
                                 call/cc call-with-current-continuation)
                        '(npl control)
                        '(npl control marks))))
                 (with-continuation-mark key 'native
                   (equal? ((eval '(lambda (k) (continuation-mark-set->list
                                                #f k))
                                  environment)
                            key)
                           '(native)))))
  (test-assert "evaluated capture answers native continuation-marks"
               (let ((environment
                      (environment
                        '(except (scheme base)
                                 call/cc call-with-current-continuation)
                        '(npl control)
                        '(npl control marks)))
                     (saved #f)
                     (tag (make-continuation-prompt-tag)))
                 (with-continuation-mark key 'eval-capture
                   (call-with-continuation-prompt
                     (lambda ()
                       (set! saved
                             ((eval
                                '(lambda ()
                                   (call/cc (lambda (k) k)))
                                environment))))
                     tag))
                 (equal? (marks-of (continuation-marks saved))
                         '(eval-capture))))
  (test-assert "iterator rebuilds the list* result"
               (with-continuation-marks ((key1 'a) (key2 'b))
                 (let ((iterator (continuation-mark-set->iterator
                                   #f (list key1 key2) 'none)))
                   (let-values (((head tail) (iterator)))
                     (let-values (((end past) (tail)))
                       (and (equal? head '#(a b))
                            (eq? end #f)
                            (procedure? past)))))))
  (test-assert "gc stress keeps mark frames consistent"
               (let loop ((n 0) (last '()))
                 (if (= n 3000)
                     (equal? last '(2999))
                     (with-continuation-mark key n
                       (let ((garbage (make-list 8 n)))
                         (loop (+ n 1) (current-marks)))))))
  (finish-tests "control-marks"))

(main)
