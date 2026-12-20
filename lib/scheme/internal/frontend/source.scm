; Top-level parsing and recursive relative include expansion.

(define (parse-all cur acc)
  (if (= (peek-kind cur) 7)
      (rev acc)
      (begin
        (cell-set! DATUM-LABELS ())
        (cell-set! ACTIVE-DATUM-LABELS ())
        (parse-all cur (cons (parse-raw-expr cur) acc)))))

(define (include-form? form)
  (if (pair? form)
      (if (datum-symbol? (car form))
          (string=? (datum-symbol-name (car form)) "include")
          #f)
      #f))

(define (append-forms left right)
  (if (null? left)
      right
      (cons (car left) (append-forms (cdr left) right))))

(define (path-separator-byte? byte)
  (if (= byte 47)
      #t
      (if (= byte 92) (npl_platform_feature "windows") #f)))

(define (path-dir-at path index)
  (if (< index 0)
      ""
      (if (path-separator-byte? (string-byte-ref path index))
          (substring path 0 (+ index 1))
          (path-dir-at path (- index 1)))))

(define (path-dir path)
  (path-dir-at path (- (string-length path) 1)))

(define (source-absolute-path? path)
  (let ((len (string-length path)))
    (if (= len 0)
        #f
        (if (path-separator-byte? (string-byte-ref path 0))
            #t
            (if (npl_platform_feature "windows")
                (if (>= len 3)
                    (if (= (string-byte-ref path 1) 58)
                        (path-separator-byte? (string-byte-ref path 2))
                        #f)
                    #f)
                #f)))))

(define (resolve-include-path base path)
  (if (source-absolute-path? path) path (string-append base path)))

(define (parse-source-text-with-fold source fold-case)
  ; Reader feature directives are per source file, not per compiler process.
  (cell-set! LEX-SRFI-88 #f)
  (cell-set! LEX-NEOTERIC #f)
  (cell-set! LEX-FOLD-CASE fold-case)
  (cell-set! LEX-PENDING-SPACE #t)
  (check-parens source 0 1 1 () 0)
  (let ((cur (cell (lex-loop source 0 ()))))
    (parse-all cur ())))

(define (parse-source-text source)
  (parse-source-text-with-fold source #f))

(define SOURCE-LOC-HOOK (cell #f))

(define (parse-source-file path)
  (parse-source-file-fold path #f))

(define (parse-source-file-text path text fold-case)
  (parse-source-file-input path text text fold-case))

(define (parse-source-file-input path original text fold-case)
  (let ((hook (cell-get SOURCE-LOC-HOOK)))
    (if hook (hook path text) 0))
  (if (cell-get PROFILE-MODE)
      (profile-read-file path original (lambda () (parse-source-text-with-fold text fold-case)))
      (parse-source-text-with-fold text fold-case)))

(define (parse-source-file-fold path fold-case)
  (parse-source-file-text path (read-file path) fold-case))

(define (expand-include-paths paths base stack)
  (if (null? paths)
      ()
      (if (datum-string? (car paths))
          (let ((path (resolve-include-path
                        base (datum-string-text (car paths)))))
            (if (string-member? path stack)
                (fatal (string-append "include cycle: " path)))
            (append-forms
              (expand-includes (parse-source-file path)
                               (path-dir path)
                               (cons path stack))
              (expand-include-paths (cdr paths) base stack)))
          (fatal "include path must be a string"))))

(define (expand-includes forms base stack)
  (if (null? forms)
      ()
      (if (include-form? (car forms))
          (append-forms
            (expand-include-paths (cdr (car forms)) base stack)
            (expand-includes (cdr forms) base stack))
          (cons (car forms)
                (expand-includes (cdr forms) base stack)))))
