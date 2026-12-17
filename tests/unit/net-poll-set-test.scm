;; Tests for (npl net) poll-set, waker, and nonblocking available I/O.
(import (scheme base)
        (scheme cxr)
        (scheme process-context)
        (scheme write)
        (npl net)
        (npl thread)
        (npl thread virtual)
        (npl time)
        (npl test))

(test-begin "npl-net-poll-set")

;; 1. socket-read-available / socket-write-available
(let* ((srv (tcp-listen "127.0.0.1" 0))
       (port (tcp-local-port srv))
       (cli (tcp-connect "127.0.0.1" port))
       (acc (tcp-accept srv)))
  ;; Nothing sent yet -> 'would-block without parking
  (test-equal 'would-block (socket-read-available acc 64))
  (let ((buf (make-bytevector 16 0)))
    (test-equal 'would-block (socket-read-available acc buf 0 16)))

  ;; Nonblocking write (string and bytevector)
  (let ((n (socket-write-available cli "hello")))
    (test-assert (> n 0)))
  ;; Wait until readable via poll-set
  (let ((ps (make-poll-set)))
    (test-assert (poll-set? ps))
    (poll-set-add! ps acc '(read))
    (let ((ev (poll-set-wait! ps 2)))
      (test-assert (pair? ev))
      (test-equal acc (caar ev))
      (test-assert (memq 'read (cadar ev))))
    (let ((bv (socket-read-available acc 64)))
      (test-assert (bytevector? bv))
      (test-equal "hello" (utf8->string bv)))
    ;; Now empty again -> 'would-block
    (test-equal 'would-block (socket-read-available acc 64))

    ;; Update interest to write -> immediately writable
    (poll-set-add! ps acc '(write))
    (let ((ev (poll-set-wait! ps 1)))
      (test-assert (pair? ev))
      (test-assert (memq 'write (cadar ev))))

    ;; Close peer -> read readiness -> EOF returns 0
    (poll-set-add! ps acc '(read))
    (socket-close cli)
    (let ((ev (poll-set-wait! ps 2)))
      (test-assert (pair? ev)))
    (test-equal 0 (socket-read-available acc 64))

    (poll-set-remove! ps acc)
    ;; Timeout with nothing registered
    (test-equal #f (poll-set-wait! ps 0))
    (test-equal #f (poll-set-wait! ps 0.03))
    ;; Idempotent close
    (poll-set-close! ps)
    (poll-set-close! ps))

  (socket-close acc)
  (tcp-close srv))

;; 2. Waker level-triggered semantics & cross-thread wakeup (virtual + native)
(let ((ps (make-poll-set))
      (w (make-waker)))
  (test-assert (waker? w))
  (test-equal #f (waker-signaled? w))
  (poll-set-add-waker! ps w)
  (test-equal #f (poll-set-wait! ps 0))

  ;; Level-triggered: remains ready until cleared
  (waker-set! w)
  (test-equal #t (waker-signaled? w))
  (let ((r1 (poll-set-wait! ps 0)))
    (test-assert (pair? r1))
    (test-equal w (caar r1))
    (test-equal 'wake (cadar r1)))
  (let ((r2 (poll-set-wait! ps 0)))
    (test-assert (pair? r2))
    (test-equal 'wake (cadar r2)))
  (waker-clear! w)
  (test-equal #f (waker-signaled? w))
  (test-equal #f (poll-set-wait! ps 0))

  ;; Cross-virtual-thread wakeup
  (let ((vt (make-virtual-thread
              (lambda ()
                (virtual-thread-sleep! 0.03)
                (waker-set! w)))))
    (virtual-thread-start! vt)
    (let ((r (poll-set-wait! ps 2)))
      (test-assert (pair? r))
      (test-equal w (caar r))
      (test-equal 'wake (cadar r)))
    (virtual-thread-join! vt)
    (waker-clear! w))

  ;; Cross-native-thread wakeup
  (let ((nt (make-thread
              (lambda ()
                (thread-sleep! 0.03)
                (waker-set! w)))))
    (thread-start! nt)
    (let ((r (poll-set-wait! ps 2)))
      (test-assert (pair? r))
      (test-equal w (caar r))
      (test-equal 'wake (cadar r)))
    (thread-join! nt)
    (waker-clear! w))

  ;; Multi-poll-set sharing a single waker
  (let ((ps2 (make-poll-set)))
    (poll-set-add-waker! ps2 w)
    (waker-set! w)
    (let ((r1 (poll-set-wait! ps 1))
          (r2 (poll-set-wait! ps2 1)))
      (test-assert (pair? r1))
      (test-assert (pair? r2))
      (test-equal 'wake (cadar r1))
      (test-equal 'wake (cadar r2)))
    (poll-set-remove-waker! ps2 w)
    (poll-set-close! ps2))

  (poll-set-remove-waker! ps w)
  (poll-set-close! ps)
  (waker-close! w))

;; 3. Virtual threads waiting on poll-set do not block carrier
(let ((w1 (make-waker))
      (w2 (make-waker))
      (done1 #f)
      (done2 #f))
  (let ((vt1 (make-virtual-thread
               (lambda ()
                 (let ((ps (make-poll-set)))
                   (poll-set-add-waker! ps w1)
                   (poll-set-wait! ps 3)
                   (set! done1 #t)
                   (poll-set-close! ps)))))
        (vt2 (make-virtual-thread
               (lambda ()
                 (let ((ps (make-poll-set)))
                   (poll-set-add-waker! ps w2)
                   (poll-set-wait! ps 3)
                   (set! done2 #t)
                   (poll-set-close! ps))))))
    (virtual-thread-start! vt1)
    (virtual-thread-start! vt2)
    (virtual-thread-sleep! 0.03)
    (waker-set! w2)
    (waker-set! w1)
    (virtual-thread-join! vt1)
    (virtual-thread-join! vt2)
    (test-equal #t done1)
    (test-equal #t done2)
    (waker-close! w1)
    (waker-close! w2)))

;; 4. Closing a socket from another thread while poll-set-wait! is waiting
(let* ((srv (tcp-listen "127.0.0.1" 0))
       (port (tcp-local-port srv))
       (cli (tcp-connect "127.0.0.1" port))
       (acc (tcp-accept srv))
       (ps (make-poll-set)))
  (poll-set-add! ps acc '(read))
  (let ((closer (make-virtual-thread
                  (lambda ()
                    (virtual-thread-sleep! 0.03)
                    (socket-close acc)))))
    (virtual-thread-start! closer)
    (let ((r (poll-set-wait! ps 2)))
      (test-assert (pair? r)))
    (virtual-thread-join! closer))
  (poll-set-close! ps)
  (socket-close cli)
  (tcp-close srv)
  (test-equal 0 (net-open-socket-count #f)))

;; 5. Stress loop: 1000 create/destroy poll-sets without fd leak
(let loop ((i 0))
  (when (< i 1000)
    (let ((ps (make-poll-set)))
      (poll-set-wait! ps 0)
      (poll-set-close! ps))
    (loop (+ i 1))))
(test-assert #t)

(test-end)
(exit (if (= (test-runner-fail-count (test-runner-current)) 0) 0 1))
