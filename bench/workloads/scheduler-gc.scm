(import (scheme base) (scheme write) (scheme time) (scheme file)
        (scheme process-context)
        (npl thread) (npl thread virtual) (npl net) (npl port custom)
        (npl control marks))

(define (micros begin)
  (quotient (* (- (current-jiffy) begin) 1000000) (jiffies-per-second)))

(define (worker thunk)
  (let ((t (make-virtual-thread thunk)))
    (virtual-thread-start! t)
    t))

(define (allocation count)
  (let ((ring (make-vector 127 #f)))
    (let loop ((i 0))
      (if (= i count)
          (car (vector-ref ring (modulo (- i 1) 127)))
          (begin
            (vector-set! ring (modulo i 127) (cons i (- i)))
            (when (= (modulo i 2048) 0) (virtual-thread-yield!))
            (loop (+ i 1)))))))

(define (allocate-workers count per-worker)
  (let loop ((left count) (workers '()))
    (if (= left 0)
        (for-each (lambda (t)
                    (unless (= (virtual-thread-join! t) (- per-worker 1))
                      (error "bad allocation result")))
                  workers)
        (loop (- left 1) (cons (worker (lambda () (allocation per-worker))) workers)))))

(define (mixed fifo)
  (let* ((listener (tcp-listen "127.0.0.1" 0))
         (server
          (worker
           (lambda ()
             (let* ((socket (tcp-accept listener))
                    (contents (socket-read-exact socket 1)))
               (socket-close socket)
               (unless (equal? contents #u8(42)) (error "network data mismatch"))))))
         (client
          (worker
           (lambda ()
             (let ((socket (tcp-connect "127.0.0.1" (tcp-local-port listener))))
               (virtual-thread-sleep! 0.02)
               (socket-write-all socket #u8(42))
               (socket-close socket)))))
         (file-task
          (worker
           (lambda ()
             (call-with-port (open-binary-input-file fifo)
               (lambda (p)
                 (unless (= (read-u8 p) 42) (error "file data mismatch")))))))
         (custom-task
          (worker
           (lambda ()
             (let ((port (make-custom-binary-input-port
                          "delayed input"
                          (lambda (bytes start count)
                            (thread-sleep! 0.03)
                            (bytevector-u8-set! bytes start 42)
                            1)
                          #f #f #f)))
               (call-with-port port
                 (lambda (p)
                   (unless (= (read-u8 p) 42) (error "custom port data mismatch")))))))))
    (allocate-workers 8 25000)
    (for-each virtual-thread-join! (list file-task custom-task server client))
    (tcp-close listener)))

(define (cancel-blocked count)
  (let loop ((left count) (samples '()))
    (if (= left 0)
        (begin (display "CANCEL ") (write samples) (newline))
        (let ((t (make-thread (lambda () (thread-sleep! 5)))))
          (thread-start! t)
          (thread-sleep! 0.002)
          (let ((begin (current-jiffy)))
            (thread-terminate! t)
            (loop (- left 1) (cons (micros begin) samples)))))))

(define (marks copy?)
  (with-continuation-marks (( 'a 1) ('b 2) ('c 3) ('d 4)
                            ('e 5) ('f 6) ('g 7) ('h 8))
    (let loop ((i 0) (sum 0))
      (if (= i 20000)
          (unless (= sum 160000) (error "invalid mark result"))
          (let* ((set (current-continuation-marks))
                 (value (if copy?
                            (vector-ref (car (continuation-mark-set->list* set '(a b c d e f g h))) 7)
                            (continuation-mark-set-first set 'h))))
            (loop (+ i 1) (+ sum value)))))))

(let ((mode (cadr (command-line))) (begin (current-jiffy)))
  (cond ((string=? mode "allocate") (allocate-workers 8 125000))
        ((string=? mode "mixed") (mixed (list-ref (command-line) 2)))
        ((string=? mode "cancel") (cancel-blocked 32))
        ((string=? mode "marks-lookup") (marks #f))
        ((string=? mode "marks-copy") (marks #t))
        (else (error "unknown workload" mode)))
  (display "BENCH ") (display (micros begin)) (newline))
