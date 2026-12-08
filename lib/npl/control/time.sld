;; (npl control time) — SRFI 226 time component.
(define-library (npl control time)
  (export current-time time? seconds+)
  (import (scheme base)
          (only (npl thread)
                current-time time? time->seconds seconds->time))
  (begin
    (define (seconds+ t delta)
      (unless (time? t)
        (error "seconds+: expected a time object" t))
      (unless (real? delta)
        (error "seconds+: expected a real number" delta))
      (seconds->time (+ (time->seconds t) delta)))))
