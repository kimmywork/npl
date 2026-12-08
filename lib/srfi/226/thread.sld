;; SRFI 226 thread component alias.
(define-library (srfi 226 thread)
  (export &thread make-thread-condition thread-condition?
          &uncaught-exception make-uncaught-exception-condition
          uncaught-exception-condition? uncaught-exception-condition-reason
          &thread-already-terminated make-thread-already-terminated-condition
          thread-already-terminated-condition?
          &thread-timeout make-thread-timeout-condition thread-timeout-condition?
          &thread-abandoned-mutex make-thread-abandoned-mutex-condition
          thread-abandoned-mutex-condition?
          current-thread thread? make-thread
          thread-start! thread-yield! thread-terminate!
          thread-schedule-terminate! thread-join!
          current-interrupt-level disable-interrupts! enable-interrupts!
          thread-interrupt!)
  (import (npl control threads)))
