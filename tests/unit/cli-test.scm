;; Unit tests for (npl cli args-fold)/(srfi 37) and (npl cli command-line)/(srfi 193).
(import (scheme base)
        (npl test)
        (srfi 37)
        (srfi 193)
        (npl internal script-path))

(test-begin "npl-cli")

(test-assert "srfi-37-option-accessors"
  (let* ((proc (lambda (opt name arg seed) seed))
         (opt (option '(#\v "verbose") #f #t proc)))
    (and (equal? (option-names opt) '(#\v "verbose"))
         (not (option-required-arg? opt))
         (option-optional-arg? opt)
         (eq? (option-processor opt) proc))))

(test-equal "srfi-37-args-fold-full"
  '((verbose #t) (unknown #\z) (output "out.txt") (level "3")
    operands ("-" "in.scm" "--not-an-opt"))
  (let* ((opt-v (option '(#\v "verbose") #f #f
                  (lambda (opt name arg opts ops)
                    (values (cons (list 'verbose #t) opts) ops))))
         (opt-o (option '(#\o "output") #t #f
                  (lambda (opt name arg opts ops)
                    (values (cons (list 'output arg) opts) ops))))
         (opt-l (option '(#\l "level") #f #t
                  (lambda (opt name arg opts ops)
                    (values (cons (list 'level (or arg "1")) opts) ops))))
         (unrec (lambda (opt name arg opts ops)
                  (values (cons (list 'unknown name) opts) ops)))
         (oper (lambda (operand opts ops)
                 (values opts (cons operand ops)))))
    (call-with-values
      (lambda ()
        (args-fold '("-vz" "-o" "out.txt" "--level=3" "-" "in.scm" "--" "--not-an-opt")
                   (list opt-v opt-o opt-l)
                   unrec
                   oper
                   '() '()))
      (lambda (opts ops)
        (append (reverse opts) (list 'operands (reverse ops)))))))

(test-equal "srfi-37-long-option-equals-edge"
  '((("=x" #f) ("level" "")))
  (let* ((opt-l (option '("level") #f #t
                  (lambda (opt name arg opts ops)
                    (values (cons (list name arg) opts) ops))))
         (unrec (lambda (opt name arg opts ops)
                  (values (cons (list name arg) opts) ops)))
         (oper (lambda (operand opts ops) (values opts ops))))
    (call-with-values
      (lambda ()
        (args-fold '("--=x" "--level=") (list opt-l) unrec oper '() '()))
      (lambda (opts ops) (list (reverse opts))))))

(test-assert "srfi-193-command-line-and-script"
  (let ((cl (command-line))
        (cn (command-name))
        (ca (command-args))
        (sf (script-file))
        (sd (script-directory)))
    (and (pair? cl)
         (string? (car cl))
         (or (eq? cn #f) (string? cn))
         (list? ca)
         (or (eq? sf #f) (string? sf))
         (or (eq? sd #f)
             (and (string? sd)
                  (char=? (string-ref sd (- (string-length sd) 1)) #\/))))))

(test-equal "internal-script-path-state"
  '("/tmp/x.scm" "/tmp/../kept.scm")
  (let ((previous (current-script-file)))
    (set-script-file! "/tmp/x.scm")
    (let ((current (current-script-file)))
      (set-script-file! previous)
      (list current (resolve-script-path "/tmp/../kept.scm")))))

(test-assert "internal-script-path-relative"
  (let ((resolved (resolve-script-path "relative.scm"))
        (rel-dotdot (resolve-script-path "../sub/kept.scm")))
    (and (string? resolved)
         (> (string-length resolved) (string-length "relative.scm"))
         (string=? (substring resolved (- (string-length resolved) 13)
                              (string-length resolved))
                   "/relative.scm")
         (string? rel-dotdot)
         (> (string-length rel-dotdot) (string-length "../sub/kept.scm"))
         (string=? (substring rel-dotdot (- (string-length rel-dotdot) 16)
                              (string-length rel-dotdot))
                   "/../sub/kept.scm"))))


(test-assert "args-fold-short-bundling-and-attached-arg"
  (let* ((opt-v (option '(#\v "verbose") #f #f
                        (lambda (o name arg flags ops)
                          (values (cons 'v flags) ops))))
         (opt-o (option '(#\o "out") #t #f
                        (lambda (o name arg flags ops)
                          (values (cons (cons 'o arg) flags) ops))))
         (opt-m (option '(#\m "mode") #f #t
                        (lambda (o name arg flags ops)
                          (values (cons (cons 'm arg) flags) ops)))))
    (let-values (((flags ops)
                  (args-fold '("-vofile.txt" "--out=" "--mode" "--mode=fast" "-" "--" "-v" "--out=x")
                             (list opt-v opt-o opt-m)
                             (lambda (o name arg flags ops)
                               (values (cons (list 'unk name) flags) ops))
                             (lambda (op flags ops)
                               (values flags (cons op ops)))
                             '() '())))
      (and (equal? (reverse flags)
                   '(v (o . "file.txt") (o . "") (m . #f) (m . "fast")))
           (equal? (reverse ops)
                   '("-" "-v" "--out=x"))))))

(test-assert "args-fold-invalid-option-constructor"
  (and (guard (e (else (error-object? e)))
         (option "not-a-list" #f #f (lambda args (apply values args))) #f)
       (guard (e (else (error-object? e)))
         (option '(#\a) #f #f "not-a-proc") #f)))

(test-end "npl-cli")
(finish-tests "npl-cli")
