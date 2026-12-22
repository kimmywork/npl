;; Exercise the Scheme argument-error path while multiple carriers allocate
;; bytevectors and retain their contents across scheduler yields.
(import (scheme base) (npl test) (npl thread virtual))

(define (expected-argument-error? value)
  (guard (condition
           ((error-object? condition)
            (let ((irritants (error-object-irritants condition)))
              (and (pair? irritants)
                   (eq? value (car irritants))
                   (string=? "bytevector-length: expected a bytevector"
                             (error-object-message condition))))))
    (bytevector-length value)
    #f))

(define (worker seed)
  (let loop ((iteration 0))
    (if (= iteration 256)
        iteration
        (let* ((data (make-bytevector 256 seed))
               (wrong-type (list data iteration)))
          (bytevector-u8-set! data 0 42)
          (virtual-thread-yield!)
          (if (and (expected-argument-error? wrong-type)
                   (= (bytevector-length data) 256)
                   (= (bytevector-u8-ref data 0) 42)
                   (= (bytevector-u8-ref data 255) seed))
              (loop (+ iteration 1))
              (error "bytevector or its argument error changed across a yield"
                     seed iteration))))))

(test-begin "concurrent-bytevector-errors")
(let ((threads (map (lambda (seed)
                      (make-virtual-thread (lambda () (worker seed))))
                    '(1 2 3 4 5 6 7 8))))
  (for-each virtual-thread-start! threads)
  (for-each (lambda (thread)
              (test-equal "all errors caught and bytevectors intact"
                          256 (virtual-thread-join! thread)))
            threads))
(test-end "concurrent-bytevector-errors")
(finish-tests "concurrent-bytevector-errors")
