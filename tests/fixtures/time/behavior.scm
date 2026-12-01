(define (report name value) (write (list name value)) (newline))
(define (raises? thunk)
  (guard (condition (#t #t)) (thunk) #f))

(define epoch (time-utc->date (make-time 'time-utc 0 0) 0))
(report 'epoch
        (list (date-year epoch) (date-month epoch) (date-day epoch)
              (date-hour epoch) (date-minute epoch) (date-second epoch)
              (date-zone-offset epoch)
              (date-week-day epoch)
              (date-year-day epoch)))
(report 'round-trip (time-second (date->time-utc epoch)))
(report 'format (date->string epoch "~Y-~m-~d ~H:~M:~S ~z"))
(report 'resolution (exact-integer? (time-resolution)))
(report 'monotonic (time-monotonic? (current-time 'time-monotonic)))
; time-thread needs a thread-CPU clock; the monotonic wall clock is not a
; substitute.  Both entry points must reject it instead of returning uptime.
(report 'thread-clock-unsupported
        (list (raises? (lambda () (current-time 'time-thread)))
              (raises? (lambda () (time-resolution 'time-thread)))))
(report 'difference
        (time-second
          (time-difference (make-time 'time-utc 0 10)
                           (make-time 'time-utc 0 3))))
(report 'add
        (time-second
          (add-duration (make-time 'time-utc 0 10)
                        (make-time 'time-duration 0 5))))
(report 'julian (date->julian-day epoch))
(report 'parsed
        (date->string
          (string->date "2001-02-03 04:05:06 +0000"
                        "~Y-~m-~d ~H:~M:~S ~z")
          "~Y-~m-~d ~H:~M:~S ~z"))
