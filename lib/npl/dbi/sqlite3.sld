;; (npl dbi sqlite3) — Bundled SQLite3 driver for (npl dbi).
;;
;; Uses the self-contained libnpl_sqlite3 native package (built from the
;; official SQLite3 amalgamation with zero external runtime dependencies)
;; and automatically registers the 'sqlite3 driver in (npl dbi) with
;; structured SQLSTATE error mapping.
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
       (define-c-primitive (%sqlite3-ext-errcode (db any)) any "npl_sqlite3_extended_errcode")
       (define-c-primitive (%sqlite3-errmsg (db any)) any "npl_sqlite3_errmsg")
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
       (define %sqlite3-ext-errcode #f)
       (define %sqlite3-errmsg #f)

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
                           (set! %sqlite3-ext-errcode (ffi-procedure "npl_sqlite3_extended_errcode" 1))
                           (set! %sqlite3-errmsg (ffi-procedure "npl_sqlite3_errmsg" 1))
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

    ;; ---- SQLite3 Extended Error Code -> SQLSTATE Mapping ----
    (define (str-contains? hay needle)
      (let ((hlen (string-length hay))
            (nlen (string-length needle)))
        (if (> nlen hlen)
            #f
            (let loop ((i 0))
              (cond
                ((> (+ i nlen) hlen) #f)
                ((string=? (substring hay i (+ i nlen)) needle) #t)
                (else (loop (+ i 1))))))))

    ;; Extract constraint/table only for SQLITE_CONSTRAINT (primary code 19).
    ;; Parse table.column only for constraint types that emit that format (UNIQUE/PK/NOT NULL),
    ;; not CHECK expressions like "age > 0.5".
    (define (extract-constraint-and-table ext-code msg)
      (if (not (= (remainder ext-code 256) 19))
          (values #f #f)
          (let ((find-ch (lambda (s ch)
                           (let ((n (string-length s)))
                             (let loop ((i 0))
                               (cond
                                 ((>= i n) #f)
                                 ((char=? (string-ref s i) ch) i)
                                 (else (loop (+ i 1)))))))))
            (let ((colon (find-ch msg #\:)))
              (if (and colon (< (+ colon 2) (string-length msg)))
                  (let ((rest (substring msg (+ colon 2) (string-length msg)))
                        (table-col-code? (or (= ext-code 2067)   ;; UNIQUE
                                             (= ext-code 1555)   ;; PRIMARYKEY
                                             (= ext-code 1299)))) ;; NOTNULL
                    (if table-col-code?
                        (let ((dot (find-ch rest #\.)))
                          (if dot
                              (values rest (substring rest 0 dot))
                              (values rest #f)))
                        (values rest #f)))
                  (values #f #f))))))

    (define (sqlite3-code->sqlstate ext-code msg)
      (let ((primary (remainder ext-code 256)))
        (cond
          ;; Extended constraint codes
          ((or (= ext-code 2067) (= ext-code 1555)) "23505") ;; UNIQUE / PRIMARYKEY
          ((= ext-code 787)  "23503")                        ;; FOREIGNKEY
          ((= ext-code 1299) "23502")                        ;; NOTNULL
          ((= ext-code 275)  "23514")                        ;; CHECK
          ((= primary 19)    "23000")                        ;; generic CONSTRAINT
          ;; Contention / transient
          ((= primary 5)     "40001")                        ;; BUSY
          ((= primary 6)     "55P03")                        ;; LOCKED
          ;; Data / parameter / syntax
          ((= primary 20)    "22P02")                        ;; MISMATCH
          ((= primary 25)    "22023")                        ;; RANGE
          ((= primary 8)     "25006")                        ;; READONLY
          ((= primary 13)    "53100")                        ;; FULL
          ((= primary 10)    "58030")                        ;; IOERR
          ((= primary 11)    "XX000")                        ;; CORRUPT
          ((= primary 1)
           (if (str-contains? msg "syntax error") "42601" "42000"))
          (else "HY000"))))

    (define (sqlite3-extract-error-info db-handle raw-err)
      (let ((code (if db-handle (%sqlite3-ext-errcode db-handle) 0)))
        ;; Code 0 (SQLITE_OK) means the failure was bridge-side validation (e.g. empty SQL
        ;; or invalid parameter container), not a SQLite error: return #f to preserve raw-err.
        (if (= code 0)
            #f
            (let* ((msg (let ((m (%sqlite3-errmsg db-handle)))
                          (if (> (string-length m) 0)
                              m
                              (if (error-object? raw-err) (error-object-message raw-err) "SQLite3 error"))))
                   (ss  (sqlite3-code->sqlstate code msg)))
              (let-values (((constraint table) (extract-constraint-and-table code msg)))
                (list (cons 'code code)
                      (cons 'sqlstate ss)
                      (cons 'message msg)
                      (cons 'constraint constraint)
                      (cons 'table table)
                      (cons 'detail msg)))))))

    (define %sqlite3-driver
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
        (lambda (h) (%sqlite3-last-id h))))

    (dbi-driver-set-error-info! %sqlite3-driver sqlite3-extract-error-info)
    (dbi-register-driver! %sqlite3-driver)))
