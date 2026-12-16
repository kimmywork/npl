;; Differential native-vs-REPL behavior for Wave 1–3 stdlib libraries.

(define (emit tag val)
  (display tag)
  (display ":")
  (write val)
  (newline))

;; 1. Wave 1: SRFI 37 args-fold
(let* ((opt-v (option '(#\v "verbose") #f #f
                      (lambda (o name arg flags ops)
                        (values (cons 'verbose flags) ops))))
       (opt-o (option '(#\o "out") #t #f
                      (lambda (o name arg flags ops)
                        (values (cons (cons 'out arg) flags) ops)))))
  (let-values (((flags ops)
                (args-fold '("-vo" "a.out" "--out=b.out" "--" "-v" "file.scm")
                           (list opt-v opt-o)
                           (lambda (o name arg flags ops) (values flags ops))
                           (lambda (op flags ops) (values flags (cons op ops)))
                           '() '())))
    (emit "cli" (list (reverse flags) (reverse ops)))))

;; 2. Wave 1: SRFI 27/194 deterministic PRNG + SRFI 180 JSON
(let ((s (make-random-source)))
  (random-source-pseudo-randomize! s 11 29)
  (let* ((st (random-source-state-ref s))
         (g1 (with-random-source s (lambda () (make-random-integer-generator 10 20))))
         (a (list (g1) (g1) (g1))))
    (random-source-state-set! s st)
    (let* ((g2 (with-random-source s (lambda () (make-random-integer-generator 10 20))))
           (b (list (g2) (g2) (g2))))
      (emit "random" (list (equal? a b) (clamp-real-number 0.0 1.0 2.5))))))

(let ((out (open-output-string)))
  (json-write '((k . "v") (xs . #(1 #t null))) out)
  (emit "json" (json-read (open-input-string (get-output-string out)))))

;; 3. Wave 2A: SRFI 14/175/115
(let-values (((diff inter) (char-set-diff+intersection (string->char-set "abcd")
                                                       (string->char-set "cdef"))))
  (emit "charset" (list (char-set-size diff) (char-set-size inter)
                        (ascii-mirror-bracket #\[) (ascii-ci=? #\a #\A))))

(emit "regexp" (list (regexp-replace-all '(+ numeric) "a12b345c" "#")
                     (regexp-partition '(+ numeric) "x9y")))

;; 4. Wave 2B: SRFI 181/192 custom port + SRFI 275 URI/IRI
(let* ((data #u8(10 20 30 40))
       (pos 0)
       (p (make-custom-binary-input-port
            "diff-bin"
            (lambda (bv start count)
              (let ((n (min (- (bytevector-length data) pos) count)))
                (let loop ((i 0))
                  (when (< i n)
                    (bytevector-u8-set! bv (+ start i) (bytevector-u8-ref data (+ pos i)))
                    (loop (+ i 1))))
                (set! pos (+ pos n))
                n))
            (lambda () pos)
            (lambda (np) (set! pos np) #t)
            #f)))
  (set-port-position! p 2)
  (let ((v (list (port-position p) (read-u8 p))))
    (close-port p)
    (emit "port" v)))

(let* ((base (string->iri "http://example.com/a/b/c"))
       (res (resolve-iri (string->iri "../café") base))
       (u (iri->uri res)))
  (emit "uri" (list (iri->string res) (uri->string u))))

;; 5. Wave 3: PEG + LALR + Reader + Readline
(let* ((num (peg-map string->number (peg-capture (peg-many1 (peg-char char-numeric?)))))
       (g (make-peg-grammar 'e
            (list (cons 'e (peg-map (lambda (v) (+ (car v) (caddr v)))
                                    (peg-seq num (peg-lit "+") num))))))
       (lalr (make-lalr-parser '(num +)
               (list (list 'e '(num + num) (lambda (a _ b) (+ a b))))
               '()))
       (toks (list (make-lalr-token 'num 19) '+ (make-lalr-token 'num 23)))
       (v-lalr (lalr-parse lalr (lambda ()
                                  (if (null? toks) 'eof
                                      (let ((t (car toks))) (set! toks (cdr toks)) t))))))
  (emit "parse" (list (peg-parse g "19+23") v-lalr)))

(let ((rt (make-readtable)))
  (set-macro-character! rt #\@ (lambda (port ch) (list 'at (read port))))
  (emit "reader" (read-with-readtable rt (open-input-string "@ok"))))

(let* ((bytes (bytevector 97 98 27 91 68 88 13)) ; "ab", Left, 'X', Enter -> "aXb"
       (idx 0)
       (line (readline-edit "> "
               (lambda ()
                 (if (>= idx (bytevector-length bytes)) #f
                     (let ((b (bytevector-u8-ref bytes idx)))
                       (set! idx (+ idx 1)) b)))
               (open-output-string))))
  (emit "readline" line))
