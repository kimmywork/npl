(define PRUNE-FUNCTIONS (cell #f))
(define OMIT-DESCRIPTORS (cell #f))

(define (index-functions! forms pending)
  (if (pair? forms)
      (begin
        (if (control-function-form? (car forms))
            (let ((name (control-function-name (car forms))))
              (if (npl_hash_table_ref pending name #f) (duplicate-definition name))
              (npl_hash_table_set pending name (car forms))))
        (index-functions! (cdr forms) pending))))

(define (retain-function! name pending)
  (let ((form (npl_hash_table_ref pending name #f)))
    (if form
        (begin
          (npl_hash_table_set pending name #f)
          (retain-references! (car (cdr (cdr form))) pending)))))

(define (core-literal? node)
  (if (pair-shape? node)
      (if (number? (car node))
          (cond
            ((= (car node) 101) #t)
            ((= (car node) 102) #t)
            ((= (car node) 103) #t)
            ((= (car node) 104) #t)
            ((= (car node) 108) #t)
            ((= (car node) 109) #t)
            ((= (car node) 110) #t)
            ((= (car node) 204) #t)
            ((= (car node) 205) #t)
            (else #f))
          #f)
      #f))

(define (retain-references! node pending)
  (cond
    ((not (pair? node)) 0)
    ((and (sym-atom? node) (string? (cdr node)))
     (retain-function! (cdr node) pending))
    ((core-literal? node) 0)
    (else
     (retain-references! (car node) pending)
     (retain-references! (cdr node) pending))))

(define (retain-roots! forms pending)
  (if (pair? forms)
      (begin
        (if (control-function-form? (car forms))
            (let ((name (control-function-name (car forms))))
              (if (backend-symbol-exported? name) (retain-function! name pending)))
            (retain-references! (car forms) pending))
        (retain-roots! (cdr forms) pending))))

(define (live-forms forms pending)
  (cond
    ((null? forms) ())
    ((and (control-function-form? (car forms))
          (npl_hash_table_ref pending (control-function-name (car forms)) #f))
     (live-forms (cdr forms) pending))
    (else (cons (car forms) (live-forms (cdr forms) pending)))))

(define (reachable-forms forms)
  (if (cell-get PRUNE-FUNCTIONS)
      (let ((pending (npl_make_hash_table 3 #f #f 0)))
        (index-functions! forms pending)
        (retain-roots! forms pending)
        (live-forms forms pending))
      forms))
