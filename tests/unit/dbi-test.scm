;; Unit tests for (npl dbi) and bundled (npl dbi sqlite3).
(import (scheme base)
        (npl dbi)
        (npl dbi sqlite3)
        (npl test))

(test-begin "npl-dbi-sqlite3")

;; Driver registration & bundled SQLite3 availability
(test-assert "sqlite3-available" (sqlite3-available?))
(test-assert "sqlite3-version-string"
  (let ((v (sqlite3-version)))
    (and (string? v) (> (string-length v) 0))))
(test-assert "driver-registered" (dbi-driver? (dbi-driver 'sqlite3)))
(test-equal "driver-name" 'sqlite3 (dbi-driver-name (dbi-driver 'sqlite3)))
(test-assert "drivers-contains-sqlite3" (pair? (memq 'sqlite3 (dbi-drivers))))

;; Custom dummy driver registration smoke check
(test-assert "custom-driver-registration"
  (let ((dummy (make-dbi-driver 'dummy
                 (lambda (dsn . _) dsn)
                 (lambda (h) #t)
                 (lambda (h sql) #t)
                 (lambda (h sql) #f)
                 (lambda (s) #t)
                 (lambda (s p) #t)
                 (lambda (s) #f)
                 (lambda (s) #())
                 (lambda (h) 0)
                 (lambda (h) 0))))
    (dbi-register-driver! dummy)
    (eq? dummy (dbi-driver 'dummy))))

;; End-to-end SQLite3 in-memory CRUD, prepared statements, types, and transactions
(test-assert "sqlite3-crud-prepared-and-transactions"
  (dbi-with-connection 'sqlite3 ":memory:"
    (lambda (conn)
      (dbi-exec conn
        "CREATE TABLE items (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, score REAL, raw BLOB, note TEXT)")
      (dbi-exec conn
        "INSERT INTO items (name, score, raw, note) VALUES (?, ?, ?, ?)"
        (list "alpha" 9.5 #u8(1 2 3 255) #f))
      (let ((id1 (dbi-last-insert-id conn))
            (ch1 (dbi-changes conn)))
        (dbi-exec conn
          "INSERT INTO items (name, score, raw, note) VALUES (?, ?, ?, ?)"
          (list "中文测试" -42.25 #u8() "ok"))
        (let* ((id2 (dbi-last-insert-id conn))
               (rows (dbi-query conn "SELECT id, name, score, raw, note FROM items ORDER BY id"))
               (r1 (car rows))
               (r2 (cadr rows))
               (all1 (dbi-query-all conn "SELECT id FROM items WHERE name = ?" '("alpha")))
               (one (dbi-query-one conn "SELECT name, score FROM items WHERE id = ?" '(2)))
               (alists (dbi-query-alist conn "SELECT id, name FROM items WHERE id = ?" '(1)))
               (stmt (dbi-prepare conn "SELECT id, name FROM items WHERE id >= ? ORDER BY id"))
               (is-stmt (dbi-statement? stmt))
               (cols (dbi-column-names stmt)))
          (dbi-bind! stmt '(1))
          (let* ((s1 (dbi-step stmt))
                 (s2 (dbi-step stmt))
                 (s3 (dbi-step stmt)))
            (dbi-finalize stmt)
            (dbi-with-transaction conn
              (lambda (c)
                (dbi-exec c "INSERT INTO items (name, score) VALUES (?, ?)" '("committed" 1.0))))
            (let ((cnt-commit (vector-ref (dbi-query-one conn "SELECT COUNT(*) FROM items") 0)))
              (guard (err (else #t))
                (dbi-with-transaction conn
                  (lambda (c)
                    (dbi-exec c "INSERT INTO items (name, score) VALUES (?, ?)" '("rolled-back" 2.0))
                    (error 'tx-test "force rollback"))))
              (let ((cnt-rollback (vector-ref (dbi-query-one conn "SELECT COUNT(*) FROM items") 0)))
                (and (dbi-connection? conn)
                     (dbi-connection-open? conn)
                     (eq? 'sqlite3 (dbi-connection-driver conn))
                     (= 1 id1) (= 1 ch1) (= 2 id2)
                     (= 2 (length rows))
                     (= 1 (vector-ref r1 0))
                     (string=? "alpha" (vector-ref r1 1))
                     (= 9.5 (vector-ref r1 2))
                     (equal? #u8(1 2 3 255) (vector-ref r1 3))
                     (not (vector-ref r1 4))
                     (string=? "中文测试" (vector-ref r2 1))
                     (equal? #u8() (vector-ref r2 3))
                     (string=? "ok" (vector-ref r2 4))
                     (= 1 (length all1))
                     (string=? "中文测试" (vector-ref one 0))
                     (= -42.25 (vector-ref one 1))
                     (equal? '((("id" . 1) ("name" . "alpha"))) alists)
                     is-stmt
                     (equal? #("id" "name") cols)
                     (equal? #(1 "alpha") s1)
                     (equal? #(2 "中文测试") s2)
                     (not s3)
                     (= 3 cnt-commit)
                     (= 3 cnt-rollback))))))))))

;; Parameter validation: improper list and complex number rejection
(test-assert "sqlite3-bind-validation"
  (dbi-with-connection 'sqlite3 ":memory:"
    (lambda (conn)
      (let* ((stmt (dbi-prepare conn "SELECT ?"))
             (bad-improper (guard (e (else (error-object? e)))
                             (dbi-bind! stmt (cons 1 2))))
             (bad-complex (guard (e (else (error-object? e)))
                            (dbi-bind! stmt (list 1.0+2.0i)))))
        (dbi-finalize stmt)
        (and bad-improper bad-complex)))))

;; Direct dbi-open / sqlite3-open / dbi-close checks
(test-assert "direct-open-and-close"
  (let ((c1 (dbi-open 'sqlite3 ":memory:"))
        (c2 (sqlite3-open ":memory:")))
    (let ((both-open (and (dbi-connection-open? c1) (dbi-connection-open? c2))))
      (dbi-close c1)
      (dbi-close c2)
      (and both-open
           (not (dbi-connection-open? c1))
           (not (dbi-connection-open? c2))))))

(test-end)
