(define PRUNE-FUNCTIONS (cell #t))
(define OMIT-DESCRIPTORS (cell #f))

(define (pure-variable-initializer? init)
  (cond
    ((or (number? init) (null? init) (eq? init #t) (eq? init #f) (char? init)) #t)
    ((not (pair? init)) #f)
    ((or (str-atom? init) (core-literal? init)) #t)
    ((and (number? (car init)) (= (car init) 212)) #t)
    (else #f)))

(define (prunable-variable-form? form)
  (and (control-tagged? form 200)
       (pair? (cdr form))
       (sym-atom? (car (cdr form)))
       (pair? (cdr (cdr form)))
       (pure-variable-initializer? (car (cdr (cdr form))))))

(define (prunable-form? form)
  (or (control-function-form? form)
      (prunable-variable-form? form)))

(define (prunable-form-name form)
  (if (control-function-form? form)
      (control-function-name form)
      (cdr (car (cdr form)))))

(define (index-functions! forms pending)
  (if (pair? forms)
      (begin
        (if (prunable-form? (car forms))
            (let ((name (prunable-form-name (car forms))))
              (if (npl_hash_table_ref pending name #f) (duplicate-definition name))
              (npl_hash_table_set pending name (car forms))))
        (index-functions! (cdr forms) pending))))

(define (retain-function! name pending)
  (let ((form (npl_hash_table_ref pending name #f)))
    (if form
        (begin
          (npl_hash_table_set pending name #f)
          (retain-expression-list! (car (cdr (cdr form))) pending)))))

(define (core-literal? node)
  (if (pair? node)
      (if (number? (car node))
          (cond
            ((= (car node) 204) #t)
            ((= (car node) 205) #t)
            (else #f))
          #f)
      #f))

(define (retain-expression-list! node pending)
  (retain-references! node pending))

(define (retain-references! node pending)
  (cond
    ((not (pair? node)) 0)
    ((and (sym-atom? node) (string? (cdr node)))
     (retain-function! (cdr node) pending))
    ((core-literal? node) 0)
    ((and (number? (car node)) (= (car node) 212) (pair? (cdr node)))
     (retain-references! (cdr (cdr node)) pending))
    (else
     (retain-references! (car node) pending)
     (retain-references! (cdr node) pending))))

(define (retain-roots! forms pending)
  (if (pair? forms)
      (begin
        (cond
          ((prunable-form? (car forms))
           (let ((name (prunable-form-name (car forms))))
             (if (backend-symbol-exported? name) (retain-function! name pending))))
          ((and (control-tagged? (car forms) 200)
                (pair? (cdr (car forms)))
                (pair? (cdr (cdr (car forms)))))
           (retain-references! (car (cdr (cdr (car forms)))) pending))
          (else
           (retain-references! (car forms) pending)))
        (retain-roots! (cdr forms) pending))))

(define (live-forms forms pending)
  (cond
    ((null? forms) ())
    ((and (prunable-form? (car forms))
          (npl_hash_table_ref pending (prunable-form-name (car forms)) #f))
     (live-forms (cdr forms) pending))
    (else (cons (car forms) (live-forms (cdr forms) pending)))))

(define (reachable-forms forms)
  (if (cell-get PRUNE-FUNCTIONS)
      (let ((pending (npl_make_hash_table 3 #f #f 0)))
        (index-functions! forms pending)
        (retain-roots! forms pending)
        (live-forms forms pending))
      forms))
