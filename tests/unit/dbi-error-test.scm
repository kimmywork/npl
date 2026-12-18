(import (scheme base)
        (npl dbi)
        (npl dbi sqlite3)
        (npl test))

(test-begin "npl-dbi-errors")

(test-group "sqlite3-structured-errors"
  (dbi-with-connection 'sqlite3 ":memory:"
    (lambda (conn)
      (dbi-exec conn "PRAGMA foreign_keys = ON")
      (dbi-exec conn "CREATE TABLE parents (id INTEGER PRIMARY KEY)")
      (dbi-exec conn "CREATE TABLE users (id INTEGER PRIMARY KEY, email TEXT UNIQUE NOT NULL, age INTEGER CHECK(age >= 0), pid INTEGER REFERENCES parents(id))")
      (dbi-exec conn "INSERT INTO parents (id) VALUES (1)")
      (dbi-exec conn "INSERT INTO users (id, email, age, pid) VALUES (?, ?, ?, ?)"
                '(1 "a@example.com" 30 1))
      (test-equal 1 (dbi-changes conn))
      (test-equal 1 (dbi-last-insert-id conn))

      ;; 1. UNIQUE violation -> 23505
      (let ((caught #f))
        (guard (e ((dbi-error? e)
                   (set! caught e)))
          (dbi-exec conn "INSERT INTO users (id, email, age, pid) VALUES (2, 'a@example.com', 20, 1)"))
        (test-assert (dbi-error? caught))
        (test-equal "23505" (dbi-error-sqlstate caught))
        (test-assert (not (dbi-error-transient? caught)))
        (test-equal "users" (cdr (assq 'table (dbi-error-info caught))))
        (test-equal "users.email" (dbi-error-constraint caught)))

      ;; 2. NOT NULL violation -> 23502
      (let ((caught #f))
        (guard (e ((dbi-error? e) (set! caught e)))
          (dbi-exec conn "INSERT INTO users (id, email, age, pid) VALUES (3, ?, 20, 1)" '(#f)))
        (test-assert (dbi-error? caught))
        (test-equal "23502" (dbi-error-sqlstate caught)))

      ;; 3. CHECK violation -> 23514
      (let ((caught #f))
        (guard (e ((dbi-error? e) (set! caught e)))
          (dbi-exec conn "INSERT INTO users (id, email, age, pid) VALUES (4, 'b@example.com', -5, 1)"))
        (test-assert (dbi-error? caught))
        (test-equal "23514" (dbi-error-sqlstate caught)))

      ;; 4. FOREIGN KEY violation -> 23503
      (let ((caught #f))
        (guard (e ((dbi-error? e) (set! caught e)))
          (dbi-exec conn "INSERT INTO users (id, email, age, pid) VALUES (5, 'c@example.com', 25, 999)"))
        (test-assert (dbi-error? caught))
        (test-equal "23503" (dbi-error-sqlstate caught)))

      ;; 5. Syntax error -> 42601, and constraint metadata must be #f
      (let ((caught #f))
        (guard (e ((dbi-error? e) (set! caught e)))
          (dbi-exec conn "SELEC * FROM users"))
        (test-assert (dbi-error? caught))
        (test-equal "42601" (dbi-error-sqlstate caught))
        (test-equal #f (dbi-error-constraint caught)))

      ;; 5b. CHECK with decimal literal must not split expression as table.column
      (dbi-exec conn "CREATE TABLE checks (age REAL CHECK(age > 0.5))")
      (let ((caught #f))
        (guard (e ((dbi-error? e) (set! caught e)))
          (dbi-exec conn "INSERT INTO checks (age) VALUES (0)"))
        (test-assert (dbi-error? caught))
        (test-equal "23514" (dbi-error-sqlstate caught))
        (test-equal #f (cdr (assq 'table (dbi-error-info caught)))))

      ;; 5c. Bridge-side validation error (empty SQL) preserves original error message
      (let ((caught-msg #f))
        (guard (e ((error-object? e) (set! caught-msg (error-object-message e))))
          (dbi-prepare conn ""))
        (test-assert (string? caught-msg))
        (test-assert (not (string=? caught-msg "not an error"))))

      ;; 6. Transaction rollback on structured error
      (let ((rolled-back #f))
        (guard (e ((dbi-error? e) (set! rolled-back #t)))
          (dbi-with-transaction conn
            (lambda (c)
              (dbi-exec c "INSERT INTO users (id, email, age, pid) VALUES (10, 'tx@example.com', 40, 1)")
              ;; Trigger unique error to roll back
              (dbi-exec c "INSERT INTO users (id, email, age, pid) VALUES (11, 'a@example.com', 40, 1)"))))
        (test-equal #t rolled-back)
        (test-equal #f (dbi-query-one conn "SELECT id FROM users WHERE id = 10")))

      ;; 7. Parameter binding types: #f, integer, float, UTF-8, empty string, bytevector
      (dbi-exec conn "CREATE TABLE types_t (a TEXT, b INTEGER, c REAL, d BLOB, e TEXT)")
      (dbi-exec conn "INSERT INTO types_t VALUES (?, ?, ?, ?, ?)"
                (list "你好🌍" 42 3.25 #u8(0 1 2 255) ""))
      (let ((row (dbi-query-one conn "SELECT a, b, c, d, e FROM types_t")))
        (test-equal "你好🌍" (vector-ref row 0))
        (test-equal 42 (vector-ref row 1))
        (test-equal 3.25 (vector-ref row 2))
        (test-equal #u8(0 1 2 255) (vector-ref row 3))
        (test-equal "" (vector-ref row 4))))))

(test-group "transient-and-legacy-driver-compat"
  ;; Direct transient error check (based on SQLSTATE, not raw SQLite numeric codes)
  (let ((e-busy (make-dbi-error '((code . 5) (sqlstate . "40001") (message . "busy"))))
        (e-lock (make-dbi-error '((code . 6) (sqlstate . "55P03") (message . "locked"))))
        (e-uniq (make-dbi-error '((code . 2067) (sqlstate . "23505") (message . "unique"))))
        (e-other-drv (make-dbi-error '((code . 5) (sqlstate . "42000") (message . "other")))))
    (test-assert (dbi-error-transient? e-busy))
    (test-assert (dbi-error-transient? e-lock))
    (test-assert (not (dbi-error-transient? e-uniq)))
    (test-assert (not (dbi-error-transient? e-other-drv))))
  ;; Legacy driver without error-info callback raises plain error (dbi-error? -> #f)
  (dbi-register-driver!
    (make-dbi-driver 'legacy-dummy
      (lambda (dsn . _) 'handle)
      (lambda (h) #t)
      (lambda (h sql) (error "legacy boom"))
      (lambda (h sql) 'stmt)
      (lambda (s) #t)
      (lambda (s p) #t)
      (lambda (s) #f)
      (lambda (s) '#())
      (lambda (h) 0)
      (lambda (h) 0)))
  (let ((was-dbi-err 'unset))
    (guard (e (else (set! was-dbi-err (dbi-error? e))))
      (dbi-with-connection 'legacy-dummy ""
        (lambda (c) (dbi-exec c "BOOM"))))
    (test-equal #f was-dbi-err)))

(test-end "npl-dbi-errors")
(finish-tests "npl-dbi-errors")
