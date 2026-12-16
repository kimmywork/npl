;; (npl char-set) — SRFI 14 Character-set Library.
;;
;; Represented as a normalized list of disjoint, non-adjacent inclusive
;; Unicode scalar-value intervals ((lo . hi) ...), excluding surrogates
;; (#xD800..#xDFFF).
(define-library (npl char-set)
  (export char-set?
          char-set=
          char-set<=
          char-set-hash
          char-set-cursor
          char-set-ref
          char-set-cursor-next
          end-of-char-set?
          char-set-fold
          char-set-unfold
          char-set-unfold!
          char-set-for-each
          char-set-map
          char-set-copy
          char-set
          list->char-set
          list->char-set!
          string->char-set
          string->char-set!
          char-set-filter
          char-set-filter!
          ucs-range->char-set
          ucs-range->char-set!
          ->char-set
          char-set-size
          char-set-count
          char-set->list
          char-set->string
          char-set-contains?
          char-set-every
          char-set-any
          char-set-adjoin
          char-set-adjoin!
          char-set-delete
          char-set-delete!
          char-set-complement
          char-set-complement!
          char-set-union
          char-set-union!
          char-set-intersection
          char-set-intersection!
          char-set-difference
          char-set-difference!
          char-set-xor
          char-set-xor!
          char-set-diff+intersection
          char-set-diff+intersection!
          char-set:lower-case
          char-set:upper-case
          char-set:title-case
          char-set:letter
          char-set:digit
          char-set:letter+digit
          char-set:graphic
          char-set:printing
          char-set:whitespace
          char-set:iso-control
          char-set:punctuation
          char-set:symbol
          char-set:hex-digit
          char-set:blank
          char-set:ascii
          char-set:empty
          char-set:full
          ;; NPL extensions for fast interval access by regexp / URI libraries
          char-set-ranges
          scalar-range->char-set)
  (import (scheme base)
          (scheme char)
          (scheme case-lambda))
  (include "char-set/unicode-data.scm")
  (begin
    (define MAX-CP #x10FFFF)
    (define SURROGATE-LO #xD800)
    (define SURROGATE-HI #xDFFF)
    (define FULL-RANGES (list (cons 0 (- SURROGATE-LO 1))
                              (cons (+ SURROGATE-HI 1) MAX-CP)))

    (define (vec->ranges v)
      (let ((n (vector-length v)))
        (let loop ((i (- n 2)) (acc '()))
          (if (< i 0)
              acc
              (let ((lo (vector-ref v i))
                    (hi (vector-ref v (+ i 1))))
                (if (< lo 0)
                    (let ((start (- lo)))
                      (let sloop ((cp hi) (a acc))
                        (if (< cp start)
                            (loop (- i 2) a)
                            (sloop (- cp 2) (cons (cons cp cp) a)))))
                    (loop (- i 2) (cons (cons lo hi) acc))))))))

    (define ASSIGNED-RANGES (vec->ranges unicode-assigned-vec))

    (define-record-type <char-set>
      (%make-char-set ranges)
      char-set?
      (ranges cs-ranges cs-ranges-set!))

    (define-record-type <char-set-cursor>
      (%make-cursor ranges cp)
      char-set-cursor?
      (ranges cursor-ranges)
      (cp cursor-cp))

    (define (check-cs who cs)
      (unless (char-set? cs)
        (error who "expected a char-set" cs)))

    (define (copy-ranges rs)
      (map (lambda (r) (cons (car r) (cdr r))) rs))

    (define (char-set-ranges cs)
      (check-cs 'char-set-ranges cs)
      (copy-ranges (cs-ranges cs)))

    ;; ---- Normalized interval algebra ----

    ;; Insert a single valid interval [lo, hi] (lo <= hi) into sorted ranges.
    (define (ranges-add-interval ranges lo hi)
      (let loop ((rs ranges) (acc '()) (lo lo) (hi hi))
        (cond
          ((null? rs)
           (reverse (cons (cons lo hi) acc)))
          ((< (+ (cdar rs) 1) lo)
           (loop (cdr rs) (cons (car rs) acc) lo hi))
          ((< (+ hi 1) (caar rs))
           (append (reverse (cons (cons lo hi) acc)) rs))
          (else
           (loop (cdr rs) acc (min lo (caar rs)) (max hi (cdar rs)))))))

    ;; Clip [lo, hi] to valid Unicode scalar values (excluding surrogates).
    (define (ranges-add-ucs ranges lo hi)
      (let ((a (max 0 lo))
            (b (min MAX-CP hi)))
        (cond
          ((> a b) ranges)
          ((< b SURROGATE-LO) (ranges-add-interval ranges a b))
          ((> a SURROGATE-HI) (ranges-add-interval ranges a b))
          (else
           (let ((r1 (if (< a SURROGATE-LO)
                         (ranges-add-interval ranges a (- SURROGATE-LO 1))
                         ranges)))
             (if (> b SURROGATE-HI)
                 (ranges-add-interval r1 (+ SURROGATE-HI 1) b)
                 r1))))))

    (define (ranges-union r1 r2)
      (let loop ((a r1) (b r2) (acc '()))
        (define (emit iv acc)
          (if (and (pair? acc) (<= (car iv) (+ (cdar acc) 1)))
              (cons (cons (caar acc) (max (cdar acc) (cdr iv))) (cdr acc))
              (cons iv acc)))
        (cond
          ((null? a)
           (let drain ((b b) (acc acc))
             (if (null? b) (reverse acc) (drain (cdr b) (emit (car b) acc)))))
          ((null? b)
           (let drain ((a a) (acc acc))
             (if (null? a) (reverse acc) (drain (cdr a) (emit (car a) acc)))))
          ((<= (caar a) (caar b))
           (loop (cdr a) b (emit (car a) acc)))
          (else
           (loop a (cdr b) (emit (car b) acc))))))

    (define (ranges-intersection r1 r2)
      (let loop ((a r1) (b r2) (acc '()))
        (if (or (null? a) (null? b))
            (reverse acc)
            (let* ((a0 (caar a)) (a1 (cdar a))
                   (b0 (caar b)) (b1 (cdar b))
                   (lo (max a0 b0))
                   (hi (min a1 b1))
                   (next-acc (if (<= lo hi) (cons (cons lo hi) acc) acc)))
              (if (<= a1 b1)
                  (loop (cdr a) b next-acc)
                  (loop a (cdr b) next-acc))))))

    (define (ranges-difference r1 r2)
      (let loop ((a r1) (b r2) (acc '()))
        (cond
          ((null? a) (reverse acc))
          ((null? b) (append (reverse acc) a))
          (else
           (let ((a0 (caar a)) (a1 (cdar a))
                 (b0 (caar b)) (b1 (cdar b)))
             (cond
               ((< b1 a0) (loop a (cdr b) acc))
               ((> b0 a1) (loop (cdr a) b (cons (car a) acc)))
               (else
                (let ((acc2 (if (< a0 b0) (cons (cons a0 (- b0 1)) acc) acc)))
                  (if (> a1 b1)
                      (loop (cons (cons (+ b1 1) a1) (cdr a)) (cdr b) acc2)
                      (loop (cdr a) b acc2))))))))))

    (define (ranges-complement r)
      (ranges-difference FULL-RANGES r))

    (define (ranges-subset? r1 r2)
      (null? (ranges-difference r1 r2)))

    (define (ranges-contains? ranges cp)
      (let loop ((rs ranges))
        (cond
          ((null? rs) #f)
          ((< cp (caar rs)) #f)
          ((<= cp (cdar rs)) #t)
          (else (loop (cdr rs))))))

    ;; ---- Predicates & comparison ----

    (define (char-set= . css)
      (if (or (null? css) (null? (cdr css)))
          (begin
            (when (pair? css) (check-cs 'char-set= (car css)))
            #t)
          (let ((first (car css)))
            (check-cs 'char-set= first)
            (let ((r0 (cs-ranges first)))
              (let loop ((rest (cdr css)))
                (if (null? rest)
                    #t
                    (begin
                      (check-cs 'char-set= (car rest))
                      (and (equal? r0 (cs-ranges (car rest)))
                           (loop (cdr rest))))))))))

    (define (char-set<= . css)
      (if (or (null? css) (null? (cdr css)))
          (begin
            (when (pair? css) (check-cs 'char-set<= (car css)))
            #t)
          (let loop ((a (car css)) (rest (cdr css)))
            (check-cs 'char-set<= a)
            (if (null? rest)
                #t
                (let ((b (car rest)))
                  (check-cs 'char-set<= b)
                  (and (ranges-subset? (cs-ranges a) (cs-ranges b))
                       (loop b (cdr rest))))))))

    (define char-set-hash
      (case-lambda
        ((cs) (char-set-hash cs 536870911))
        ((cs bound)
         (check-cs 'char-set-hash cs)
         (unless (and (exact-integer? bound) (>= bound 0))
           (error 'char-set-hash "expected non-negative exact integer bound" bound))
         (let ((m (if (= bound 0) 536870911 bound)))
           (let loop ((rs (cs-ranges cs)) (h 0))
             (if (null? rs)
                 (modulo h m)
                 (loop (cdr rs)
                       (modulo (+ (* h 31) (* (caar rs) 131) (cdar rs)) m))))))))

    ;; ---- Cursors & iteration ----

    (define (char-set-cursor cs)
      (check-cs 'char-set-cursor cs)
      (let ((rs (cs-ranges cs)))
        (if (null? rs)
            #f
            (%make-cursor rs (caar rs)))))

    (define (end-of-char-set? cursor)
      (not cursor))

    (define (char-set-ref cs cursor)
      (check-cs 'char-set-ref cs)
      (unless (char-set-cursor? cursor)
        (error 'char-set-ref "invalid or exhausted char-set cursor" cursor))
      (integer->char (cursor-cp cursor)))

    (define (char-set-cursor-next cs cursor)
      (check-cs 'char-set-cursor-next cs)
      (unless (char-set-cursor? cursor)
        (error 'char-set-cursor-next "invalid or exhausted char-set cursor" cursor))
      (let* ((rs (cursor-ranges cursor))
             (cp (cursor-cp cursor))
             (hi (cdar rs)))
        (if (< cp hi)
            (%make-cursor rs (+ cp 1))
            (let ((next (cdr rs)))
              (if (null? next)
                  #f
                  (%make-cursor next (caar next)))))))

    (define (char-set-fold kons knil cs)
      (check-cs 'char-set-fold cs)
      (let loop ((rs (cs-ranges cs)) (acc knil))
        (if (null? rs)
            acc
            (let ((hi (cdar rs)))
              (let inner ((cp (caar rs)) (acc acc))
                (if (> cp hi)
                    (loop (cdr rs) acc)
                    (inner (+ cp 1) (kons (integer->char cp) acc))))))))

    (define (char-set-for-each proc cs)
      (check-cs 'char-set-for-each cs)
      (let loop ((rs (cs-ranges cs)))
        (unless (null? rs)
          (let ((hi (cdar rs)))
            (let inner ((cp (caar rs)))
              (when (<= cp hi)
                (proc (integer->char cp))
                (inner (+ cp 1)))))
          (loop (cdr rs)))))

    (define (char-set-map proc cs)
      (check-cs 'char-set-map cs)
      (%make-char-set
        (char-set-fold
          (lambda (ch rs)
            (let ((c (proc ch)))
              (unless (char? c) (error 'char-set-map "proc must return a char" c))
              (let ((cp (char->integer c)))
                (ranges-add-interval rs cp cp))))
          '()
          cs)))

    (define char-set-unfold
      (case-lambda
        ((p f g seed) (char-set-unfold p f g seed (%make-char-set '())))
        ((p f g seed base-cs)
         (check-cs 'char-set-unfold base-cs)
         (let loop ((seed seed) (rs (cs-ranges base-cs)))
           (if (p seed)
               (%make-char-set rs)
               (let ((c (f seed)))
                 (unless (char? c) (error 'char-set-unfold "f must return a char" c))
                 (let ((cp (char->integer c)))
                   (loop (g seed) (ranges-add-interval rs cp cp)))))))))

    (define (char-set-unfold! p f g seed base-cs)
      (check-cs 'char-set-unfold! base-cs)
      (let ((res (char-set-unfold p f g seed base-cs)))
        (cs-ranges-set! base-cs (cs-ranges res))
        base-cs))

    ;; ---- Constructors ----

    (define (char-set-copy cs)
      (check-cs 'char-set-copy cs)
      (%make-char-set (copy-ranges (cs-ranges cs))))

    (define (char-set . chars)
      (list->char-set chars))

    (define list->char-set
      (case-lambda
        ((chars) (list->char-set chars (%make-char-set '())))
        ((chars base-cs)
         (check-cs 'list->char-set base-cs)
         (let loop ((xs chars) (rs (cs-ranges base-cs)))
           (if (null? xs)
               (%make-char-set rs)
               (let ((c (car xs)))
                 (unless (char? c) (error 'list->char-set "expected char" c))
                 (let ((cp (char->integer c)))
                   (loop (cdr xs) (ranges-add-interval rs cp cp)))))))))

    (define (list->char-set! chars base-cs)
      (check-cs 'list->char-set! base-cs)
      (let ((res (list->char-set chars base-cs)))
        (cs-ranges-set! base-cs (cs-ranges res))
        base-cs))

    (define string->char-set
      (case-lambda
        ((str) (string->char-set str (%make-char-set '())))
        ((str base-cs)
         (check-cs 'string->char-set base-cs)
         (unless (string? str) (error 'string->char-set "expected string" str))
         (let ((len (string-length str)))
           (let loop ((i 0) (rs (cs-ranges base-cs)))
             (if (= i len)
                 (%make-char-set rs)
                 (let ((cp (char->integer (string-ref str i))))
                   (loop (+ i 1) (ranges-add-interval rs cp cp)))))))))

    (define (string->char-set! str base-cs)
      (check-cs 'string->char-set! base-cs)
      (let ((res (string->char-set str base-cs)))
        (cs-ranges-set! base-cs (cs-ranges res))
        base-cs))

    (define char-set-filter
      (case-lambda
        ((pred cs) (char-set-filter pred cs (%make-char-set '())))
        ((pred cs base-cs)
         (check-cs 'char-set-filter cs)
         (check-cs 'char-set-filter base-cs)
         (%make-char-set
           (char-set-fold
             (lambda (ch rs)
               (if (pred ch)
                   (let ((cp (char->integer ch)))
                     (ranges-add-interval rs cp cp))
                   rs))
             (cs-ranges base-cs)
             cs)))))

    (define (char-set-filter! pred cs base-cs)
      (check-cs 'char-set-filter! cs)
      (check-cs 'char-set-filter! base-cs)
      (let ((res (char-set-filter pred cs base-cs)))
        (cs-ranges-set! base-cs (cs-ranges res))
        base-cs))

    (define (scalar-range->char-set lo hi)
      (unless (and (exact-integer? lo) (exact-integer? hi) (<= 0 lo hi))
        (error 'scalar-range->char-set "invalid scalar range" lo hi))
      (if (= lo hi)
          (%make-char-set '())
          (%make-char-set (ranges-add-ucs '() lo (- hi 1)))))

    (define ucs-range->char-set
      (case-lambda
        ((lo hi) (ucs-range->char-set lo hi #f (%make-char-set '())))
        ((lo hi error?) (ucs-range->char-set lo hi error? (%make-char-set '())))
        ((lo hi error? base-cs)
         (check-cs 'ucs-range->char-set base-cs)
         (unless (and (exact-integer? lo) (exact-integer? hi) (<= 0 lo hi))
           (error 'ucs-range->char-set "invalid UCS range" lo hi))
         (if (= lo hi)
             (%make-char-set (copy-ranges (cs-ranges base-cs)))
             (begin
               (when (and error?
                          (or (> hi (+ MAX-CP 1))
                              (and (< lo (+ SURROGATE-HI 1)) (> hi SURROGATE-LO))))
                 (error 'ucs-range->char-set "UCS range contains invalid scalar values" lo hi))
               (let ((new-rs (ranges-intersection (ranges-add-ucs '() lo (- hi 1))
                                                  ASSIGNED-RANGES)))
                 (%make-char-set (ranges-union (cs-ranges base-cs) new-rs))))))))

    (define (ucs-range->char-set! lo hi error? base-cs)
      (check-cs 'ucs-range->char-set! base-cs)
      (let ((res (ucs-range->char-set lo hi error? base-cs)))
        (cs-ranges-set! base-cs (cs-ranges res))
        base-cs))

    (define (->char-set x)
      (cond
        ((char-set? x) x)
        ((char? x) (let ((cp (char->integer x))) (%make-char-set (list (cons cp cp)))))
        ((string? x) (string->char-set x))
        (else (error '->char-set "expected char, string, or char-set" x))))

    ;; ---- Querying ----

    (define (char-set-size cs)
      (check-cs 'char-set-size cs)
      (let loop ((rs (cs-ranges cs)) (n 0))
        (if (null? rs)
            n
            (loop (cdr rs) (+ n (- (cdar rs) (caar rs)) 1)))))

    (define (char-set-count pred cs)
      (check-cs 'char-set-count cs)
      (char-set-fold (lambda (ch n) (if (pred ch) (+ n 1) n)) 0 cs))

    (define (char-set->list cs)
      (check-cs 'char-set->list cs)
      (reverse (char-set-fold cons '() cs)))

    (define (char-set->string cs)
      (check-cs 'char-set->string cs)
      (list->string (char-set->list cs)))

    (define (char-set-contains? cs ch)
      (check-cs 'char-set-contains? cs)
      (unless (char? ch) (error 'char-set-contains? "expected char" ch))
      (ranges-contains? (cs-ranges cs) (char->integer ch)))

    (define (char-set-every pred cs)
      (check-cs 'char-set-every cs)
      (let loop ((rs (cs-ranges cs)) (res #t))
        (if (null? rs)
            res
            (let ((hi (cdar rs)))
              (let inner ((cp (caar rs)) (res res))
                (if (> cp hi)
                    (loop (cdr rs) res)
                    (let ((v (pred (integer->char cp))))
                      (if v (inner (+ cp 1) v) #f))))))))

    (define (char-set-any pred cs)
      (check-cs 'char-set-any cs)
      (let loop ((rs (cs-ranges cs)))
        (if (null? rs)
            #f
            (let ((hi (cdar rs)))
              (let inner ((cp (caar rs)))
                (if (> cp hi)
                    (loop (cdr rs))
                    (or (pred (integer->char cp))
                        (inner (+ cp 1)))))))))

    ;; ---- Set algebra ----

    (define (char-set-adjoin cs . chars)
      (list->char-set chars cs))

    (define (char-set-adjoin! cs . chars)
      (list->char-set! chars cs))

    (define (char-set-delete cs . chars)
      (check-cs 'char-set-delete cs)
      (%make-char-set (ranges-difference (cs-ranges cs)
                                         (cs-ranges (list->char-set chars)))))

    (define (char-set-delete! cs . chars)
      (check-cs 'char-set-delete! cs)
      (let ((res (apply char-set-delete cs chars)))
        (cs-ranges-set! cs (cs-ranges res))
        cs))

    (define (char-set-complement cs)
      (check-cs 'char-set-complement cs)
      (%make-char-set (ranges-complement (cs-ranges cs))))

    (define (char-set-complement! cs)
      (check-cs 'char-set-complement! cs)
      (cs-ranges-set! cs (ranges-complement (cs-ranges cs)))
      cs)

    (define (char-set-union . css)
      (let loop ((xs css) (acc '()))
        (if (null? xs)
            (%make-char-set acc)
            (begin
              (check-cs 'char-set-union (car xs))
              (loop (cdr xs) (ranges-union acc (cs-ranges (car xs))))))))

    (define (char-set-union! cs . css)
      (check-cs 'char-set-union! cs)
      (let ((res (apply char-set-union cs css)))
        (cs-ranges-set! cs (cs-ranges res))
        cs))

    (define (char-set-intersection . css)
      (if (null? css)
          (%make-char-set FULL-RANGES)
          (begin
            (check-cs 'char-set-intersection (car css))
            (let loop ((xs (cdr css)) (acc (cs-ranges (car css))))
              (if (null? xs)
                  (%make-char-set acc)
                  (begin
                    (check-cs 'char-set-intersection (car xs))
                    (loop (cdr xs) (ranges-intersection acc (cs-ranges (car xs))))))))))

    (define (char-set-intersection! cs . css)
      (check-cs 'char-set-intersection! cs)
      (let ((res (apply char-set-intersection cs css)))
        (cs-ranges-set! cs (cs-ranges res))
        cs))

    (define (char-set-difference cs . css)
      (check-cs 'char-set-difference cs)
      (let loop ((xs css) (acc (cs-ranges cs)))
        (if (null? xs)
            (%make-char-set acc)
            (begin
              (check-cs 'char-set-difference (car xs))
              (loop (cdr xs) (ranges-difference acc (cs-ranges (car xs))))))))

    (define (char-set-difference! cs . css)
      (check-cs 'char-set-difference! cs)
      (let ((res (apply char-set-difference cs css)))
        (cs-ranges-set! cs (cs-ranges res))
        cs))

    (define (char-set-xor . css)
      (let loop ((xs css) (acc '()))
        (if (null? xs)
            (%make-char-set acc)
            (begin
              (check-cs 'char-set-xor (car xs))
              (let ((r (cs-ranges (car xs))))
                (loop (cdr xs)
                      (ranges-union (ranges-difference acc r)
                                    (ranges-difference r acc))))))))

    (define (char-set-xor! cs . css)
      (check-cs 'char-set-xor! cs)
      (let ((res (apply char-set-xor cs css)))
        (cs-ranges-set! cs (cs-ranges res))
        cs))

    (define (char-set-diff+intersection cs . css)
      (check-cs 'char-set-diff+intersection cs)
      (let* ((u (cs-ranges (apply char-set-union css)))
             (r (cs-ranges cs)))
        (values (%make-char-set (ranges-difference r u))
                (%make-char-set (ranges-intersection r u)))))

    (define (char-set-diff+intersection! cs1 cs2 . css)
      (check-cs 'char-set-diff+intersection! cs1)
      (check-cs 'char-set-diff+intersection! cs2)
      (call-with-values
        (lambda () (apply char-set-diff+intersection cs1 cs2 css))
        (lambda (diff inter)
          (cs-ranges-set! cs1 (cs-ranges diff))
          (cs-ranges-set! cs2 (cs-ranges inter))
          (values cs1 cs2))))

    ;; ---- Standard character sets (Unicode-defined per SRFI 14) ----

    (define char-set:empty (%make-char-set '()))
    (define char-set:full (%make-char-set FULL-RANGES))
    (define char-set:ascii (%make-char-set (list (cons 0 127))))
    (define char-set:lower-case (%make-char-set (vec->ranges unicode-lower-vec)))
    (define char-set:upper-case (%make-char-set (vec->ranges unicode-upper-vec)))
    (define char-set:title-case (%make-char-set (vec->ranges unicode-title-vec)))
    (define char-set:letter (%make-char-set (vec->ranges unicode-letter-vec)))
    (define char-set:digit (%make-char-set (vec->ranges unicode-digit-vec)))
    (define char-set:letter+digit (char-set-union char-set:letter char-set:digit))
    (define char-set:hex-digit
      (%make-char-set (list (cons #x30 #x39) (cons #x41 #x46) (cons #x61 #x66))))
    (define char-set:iso-control
      (%make-char-set (list (cons #x00 #x1F) (cons #x7F #x9F))))
    (define char-set:blank (%make-char-set (vec->ranges unicode-blank-vec)))
    (define char-set:whitespace (%make-char-set (vec->ranges unicode-whitespace-vec)))
    (define char-set:punctuation (%make-char-set (vec->ranges unicode-punct-vec)))
    (define char-set:symbol (%make-char-set (vec->ranges unicode-symbol-vec)))
    (define char-set:graphic
      (char-set-union char-set:letter+digit char-set:punctuation char-set:symbol))
    (define char-set:printing
      (char-set-union char-set:graphic char-set:whitespace))))
