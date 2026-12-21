# Format timestamps and measure elapsed time

Use a UTC clock for timestamps you persist or exchange, and a monotonic clock for measuring elapsed time. The system wall clock can change while a program runs.

## Format a UTC timestamp

```scheme
(import (scheme base) (scheme write) (npl time))

(define epoch (time-utc->date (make-time time-utc 0 0) 0))
(display (date->string epoch "~Y-~m-~d ~H:~M:~S ~z"))
(newline)
```

This prints `1970-01-01 00:00:00 +0000`. Replace `(make-time time-utc 0 0)` with `(current-time time-utc)` for a current timestamp. The last `0` sets the zone offset explicitly; `current-date` without an offset uses the host's local zone.

## Measure a duration

Take `(current-time time-monotonic)` before and after the operation, then compute `(time-difference end start)`. Read its seconds and nanoseconds with `time-second` and `time-nanosecond`. Do not convert monotonic readings to calendar dates. NPL has no leap-second table or timezone-name database in this library; use explicit offsets for repeatable formatting. See [SRFI 19](https://srfi.schemers.org/srfi-19/srfi-19.html) for the format directives.

## Parse an explicit timezone and compare instants

A date contains calendar fields and an offset, while a UTC time represents an instant. Parse the offset with the same format as the input. Convert both to UTC before comparing instants.

```scheme doc-run
(import (scheme base) (scheme write) (npl time))

(define fmt "~Y-~m-~d ~H:~M:~S ~z")
(define india (string->date "1970-01-01 05:30:00 +0530" fmt))
(define utc (date->time-utc india))
(define later (add-duration utc (make-time time-duration 0 90)))
(display (date->string (time-utc->date utc 0) fmt))
(newline)
(display (date->string (time-utc->date later 0) fmt))
(newline)
;; 1970-01-01 00:00:00 +0000
;; 1970-01-01 00:01:30 +0000
```

`make-time` takes the time kind, nanoseconds and then seconds. Parsing without explicit fields defaults to values based on the UNIX epoch and a zero zone offset. `~z` is the numeric timezone offset; `~Z` cannot emit a named timezone because NPL does not ship a timezone database. Preserve the external offset if it is meaningful for display rather than silently replacing it with the machine's local offset.

### Measure the right clock

```scheme doc-run
(import (scheme base) (scheme write) (npl time))

(define a (make-time time-monotonic 900000000 12))
(define b (make-time time-monotonic 100000000 13))
(define elapsed (time-difference b a))
(write (list (time-second elapsed) (time-nanosecond elapsed)))
(newline)
;; (0 200000000)
```

The subtraction normalizes the seconds/nanoseconds pair rather than producing a negative nanosecond field. Use two readings of the same kind from `current-time` in real code. The `time-thread` clock measures CPU time for the OS thread, not elapsed time for a virtual thread. Check `time-resolution` for the chosen kind before treating the nanosecond field as nanosecond measurement precision. Use `time-difference` before formatting a duration; use `date->julian-day` and related converters if your domain calls for day counts rather than UTC seconds.
