;; (npl unicode) — Unicode Normalization (NFC/NFD/NFKC/NFKD),
;; General_Category, Bidi_Class, and RFC 5893 Bidi Rule verification.
(define-library (npl unicode)
  (export unicode-version
          string-normalize string-normalized? string-canonical=?
          char-general-category char-combining-class
          char-bidi-class string-bidi-class string-bidi-safe?
          string-uts46-map char-joining-type)
  (import (scheme base)
          (npl ffi)
          (npl native))
  (begin
    (native-package "npl_unicode"))
  (cond-expand
    (npl-native-linked
     (begin
       (define-c-primitive (%uni-norm (s any) (f any)) any "npl_unicode_normalize")
       (define-c-primitive (%uni-gc (cp any)) any "npl_unicode_gc_index")
       (define-c-primitive (%uni-bidi (cp any)) any "npl_unicode_bidi_index")
       (define-c-primitive (%uni-ccc (cp any)) any "npl_unicode_ccc")
       (define-c-primitive (%uni-ver (u any)) any "npl_unicode_version")
       (define-c-primitive (%uni-uts46 (s any)) any "npl_unicode_uts46_map")
       (define-c-primitive (%uni-jt (cp any)) any "npl_unicode_joining_type")
       (define (ensure-uni!) #t)))
    (else
     (begin
       (define %uni-loaded? #f)
       (define %uni-norm #f)
       (define %uni-gc #f)
       (define %uni-bidi #f)
       (define %uni-ccc #f)
       (define %uni-ver #f)
       (define %uni-uts46 #f)
       (define %uni-jt #f)
       (define (ensure-uni!)
         (unless %uni-loaded?
           (let ((path (native-library-path "npl_unicode")))
             (unless path (error "npl_unicode native library not found"))
             (let ((r (ffi-load-library path)))
               (when (string? r) (error "failed to load npl_unicode" r)))
             (set! %uni-norm (native-procedure "npl_unicode_normalize" 2))
             (set! %uni-gc (native-procedure "npl_unicode_gc_index" 1))
             (set! %uni-bidi (native-procedure "npl_unicode_bidi_index" 1))
             (set! %uni-ccc (native-procedure "npl_unicode_ccc" 1))
             (set! %uni-ver (native-procedure "npl_unicode_version" 1))
             (set! %uni-uts46 (native-procedure "npl_unicode_uts46_map" 1))
             (set! %uni-jt (native-procedure "npl_unicode_joining_type" 1))
             (set! %uni-loaded? #t)))
         #t))))
  (begin
    (define GC-SYMS
      '#(Cn Lu Ll Lt Lm Lo Mn Mc Me Nd Nl No Pc Pd Ps Pe Pi Pf Po Sm Sc Sk So Zs Zl Zp Cc Cf Cs Co))

    (define JT-SYMS '#(U C L R D T))

    (define BIDI-SYMS
      '#(L R AL EN ES ET AN CS NSM BN B S WS ON LRE LRO RLE RLO PDF LRI RLI FSI PDI))

    (define (unicode-version)
      (ensure-uni!)
      (%uni-ver 0))

    (define (string-uts46-map str)
      (unless (string? str) (error "string-uts46-map: expected string" str))
      (ensure-uni!)
      (%uni-uts46 str))

    (define (form->id form who)
      (cond
        ((eq? form 'nfd)  0)
        ((eq? form 'nfc)  1)
        ((eq? form 'nfkd) 2)
        ((eq? form 'nfkc) 3)
        (else (error (string-append who ": expected 'nfc, 'nfd, 'nfkc, or 'nfkd") form))))

    (define (string-normalize str form)
      (unless (string? str)
        (error "string-normalize: expected string" str))
      (ensure-uni!)
      (%uni-norm str (form->id form "string-normalize")))

    (define (string-normalized? str form)
      (unless (string? str)
        (error "string-normalized?: expected string" str))
      (string=? str (string-normalize str form)))

    (define (string-canonical=? a b)
      (unless (and (string? a) (string? b))
        (error "string-canonical=?: expected two strings" a b))
      (string=? (string-normalize a 'nfc) (string-normalize b 'nfc)))

    (define (char-general-category ch)
      (unless (char? ch) (error "char-general-category: expected char" ch))
      (ensure-uni!)
      (vector-ref GC-SYMS (%uni-gc (char->integer ch))))

    (define (char-combining-class ch)
      (unless (char? ch) (error "char-combining-class: expected char" ch))
      (ensure-uni!)
      (%uni-ccc (char->integer ch)))

    (define (char-joining-type ch)
      (unless (char? ch) (error "char-joining-type: expected char" ch))
      (ensure-uni!)
      (vector-ref JT-SYMS (%uni-jt (char->integer ch))))

    (define (char-bidi-class ch)
      (unless (char? ch) (error "char-bidi-class: expected char" ch))
      (ensure-uni!)
      (vector-ref BIDI-SYMS (%uni-bidi (char->integer ch))))

    (define (string-bidi-class str)
      (unless (string? str) (error "string-bidi-class: expected string" str))
      (let ((n (string-length str)))
        (let loop ((i 0) (acc '()))
          (if (= i n)
              (reverse acc)
              (loop (+ i 1) (cons (char-bidi-class (string-ref str i)) acc))))))

    ;; RFC 5893 §2 Bidi Rule (required by IDNA2008 and PRECIS)
    (define (string-bidi-safe? str)
      (unless (string? str) (error "string-bidi-safe?: expected string" str))
      (let* ((classes (string-bidi-class str))
             (has-rtl? (let loop ((cs classes))
                         (and (pair? cs)
                              (or (memq (car cs) '(R AL AN))
                                  (loop (cdr cs)))))))
        (if (not has-rtl?)
            #t
            (let ((first (car classes)))
              (cond
                ;; Rule 1: First character must be L, R, or AL
                ((memq first '(R AL))
                 ;; RTL label: Rules 2, 3, 4
                 (let ((has-en? #f) (has-an? #f) (last-non-nsm #f) (ok #t))
                   (for-each
                     (lambda (c)
                       (unless (memq c '(R AL AN EN ES CS ET ON BN NSM))
                         (set! ok #f))
                       (when (eq? c 'EN) (set! has-en? #t))
                       (when (eq? c 'AN) (set! has-an? #t))
                       (unless (eq? c 'NSM) (set! last-non-nsm c)))
                     classes)
                   (and ok
                        (not (and has-en? has-an?))
                        (memq last-non-nsm '(R AL EN AN))
                        #t)))
                ((eq? first 'L)
                 ;; LTR label containing R/AL/AN is invalid under Rule 5
                 #f)
                (else #f))))))))
