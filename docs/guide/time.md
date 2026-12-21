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
