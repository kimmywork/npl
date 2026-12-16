(define-library (npl regexp)
  (export
    regexp rx regexp->sre char-set->sre valid-sre?
    regexp? regexp-match?
    regexp-matches regexp-matches? regexp-search
    regexp-fold regexp-extract regexp-split regexp-partition
    regexp-replace regexp-replace-all
    regexp-match-submatch regexp-match-submatch-start
    regexp-match-submatch-end regexp-match-count regexp-match->list)
  (import (scheme base)
          (scheme char)
          (scheme cxr)
          (npl char-set)
          (npl regexp sre))
  (begin
    (define-record-type <regexp>
      (make-regexp sre ast num-subs names)
      regexp?
      (sre regexp-sre)
      (ast regexp-ast)
      (num-subs regexp-num-subs)
      (names regexp-names))

    (define-record-type <regexp-match>
      (make-regexp-match str starts ends names)
      regexp-match?
      (str rmatch-str)
      (starts rmatch-starts)
      (ends rmatch-ends)
      (names rmatch-names))

    (define (valid-sre? expr)
      (or (regexp? expr) (sre-valid? expr)))

    (define (char-set->sre cs)
      (sre-char-set->sre cs))

    (define (regexp->sre re)
      (if (regexp? re)
          (regexp-sre re)
          re))

    (define (regexp re)
      (if (regexp? re)
          re
          (let ((compiled (sre-compile re)))
            (if compiled
                (make-regexp re
                             (vector-ref compiled 0)
                             (vector-ref compiled 1)
                             (vector-ref compiled 2))
                (error "regexp: invalid SRE" re)))))

    (define-syntax rx
      (syntax-rules ()
        ((rx sre ...) (regexp `(: sre ...)))))

    ;; --- Matcher engine (CPS backtracking) ---

    (define (word-char-at? str pos start end ascii?)
      (and (>= pos start) (< pos end)
           (char-set-contains? (sre-word-char-set ascii?) (string-ref str pos))))

    (define (ascii-char-ci=? c1 c2)
      (let* ((a (char->integer c1))
             (b (char->integer c2))
             (la (if (and (>= a 65) (<= a 90)) (+ a 32) a))
             (lb (if (and (>= b 65) (<= b 90)) (+ b 32) b)))
        (= la lb)))

    (define (match-lit str pos end lit nocase? ascii?)
      (let ((len (string-length lit)))
        (and (<= (+ pos len) end)
             (let loop ((i 0))
               (if (= i len)
                   (+ pos len)
                   (let ((c1 (string-ref str (+ pos i)))
                         (c2 (string-ref lit i)))
                     (and (if nocase?
                              (if ascii? (ascii-char-ci=? c1 c2) (char-ci=? c1 c2))
                              (char=? c1 c2))
                          (loop (+ i 1)))))))))

    (define (resolve-sub-idx names starts field)
      (cond
        ((integer? field) field)
        ((symbol? field)
         (let loop ((ns names))
           (cond
             ((null? ns) #f)
             ((and (eq? (caar ns) field)
                   (< (cdar ns) (vector-length starts))
                   (vector-ref starts (cdar ns)))
              (cdar ns))
             (else (loop (cdr ns))))))
        (else #f)))

    (define (copy-vec v)
      (let* ((n (vector-length v))
             (out (make-vector n #f)))
        (let loop ((i 0))
          (if (= i n)
              out
              (begin (vector-set! out i (vector-ref v i))
                     (loop (+ i 1)))))))

    (define (match-node node str start end pos starts ends names k)
      (case (car node)
        ((empty) (k pos starts ends))
        ((fail) #f)
        ((lit)
         (let ((npos (match-lit str pos end (cadr node) (caddr node) (cadddr node))))
           (and npos (k npos starts ends))))
        ((cset)
         (and (< pos end)
              (char-set-contains? (cadr node) (string-ref str pos))
              (k (+ pos 1) starts ends)))
        ((grapheme)
         (and (< pos end)
              (let ((c (string-ref str pos)))
                (if (and (char=? c #\return)
                         (< (+ pos 1) end)
                         (char=? (string-ref str (+ pos 1)) #\newline))
                    (k (+ pos 2) starts ends)
                    (k (+ pos 1) starts ends)))))
        ((anchor)
         (let ((ok
                (case (cadr node)
                  ((bos bog) (= pos start))
                  ((eos eog) (= pos end))
                  ((bol)
                   (or (= pos start)
                       (let ((prev (string-ref str (- pos 1))))
                         (or (char=? prev #\newline)
                             (and (char=? prev #\return)
                                  (not (and (< pos end)
                                            (char=? (string-ref str pos) #\newline))))))))
                  ((eol)
                   (or (= pos end)
                       (let ((curr (string-ref str pos)))
                         (or (char=? curr #\return)
                             (and (char=? curr #\newline)
                                  (not (and (> pos start)
                                            (char=? (string-ref str (- pos 1)) #\return))))))))
                  (else #f))))
           (and ok (k pos starts ends))))
        ((word-anchor)
         (let* ((kind (cadr node))
                (ascii? (caddr node))
                (prev-w (word-char-at? str (- pos 1) start end ascii?))
                (curr-w (word-char-at? str pos start end ascii?))
                (ok (case kind
                      ((bow) (and (not prev-w) curr-w))
                      ((eow) (and prev-w (not curr-w)))
                      ((nwb) (eq? prev-w curr-w))
                      (else #f))))
           (and ok (k pos starts ends))))
        ((seq)
         (let loop ((xs (cdr node)) (p pos) (st starts) (en ends))
           (if (null? xs)
               (k p st en)
               (match-node (car xs) str start end p st en names
                           (lambda (np nst nen)
                             (loop (cdr xs) np nst nen))))))
        ((alt)
         (let loop ((xs (cdr node)))
           (if (null? xs)
               #f
               (or (match-node (car xs) str start end pos starts ends names k)
                   (loop (cdr xs))))))
        ((sub)
         (let ((idx (cadr node))
               (body (caddr node)))
           (match-node body str start end pos starts ends names
                       (lambda (np nst nen)
                         (let ((s2 (copy-vec nst))
                               (e2 (copy-vec nen)))
                           (vector-set! s2 idx pos)
                           (vector-set! e2 idx np)
                           (k np s2 e2))))))
        ((backref)
         (let* ((idx (resolve-sub-idx names starts (cadr node)))
                (nocase? (caddr node))
                (ascii? (cadddr node)))
           (and idx
                (< idx (vector-length starts))
                (let ((bs (vector-ref starts idx))
                      (be (vector-ref ends idx)))
                  (and bs be
                       (let* ((sub (substring str bs be))
                              (npos (match-lit str pos end sub nocase? ascii?)))
                         (and npos (k npos starts ends))))))))
        ((rep)
         (let ((body (cadr node))
               (lo (caddr node))
               (hi (cadddr node))
               (greedy? (car (cddddr node))))
           (let loop ((count 0) (p pos) (st starts) (en ends))
             (cond
               ((< count lo)
                (match-node body str start end p st en names
                            (lambda (np nst nen)
                              (loop (+ count 1) np nst nen))))
               ((and hi (>= count hi))
                (k p st en))
               (greedy?
                (or (match-node body str start end p st en names
                                (lambda (np nst nen)
                                  (if (and (not hi) (= np p))
                                      #f
                                      (loop (+ count 1) np nst nen))))
                    (k p st en)))
               (else
                (or (k p st en)
                    (match-node body str start end p st en names
                                (lambda (np nst nen)
                                  (if (and (not hi) (= np p))
                                      #f
                                      (loop (+ count 1) np nst nen))))))))))
        ((look-ahead)
         (and (match-node (cadr node) str start end pos starts ends names
                          (lambda (np nst nen) #t))
              (k pos starts ends)))
        ((neg-look-ahead)
         (and (not (match-node (cadr node) str start end pos starts ends names
                               (lambda (np nst nen) #t)))
              (k pos starts ends)))
        ((look-behind)
         (let* ((body (cadr node))
                (w (caddr node))
                (p (- pos w)))
           (and (>= p start)
                (match-node body str start end p starts ends names
                            (lambda (np nst nen) (= np pos)))
                (k pos starts ends))))
        ((neg-look-behind)
         (let* ((body (cadr node))
                (w (caddr node))
                (p (- pos w)))
           (and (not (and (>= p start)
                          (match-node body str start end p starts ends names
                                      (lambda (np nst nen) (= np pos)))))
                (k pos starts ends))))
        (else #f)))

    (define (run-match-at re str start end pos full?)
      (let* ((re (regexp re))
             (n (+ (regexp-num-subs re) 1))
             (starts (make-vector n #f))
             (ends (make-vector n #f)))
        (match-node (regexp-ast re) str start end pos starts ends (regexp-names re)
                    (lambda (np nst nen)
                      (if (and full? (not (= np end)))
                          #f
                          (let ((s2 (copy-vec nst))
                                (e2 (copy-vec nen)))
                            (vector-set! s2 0 pos)
                            (vector-set! e2 0 np)
                            (make-regexp-match str s2 e2 (regexp-names re))))))))

    (define (parse-bounds str rest)
      (let* ((len (string-length str))
             (start (if (pair? rest) (car rest) 0))
             (end (if (and (pair? rest) (pair? (cdr rest)) (cadr rest))
                      (cadr rest)
                      len)))
        (values start end)))

    ;; --- Public matching procedures ---

    (define (regexp-matches re str . rest)
      (let-values (((start end) (parse-bounds str rest)))
        (run-match-at re str start end start #t)))

    (define (regexp-matches? re str . rest)
      (and (apply regexp-matches re str rest) #t))

    (define (regexp-search re str . rest)
      (let-values (((start end) (parse-bounds str rest)))
        (let ((re (regexp re)))
          (let loop ((pos start))
            (if (> pos end)
                #f
                (or (run-match-at re str start end pos #f)
                    (loop (+ pos 1))))))))

    ;; --- Match accessors ---

    (define (regexp-match-count m)
      (- (vector-length (rmatch-starts m)) 1))

    (define (regexp-match-submatch-start m field)
      (let ((idx (resolve-sub-idx (rmatch-names m) (rmatch-starts m) field)))
        (and idx (>= idx 0) (< idx (vector-length (rmatch-starts m)))
             (vector-ref (rmatch-starts m) idx))))

    (define (regexp-match-submatch-end m field)
      (let ((idx (resolve-sub-idx (rmatch-names m) (rmatch-starts m) field)))
        (and idx (>= idx 0) (< idx (vector-length (rmatch-ends m)))
             (vector-ref (rmatch-ends m) idx))))

    (define (regexp-match-submatch m field)
      (let ((s (regexp-match-submatch-start m field))
            (e (regexp-match-submatch-end m field)))
        (and s e (substring (rmatch-str m) s e))))

    (define (regexp-match->list m)
      (let ((n (vector-length (rmatch-starts m))))
        (let loop ((i 0) (acc '()))
          (if (= i n)
              (reverse acc)
              (loop (+ i 1) (cons (regexp-match-submatch m i) acc))))))

    ;; --- Fold, extract, split, partition, replace ---

    (define (regexp-fold re kons knil str . rest)
      (let* ((finish (if (and (pair? rest) (car rest)) (car rest) (lambda (i m s acc) acc)))
             (r1 (if (pair? rest) (cdr rest) '()))
             (start (if (pair? r1) (car r1) 0))
             (end (if (and (pair? r1) (pair? (cdr r1)) (cadr r1))
                      (cadr r1)
                      (string-length str)))
             (re (regexp re)))
        (let loop ((i start) (pos start) (acc knil))
          (if (> pos end)
              (finish i #f str acc)
              (let ((m (regexp-search re str pos end)))
                (if (not m)
                    (finish i #f str acc)
                    (let* ((ms (regexp-match-submatch-start m 0))
                           (me (regexp-match-submatch-end m 0))
                           (acc2 (kons i m str acc)))
                      (if (= ms me)
                          (if (>= me end)
                              (finish me #f str acc2)
                              (loop me (+ me 1) acc2))
                          (loop me me acc2)))))))))

    (define (regexp-extract re str . rest)
      (let-values (((start end) (parse-bounds str rest)))
        (regexp-fold re
                     (lambda (i m s acc)
                       (let ((sub (regexp-match-submatch m 0)))
                         (if (string=? sub "") acc (cons sub acc))))
                     '()
                     str
                     (lambda (i m s acc) (reverse acc))
                     start
                     end)))

    (define (regexp-split re str . rest)
      (let-values (((start end) (parse-bounds str rest)))
        (let ((re (regexp re)))
          (let loop ((i start) (pos start) (acc '()))
            (let ((m (and (<= pos end) (regexp-search re str pos end))))
              (if (not m)
                  (reverse (cons (substring str i end) acc))
                  (let ((ms (regexp-match-submatch-start m 0))
                        (me (regexp-match-submatch-end m 0)))
                    (if (= ms me)
                        (if (>= me end)
                            (reverse (cons (substring str i end) acc))
                            (loop i (+ me 1) acc))
                        (loop me me (cons (substring str i ms) acc))))))))))

    (define (regexp-partition re str . rest)
      (let-values (((start end) (parse-bounds str rest)))
        (if (= start end)
            '("")
            (let ((re (regexp re)))
              (let loop ((i start) (pos start) (acc '()))
                (let ((m (and (<= pos end) (regexp-search re str pos end))))
                  (if (not m)
                      (let ((tail (substring str i end)))
                        (reverse (if (and (pair? acc) (string=? tail ""))
                                     acc
                                     (cons tail acc))))
                      (let ((ms (regexp-match-submatch-start m 0))
                            (me (regexp-match-submatch-end m 0)))
                        (if (= ms me)
                            (if (>= me end)
                                (let ((tail (substring str i end)))
                                  (reverse (if (and (pair? acc) (string=? tail ""))
                                               acc
                                               (cons tail acc))))
                                (loop i (+ me 1) acc))
                            (loop me me
                                  (cons (substring str ms me)
                                        (cons (substring str i ms) acc))))))))))))

    (define (eval-subst subst m str start end)
      (cond
        ((string? subst) subst)
        ((integer? subst) (or (regexp-match-submatch m subst) ""))
        ((eq? subst 'pre) (substring str start (regexp-match-submatch-start m 0)))
        ((eq? subst 'post) (substring str (regexp-match-submatch-end m 0) end))
        ((symbol? subst) (or (regexp-match-submatch m subst) ""))
        ((procedure? subst) (subst m))
        ((list? subst)
         (apply string-append
                (map (lambda (part) (eval-subst part m str start end)) subst)))
        (else (error "regexp-replace: invalid substitution" subst))))

    (define (regexp-replace re str subst . rest)
      (let* ((start (if (pair? rest) (car rest) 0))
             (r1 (if (pair? rest) (cdr rest) '()))
             (end (if (and (pair? r1) (car r1)) (car r1) (string-length str)))
             (r2 (if (pair? r1) (cdr r1) '()))
             (count (if (pair? r2) (car r2) 0))
             (re (regexp re)))
        (let loop ((n 0) (pos start))
          (let ((m (and (<= pos end) (regexp-search re str pos end))))
            (if (not m)
                (substring str start end)
                (let ((ms (regexp-match-submatch-start m 0))
                      (me (regexp-match-submatch-end m 0)))
                  (if (= n count)
                      (string-append (substring str start ms)
                                     (eval-subst subst m str start end)
                                     (substring str me end))
                      (loop (+ n 1) (if (= ms me) (+ me 1) me)))))))))

    (define (regexp-replace-all re str subst . rest)
      (let-values (((start end) (parse-bounds str rest)))
        (let ((parts
               (regexp-fold
                 re
                 (lambda (i m s acc)
                   (let ((ms (regexp-match-submatch-start m 0)))
                     (cons (eval-subst subst m str start end)
                           (cons (substring str i ms) acc))))
                 '()
                 str
                 (lambda (i m s acc)
                   (reverse (cons (substring str i end) acc)))
                 start
                 end)))
          (apply string-append parts))))))
