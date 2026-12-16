; TSPL4 Section 12.11 (timer library), ported from (rnrs) to R7RS/NPL.
(define-library (tspl timer)
  (export start-timer stop-timer decrement-timer)
  (import (scheme base))
  (begin
    (define clock 0)
    (define handler #f)

    (define (start-timer ticks new-handler)
      (set! handler new-handler)
      (set! clock ticks))

    (define (stop-timer)
      (let ((time-left clock))
        (set! clock 0)
        time-left))

    (define (decrement-timer)
      (when (> clock 0)
        (set! clock (- clock 1))
        (when (= clock 0) (handler))))

    (define-syntax timed-lambda
      (syntax-rules ()
        ((_ formals exp1 exp2 ...)
         (lambda formals (decrement-timer) exp1 exp2 ...))))))
