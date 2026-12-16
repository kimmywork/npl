;; Unit tests for (npl dbi) and bundled (npl dbi sqlite3).
(import (scheme base)
        (npl dbi)
        (npl dbi sqlite3)
        (npl test))

(test-begin "npl-dbi-sqlite3")

;; ---- 1. Driver registration & lookup ----

(test-assert "sqlite3-available" (sqlite3-available?))
(test-assert "sqlite3-version-string"
  (let ((v (sqlite3-version)))
    (and (string? v) (> (string-length v) 0))))
(test-assert "driver-registered" (dbi-driver? (dbi-driver 'sqlite3)))
(test-equal "driver-name" 'sqlite3 (dbi-driver-name (dbi-driver 'sqlite3)))
(test-assert "drivers-contains-sqlite3" (pair? (memq 'sqlite3 (dbi-drivers))))
(test-equal "unknown-driver-lookup-returns-false" #f (dbi-driver 'no-such-driver))
(test-error "open-unknown-driver-errors" (dbi-open 'no-such-driver ":memory:"))
(test-error "register-non-driver-errors" (dbi-register-driver! "not-a-driver"))

(test-assert "custom-driver-registration-and-replacement-no-duplicates"
  (let ((mk (lambda ()
              (make-dbi-driver 'dummy
                (lambda (dsn . _) dsn)
                (lambda (h) #t)
                (lambda (h sql) #t)
                (lambda (h sql) #f)
                (lambda (s) #t)
                (lambda (s p) #t)
                (lambda (s) #f)
                (lambda (s) #())
                (lambda (h) 0)
                (lambda (h) 0)))))
    (let ((d1 (mk))
          (d2 (mk)))
      (dbi-register-driver! d1)
      (dbi-register-driver! d2)
      (let ((count-dummy
              (let loop ((xs (dbi-drivers)) (n 0))
                (cond ((null? xs) n)
                      ((eq? (car xs) 'dummy) (loop (cdr xs) (+ n 1)))
                      (else (loop (cdr xs) n))))))
        (and (eq? d2 (dbi-driver 'dummy))
             (= 1 count-dummy))))))

;; ---- 2. Connection & statement lifecycle + closed/finalized guards ----

(test-assert "direct-open-double-close-and-closed-guards"
  (let ((c1 (dbi-open 'sqlite3 ":memory:"))
        (c2 (sqlite3-open ":memory:")))
    (let ((both-open (and (dbi-connection? c1) (dbi-connection-open? c1)
                          (eq? 'sqlite3 (dbi-connection-driver c1))
                          (dbi-connection? c2) (dbi-connection-open? c2))))
      (dbi-close c1)
      (dbi-close c1) ;; idempotent double close
      (dbi-close c2)
      (and both-open
           (not (dbi-connection-open? c1))
           (not (dbi-connection-open? c2))
           (test-raises? (lambda () (dbi-exec c1 "SELECT 1")))
           (test-raises? (lambda () (dbi-prepare c1 "SELECT 1")))
           (test-raises? (lambda () (dbi-changes c1)))
           (test-raises? (lambda () (dbi-last-insert-id c1)))
           (test-raises? (lambda () (dbi-with-transaction c1 (lambda (c) #t))))))))

(test-error "dbi-close-non-connection" (dbi-close "not-conn"))
(test-error "dbi-connection-driver-non-connection" (dbi-connection-driver "not-conn"))
(test-error "dbi-finalize-non-statement" (dbi-finalize "not-stmt"))

(test-assert "with-connection-closes-on-exception"
  (let ((captured #f))
    (let ((raised (test-raises?
                    (lambda ()
                      (dbi-with-connection 'sqlite3 ":memory:"
                        (lambda (conn)
                          (set! captured conn)
                          (error 'boom "forced")))))))
      (and raised (dbi-connection? captured) (not (dbi-connection-open? captured))))))

(test-assert "statement-double-finalize-and-use-after-finalize"
  (dbi-with-connection 'sqlite3 ":memory:"
    (lambda (conn)
      (let ((stmt (dbi-prepare conn "SELECT ?")))
        (dbi-finalize stmt)
        (dbi-finalize stmt) ;; idempotent
        (and (dbi-statement? stmt)
             (test-raises? (lambda () (dbi-bind! stmt '(1))))
             (test-raises? (lambda () (dbi-step stmt)))
             (test-raises? (lambda () (dbi-column-names stmt))))))))

;; ---- 3. Data types, extremes, NULL/'null/#t, vector params, binary BLOBs ----

(test-assert "sqlite3-all-types-and-extremes"
  (dbi-with-connection 'sqlite3 ":memory:"
    (lambda (conn)
      (let ((i64-min -9223372036854775808)
            (i64-max  9223372036854775807)
            (bin #u8(0 1 2 0 128 255 0))
            (sqli "'; DROP TABLE t; --"))
        (dbi-exec conn
          "CREATE TABLE t (id INTEGER PRIMARY KEY, i INTEGER, f REAL, s TEXT, b BLOB, n1 TEXT, n2 TEXT, flag INTEGER)")
        ;; List params with 'null and #t
        (dbi-exec conn
          "INSERT INTO t (i, f, s, b, n1, n2, flag) VALUES (?, ?, ?, ?, ?, ?, ?)"
          (list i64-min -1e100 "中文🚀éàü" bin #f 'null #t))
        ;; Vector params with i64-max, empty string, empty blob, SQLi payload
        (dbi-exec conn
          "INSERT INTO t (i, f, s, b, n1, n2, flag) VALUES (?, ?, ?, ?, ?, ?, ?)"
          (vector i64-max 3.141592653589793 sqli #u8() "" 'null #f))
        (let* ((rows (dbi-query conn "SELECT i, f, s, b, n1, n2, flag FROM t ORDER BY id"))
               (r1 (car rows))
               (r2 (cadr rows)))
          (and (= 2 (length rows))
               (= i64-min (vector-ref r1 0))
               (= -1e100 (vector-ref r1 1))
               (string=? "中文🚀éàü" (vector-ref r1 2))
               (equal? bin (vector-ref r1 3))
               (not (vector-ref r1 4))
               (not (vector-ref r1 5))
               (= 1 (vector-ref r1 6))
               (= i64-max (vector-ref r2 0))
               (< (abs (- (vector-ref r2 1) 3.141592653589793)) 1e-12)
               (string=? sqli (vector-ref r2 2))
               (equal? #u8() (vector-ref r2 3))
               (string=? "" (vector-ref r2 4))
               (not (vector-ref r2 5))
               (not (vector-ref r2 6))))))))

;; ---- 4. Prepared statement reuse, query helpers, DML counters, wide rows ----

(test-assert "prepared-statement-rebind-and-query-helpers"
  (dbi-with-connection 'sqlite3 ":memory:"
    (lambda (conn)
      ;; Multi-statement dbi-exec (2-arg)
      (dbi-exec conn
        "CREATE TABLE kv (k TEXT PRIMARY KEY, v INTEGER);
         INSERT INTO kv VALUES ('a', 10), ('b', 20), ('c', 30);")
      (let* ((stmt (dbi-prepare conn "SELECT k, v FROM kv WHERE v >= ? ORDER BY v"))
             (cols (dbi-column-names stmt)))
        ;; First bind & step
        (dbi-bind! stmt '(20))
        (let* ((a1 (dbi-step stmt))
               (a2 (dbi-step stmt))
               (a3 (dbi-step stmt)))
          ;; Re-bind same prepared statement with different parameter
          (dbi-bind! stmt #(30))
          (let* ((b1 (dbi-step stmt))
                 (b2 (dbi-step stmt)))
            (dbi-finalize stmt)
            ;; Query helpers on empty, single, and multi-row results
            (let ((empty-all (dbi-query-all conn "SELECT k FROM kv WHERE v > 999"))
                  (empty-one (dbi-query-one conn "SELECT k FROM kv WHERE v > 999"))
                  (empty-al  (dbi-query-alist conn "SELECT k FROM kv WHERE v > 999"))
                  (first-one (dbi-query-one conn "SELECT k, v FROM kv ORDER BY v"))
                  (alists    (dbi-query-alist conn "SELECT k AS key, v * 2 AS doubled FROM kv WHERE v < 30 ORDER BY v")))
              ;; DML changes & last-insert-id
              (dbi-exec conn "UPDATE kv SET v = v + 1 WHERE v >= ?" '(20))
              (let ((upd-ch (dbi-changes conn)))
                (dbi-exec conn "DELETE FROM kv WHERE k = ?" '("a"))
                (let ((del-ch (dbi-changes conn)))
                  (and (equal? #("k" "v") cols)
                       (equal? #("b" 20) a1)
                       (equal? #("c" 30) a2)
                       (not a3)
                       (equal? #("c" 30) b1)
                       (not b2)
                       (null? empty-all)
                       (not empty-one)
                       (null? empty-al)
                       (equal? #("a" 10) first-one)
                       (equal? '((("key" . "a") ("doubled" . 20))
                                 (("key" . "b") ("doubled" . 40)))
                               alists)
                       (= 2 upd-ch)
                       (= 1 del-ch)))))))))))

(test-assert "wide-row-over-32-columns"
  (dbi-with-connection 'sqlite3 ":memory:"
    (lambda (conn)
      ;; 40 columns exercises heap allocation path in make_false_vector (n > 32)
      (let* ((sql (let loop ((i 1) (acc "SELECT 1"))
                    (if (= i 40)
                        acc
                        (loop (+ i 1) (string-append acc ", " (number->string (+ i 1)))))))
             (row (dbi-query-one conn sql)))
        (and (vector? row)
             (= 40 (vector-length row))
             (= 1 (vector-ref row 0))
             (= 40 (vector-ref row 39)))))))

;; ---- 5. Parameter validation & SQL error paths ----

(test-assert "bind-and-sql-error-paths"
  (dbi-with-connection 'sqlite3 ":memory:"
    (lambda (conn)
      (dbi-exec conn "CREATE TABLE u (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE)")
      (dbi-exec conn "INSERT INTO u (id, name) VALUES (1, 'alice')")
      (let ((stmt (dbi-prepare conn "SELECT ?")))
        (let ((ok
                (and ;; Parameter validation errors
                     (test-raises? (lambda () (dbi-bind! stmt (cons 1 2))))
                     (test-raises? (lambda () (dbi-bind! stmt (list 1.0+2.0i))))
                     (test-raises? (lambda () (dbi-bind! stmt (list 'unsupported-sym))))
                     (test-raises? (lambda () (dbi-bind! stmt 42)))
                     (test-raises? (lambda () (dbi-bind! stmt (list (expt 2 70)))))
                     ;; Too many parameters for 1 placeholder
                     (test-raises? (lambda () (dbi-bind! stmt '(1 2))))
                     ;; Non-string SQL, empty SQL, syntax error
                     (test-raises? (lambda () (dbi-exec conn 123)))
                     (test-raises? (lambda () (dbi-prepare conn 123)))
                     (test-raises? (lambda () (dbi-prepare conn "")))
                     (test-raises? (lambda () (dbi-prepare conn "   ")))
                     (test-raises? (lambda () (dbi-exec conn "SELEC BAD SYNTAX")))
                     (test-raises? (lambda () (dbi-prepare conn "SELECT FROM WHERE")))
                     ;; Constraint violations (UNIQUE & NOT NULL)
                     (test-raises? (lambda () (dbi-exec conn "INSERT INTO u (id, name) VALUES (2, 'alice')")))
                     (test-raises? (lambda () (dbi-exec conn "INSERT INTO u (id, name) VALUES (3, ?)" '(#f)))))))
          (dbi-finalize stmt)
          ok)))))

;; ---- 6. Transactions: commit, rollback re-raise, and recovery ----

(test-assert "transaction-commit-rollback-and-recovery"
  (dbi-with-connection 'sqlite3 ":memory:"
    (lambda (conn)
      (dbi-exec conn "CREATE TABLE log (v TEXT)")
      (let ((res (dbi-with-transaction conn
                   (lambda (c)
                     (dbi-exec c "INSERT INTO log VALUES (?)" '("committed-1"))
                     'tx-ok))))
        ;; Rollback must undo insert AND re-raise the original error
        (let* ((err-msg
                 (guard (e ((error-object? e) (error-object-message e))
                           (else "other"))
                   (dbi-with-transaction conn
                     (lambda (c)
                       (dbi-exec c "INSERT INTO log VALUES (?)" '("rolled-back"))
                       (error "deliberate-tx-fail")))
                   "no-error"))
               (cnt-after-rb (vector-ref (dbi-query-one conn "SELECT COUNT(*) FROM log") 0)))
          ;; Subsequent transaction after rollback succeeds cleanly
          (dbi-with-transaction conn
            (lambda (c)
              (dbi-exec c "INSERT INTO log VALUES (?)" '("committed-2"))))
          (let ((rows (dbi-query-all conn "SELECT v FROM log ORDER BY rowid")))
            (and (eq? 'tx-ok res)
                 (string=? "deliberate-tx-fail" err-msg)
                 (= 1 cnt-after-rb)
                 (equal? '(#("committed-1") #("committed-2")) rows))))))))

(test-end "npl-dbi-sqlite3")
(finish-tests "npl-dbi-sqlite3")
