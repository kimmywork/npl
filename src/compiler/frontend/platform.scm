; cond-expand feature vocabulary.  Kept separate from library loading so
; the platform bootstrap hook and the library loader stay focused; these
; functions use the registry helpers defined in library.scm.

(define (library-feature-symbol? requirement name)
  (if (datum-symbol? requirement)
      (string=? (datum-symbol-name requirement) name)
      #f))

(define (library-feature-list-all requirements)
  (if (null? requirements)
      #t
      (if (library-feature? (car requirements))
          (library-feature-list-all (cdr requirements))
          #f)))

(define (library-feature-list-any requirements)
  (if (null? requirements)
      #f
      (if (library-feature? (car requirements))
          #t
          (library-feature-list-any (cdr requirements)))))

(define (library-feature-library? requirement)
  (if (not (= (raw-list-count (cdr requirement) 0) 1))
      (fatal "library feature requirement needs one name"))
  (let ((library-name (car (cdr requirement))))
    (if (library-primitive-name? library-name)
        (begin
          (record-library-availability! "npl/internal/primitive" #t)
          #t)
        (let ((key (library-name-key library-name)))
          (let ((available
                  (if (library-standard-key? key)
                      (library-standard-available? key)
                      (if (not (null?
                                (library-find key (cell-get LIBRARY-REGISTRY))))
                          #t
                          (file-exists? (library-path-for-key key))))))
            (record-library-availability! key available)
            available)))))

; Feature identifiers advertised by (features) in lib/scheme/text-io.scm.
; The fixed names below cover the language; OS, architecture, and width come
; from the runtime bootstrap hook so cond-expand and (features) agree.
(define (library-feature-name? name)
  (cond
    ((string=? name "r7rs") #t)
    ((string=? name "npl") #t)
    ((string=? name "full-unicode") #t)
    ((string=? name "ratios") #t)
    ((string=? name "exact-closed") #t)
    ((string=? name "exact-complex") #t)
    ((string=? name "ieee-float") #t)
    ((string=? name "posix") (not (npl_platform_feature "windows")))
    ((string=? name "unix") (not (npl_platform_feature "windows")))
    ((string=? name "srfi-18") #t)
    ((string=? name "srfi-46") #t)
    ((string=? name "srfi-48") #t)
    ((string=? name "srfi-88") #t)
    ((string=? name "srfi-89") #t)
    ((string=? name "srfi-105") #t)
    ((string=? name "srfi-149") #t)
    ((string=? name "srfi-149-compatible") #t)
    ((string=? name "srfi-226") #t)
    ((string=? name "srfi-230") #t)
    ((string=? name "virtual-threads") #t)
    ((string=? name "regexp-look-around") #t)
    ((string=? name "regexp-backrefs") #t)
    ((string=? name "regexp-non-greedy") #t)
    ((string=? name "fixed-arity-specialization") #t)
    ((string=? name "npl-native-linked") (native-package-linked?))
    ((string=? name "npl-native-static") (native-package-static?))
    ((string=? name "npl-native-shared") (native-package-shared?))
    ((string=? name "little-endian") (npl_little_endian_p))
    ((string=? name "big-endian") (not (npl_little_endian_p)))
    (else (npl_platform_feature name))))

(define (library-feature? requirement)
  (if (datum-symbol? requirement)
      (library-feature-name? (datum-symbol-name requirement))
      (if (not (pair? requirement))
          #f
          (let ((head (car requirement)))
            (if (not (datum-symbol? head))
                #f
                (let ((name (datum-symbol-name head)))
                  (cond
                    ((string=? name "and")
                     (library-feature-list-all (cdr requirement)))
                    ((string=? name "or")
                     (library-feature-list-any (cdr requirement)))
                    ((string=? name "not")
                     (if (not (= (raw-list-count (cdr requirement) 0) 1))
                         (fatal "not feature requirement needs one argument")
                         (not (library-feature?
                                (car (cdr requirement))))))
                    ((string=? name "library")
                     (library-feature-library? requirement))
                    (else #f))))))))

(define (library-cond-select clauses)
  (if (null? clauses)
      ()
      (if (not (pair? clauses))
          (fatal "cond-expand clauses must be a proper list")
          (let ((clause (car clauses)))
            (if (not (pair? clause))
                (fatal "malformed cond-expand clause"))
            (if (library-feature-symbol? (car clause) "else")
                (begin
                  (if (not (null? (cdr clauses)))
                      (fatal "cond-expand else clause must be last"))
                  (cdr clause))
                (if (library-feature? (car clause))
                    (cdr clause)
                    (library-cond-select (cdr clauses))))))))

(define (library-expand-cond-expression form)
  (cons (datum-symbol "begin")
        (library-cond-select (cdr form))))
