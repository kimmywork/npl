; T3 concurrency acceptance: one hot atomic fixnum box, release/acquire
; pointer publication, and native/virtual workers sharing the same objects.
;
; Native-only in effect: npli has the APIs, but this test deliberately uses
; real pthread scheduling and virtual-thread carriers.  It asserts normalized
; results, never a scheduling trace.
(import (scheme base) (scheme write) (scheme process-context)
        (npl atomic) (npl thread) (npl thread virtual) (npl test))

(define failures 0)
(define (check name expected actual)
  (if (equal? expected actual)
      (begin (display name) (display " PASS") (newline))
      (begin (display name) (display " FAIL expected ")
             (write expected) (display " got ") (write actual) (newline)
             (set! failures (+ failures 1)))))

; ---- one contended fixnum counter: exact total and old-value permutation ----
(define counter (make-atomic-fxbox 0))
(define worker-count 4)
(define per-worker 2000)

(define (counter-worker)
  (let loop ((left per-worker) (old '()))
    (if (= left 0)
        old
        (loop (- left 1)
              (cons (atomic-fxbox+/fetch! counter 1) old)))))

(define threads
  (map (lambda (ignored) (make-thread counter-worker))
       (list 0 1 2 3)))
(for-each thread-start! threads)
(define histories (map thread-join! threads))

(check 'counter-total (* worker-count per-worker)
       (atomic-fxbox-ref counter))

(define total (* worker-count per-worker))
(define seen (make-vector total #f))
(for-each
  (lambda (history)
    (for-each
      (lambda (old)
        (if (if (integer? old) (if (>= old 0) (< old total) #f) #f)
            (vector-set! seen old #t)
            (vector-set! seen 0 'invalid)))
      history))
  histories)
(check 'counter-history
       #t
       (let loop ((index 0))
         (if (= index total)
             #t
             (if (eq? (vector-ref seen index) #t)
                 (loop (+ index 1))
                 #f))))

; ---- publication through an atomic box ----
(define published (make-atomic-box #f))
(define started (make-atomic-box #f))
(define acknowledged (make-atomic-box #f))
(define finished (make-atomic-box #f))

(define (publisher)
  (atomic-box-set! published (cons 1 1) (memory-order release))
  (atomic-box-set! started #t (memory-order release))
  ; Wait for the observer to validate at least one published pair, so a
  ; serial publisher-then-observer schedule cannot satisfy this phase.
  (let wait ()
    (if (eq? (atomic-box-ref acknowledged (memory-order acquire)) #t)
        #t
        (begin (thread-yield!) (wait))))
  (let loop ((index 2))
    (if (= index 3000)
        (atomic-box-set! finished #t (memory-order release))
        (begin
          (atomic-box-set! published (cons index index)
                           (memory-order release))
          (thread-yield!)
          (loop (+ index 1))))))

(define (observer)
  (let wait ()
    (if (eq? (atomic-box-ref started (memory-order acquire)) #t)
        #t
        (begin (thread-yield!) (wait))))
  (let loop ((observations 0))
    (let ((value (atomic-box-ref published (memory-order acquire))))
      ; Acknowledge even a malformed read so the publisher cannot wait
      ; forever; the torn result still fails the assertion below.
      (if (= observations 0)
          (atomic-box-set! acknowledged #t (memory-order release)))
      (if (if (pair? value) (not (eq? (car value) (cdr value))) #f)
          'torn
          (let ((next (+ observations 1)))
            (if (eq? (atomic-box-ref finished (memory-order acquire)) #t)
                next
                (begin
                  (thread-yield!)
                  (loop next))))))))

(define publisher-thread (make-thread publisher))
(define observer-thread (make-thread observer))
(thread-start! publisher-thread)
(thread-start! observer-thread)
(thread-join! publisher-thread)
(define observation (thread-join! observer-thread))
(check 'publication
       #t
       (if (eq? observation 'torn) #f (if (> observation 0) #t #f)))
(check 'publication-observations #t (> observation 0))

; ---- native and virtual workers share one atomic object ----
(define virtual-counter (make-atomic-fxbox 0))
(define virtual-workers 3)
(define virtual-steps 200)
(define native-steps 1000)
(define start-gate (make-atomic-box #f))

(define (wait-for-start)
  (let loop ()
    (if (eq? (atomic-box-ref start-gate (memory-order acquire)) #t)
        #t
        (begin (thread-yield!) (loop)))))

(define (virtual-worker)
  (let wait ()
    (if (eq? (atomic-box-ref start-gate (memory-order acquire)) #t)
        #t
        (begin (virtual-thread-yield!) (wait))))
  (let loop ((left virtual-steps))
    (if (= left 0)
        'done
        (begin
          (atomic-fxbox+/fetch! virtual-counter 1 (memory-order relaxed))
          (virtual-thread-yield!)
          (loop (- left 1))))))

(define (native-worker)
  (wait-for-start)
  (let loop ((left native-steps))
    (if (= left 0)
        'done
        (begin
          (atomic-fxbox+/fetch! virtual-counter 1 (memory-order relaxed))
          (thread-yield!)
          (loop (- left 1))))))

(define native-thread (make-thread native-worker))
(define virtual-threads
  (map (lambda (index)
         (make-virtual-thread virtual-worker index))
       (list 0 1 2)))
(thread-start! native-thread)
(for-each virtual-thread-start! virtual-threads)
(atomic-box-set! start-gate #t (memory-order release))
(check 'native-result 'done (thread-join! native-thread))
(check 'virtual-results
       '(done done done)
       (map virtual-thread-join! virtual-threads))
(check 'shared-native-virtual-total
       (+ (* virtual-workers virtual-steps) native-steps)
       (atomic-fxbox-ref virtual-counter))

; ---- overflow is catchable and leaves the box unchanged ----
(define maximum 2305843009213693951)
(define edge (make-atomic-fxbox maximum))
(check 'overflow-caught
       #t
       (test-raises? (lambda () (atomic-fxbox+/fetch! edge 1))))
(check 'overflow-unchanged maximum (atomic-fxbox-ref edge))

(if (= failures 0)
    (begin (display "atomic-threads: PASS") (newline) (exit 0))
    (begin (display "atomic-threads: FAIL") (newline) (exit 1)))
