;; (npl dbi sqlite3) — Bundled SQLite3 driver for (npl dbi).
;;
;; Uses the self-contained libnpl_sqlite3 native package (built from the
;; official SQLite3 amalgamation with zero external runtime dependencies)
;; and automatically registers the 'sqlite3 driver in (npl dbi).
(define-library (npl dbi sqlite3)
  (export sqlite3-available?
          sqlite3-version
          sqlite3-open)
  (import (scheme base)
          (npl ffi)
          (npl native)
          (npl dbi))
  (begin
    (native-package "npl_sqlite3"))
  (cond-expand
    (npl-native-linked
     (begin
       (define-c-primitive (%sqlite3-available (ignored any)) any "npl_sqlite3_available")
       (define-c-primitive (%sqlite3-version (ignored any)) any "npl_sqlite3_version")
       (define-c-primitive (%sqlite3-open (path any)) any "npl_sqlite3_open")
       (define-c-primitive (%sqlite3-close (db any)) any "npl_sqlite3_close")
       (define-c-primitive (%sqlite3-exec (db any) (sql any)) any "npl_sqlite3_exec")
       (define-c-primitive (%sqlite3-prepare (db any) (sql any)) any "npl_sqlite3_prepare")
       (define-c-primitive (%sqlite3-finalize (stmt any)) any "npl_sqlite3_finalize")
       (define-c-primitive (%sqlite3-bind (stmt any) (params any)) any "npl_sqlite3_bind")
       (define-c-primitive (%sqlite3-step (stmt any)) any "npl_sqlite3_step")
       (define-c-primitive (%sqlite3-column-names (stmt any)) any "npl_sqlite3_column_names")
       (define-c-primitive (%sqlite3-changes (db any)) any "npl_sqlite3_changes")
       (define-c-primitive (%sqlite3-last-id (db any)) any "npl_sqlite3_last_insert_rowid")
       (define (ensure-sqlite3-loaded!)
         (if (%sqlite3-available #f) #t #f))))
    (else
     (begin
       (define *sqlite3-loaded?* #f)
       (define %sqlite3-available #f)
       (define %sqlite3-version #f)
       (define %sqlite3-open #f)
       (define %sqlite3-close #f)
       (define %sqlite3-exec #f)
       (define %sqlite3-prepare #f)
       (define %sqlite3-finalize #f)
       (define %sqlite3-bind #f)
       (define %sqlite3-step #f)
       (define %sqlite3-column-names #f)
       (define %sqlite3-changes #f)
       (define %sqlite3-last-id #f)

       (define (ensure-sqlite3-loaded!)
         (if *sqlite3-loaded?*
             (if (%sqlite3-available #f) #t #f)
             (let ((path (native-library-path "npl_sqlite3")))
               (if (not path)
                   #f
                   (let ((loaded (ffi-load-library path)))
                     (if (string? loaded)
                         #f
                         (begin
                           (set! %sqlite3-available (ffi-procedure "npl_sqlite3_available" 1))
                           (set! %sqlite3-version (ffi-procedure "npl_sqlite3_version" 1))
                           (set! %sqlite3-open (ffi-procedure "npl_sqlite3_open" 1))
                           (set! %sqlite3-close (ffi-procedure "npl_sqlite3_close" 1))
                           (set! %sqlite3-exec (ffi-procedure "npl_sqlite3_exec" 2))
                           (set! %sqlite3-prepare (ffi-procedure "npl_sqlite3_prepare" 2))
                           (set! %sqlite3-finalize (ffi-procedure "npl_sqlite3_finalize" 1))
                           (set! %sqlite3-bind (ffi-procedure "npl_sqlite3_bind" 2))
                           (set! %sqlite3-step (ffi-procedure "npl_sqlite3_step" 1))
                           (set! %sqlite3-column-names (ffi-procedure "npl_sqlite3_column_names" 1))
                           (set! %sqlite3-changes (ffi-procedure "npl_sqlite3_changes" 1))
                           (set! %sqlite3-last-id (ffi-procedure "npl_sqlite3_last_insert_rowid" 1))
                           (set! *sqlite3-loaded?* #t)
                           (if (%sqlite3-available #f) #t #f)))))))))))
  (begin
    (define (require-sqlite3! who)
      (unless (ensure-sqlite3-loaded!)
        (error who "bundled SQLite3 native library is not available")))

    (define (sqlite3-available?)
      (ensure-sqlite3-loaded!))

    (define (sqlite3-version)
      (require-sqlite3! 'sqlite3-version)
      (%sqlite3-version #f))

    (define (sqlite3-open path)
      (dbi-open 'sqlite3 path))

    (dbi-register-driver!
      (make-dbi-driver
        'sqlite3
        (lambda (dsn . _)
          (require-sqlite3! 'dbi-open)
          (%sqlite3-open dsn))
        (lambda (h) (%sqlite3-close h))
        (lambda (h sql) (%sqlite3-exec h sql))
        (lambda (h sql) (%sqlite3-prepare h sql))
        (lambda (s) (%sqlite3-finalize s))
        (lambda (s params) (%sqlite3-bind s params))
        (lambda (s) (%sqlite3-step s))
        (lambda (s) (%sqlite3-column-names s))
        (lambda (h) (%sqlite3-changes h))
        (lambda (h) (%sqlite3-last-id h))))))
