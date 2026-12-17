; Curated compiler support library validating full NPL language capabilities
; (define-library, import, define-record-type, pattern matching, multiple
; return values) and the bootstrap-safe standard library subset (lists,
; vectors, hash tables, sets, and bitvectors/bitwise operations).
(define-library (npl compiler support)
  (export
    compiler-bootstrap-stdlib-subset
    ;; Record-backed symbol/name table (define-record-type + SRFI 125 + SRFI 113)
    make-compiler-name-table
    compiler-name-table?
    compiler-name-table-ref
    compiler-name-table-set!
    compiler-name-table-contains?
    compiler-name-table-count
    ;; Bitmask operations
    compiler-bitmask-width
    compiler-bitmask-ior
    compiler-bitmask-and
    compiler-bitmask-clear
    compiler-bitmask-bit?
    ;; Shared list helpers re-exported from (scheme internal frontend)
    (rename rev compiler-list-reverse)
    (rename string-member? compiler-string-member?)
    (rename string-assoc compiler-string-assoc)
    (rename number-list=? compiler-number-list=?)
    ;; Shared numeric-tag AST node predicate
    compiler-tagged-node?
    ;; Shared path helpers for backend/driver
    compiler-path-base-name
    compiler-path-stem
    ;; Pattern matching ((npl match)) + multiple return values (values)
    compiler-split-pair
    compiler-partition-strings)
  (import
    (scheme base)
    (npl match)
    (only (scheme internal frontend)
          rev string-member? string-assoc number-list=? path-dir)
    (only (npl list) fold)
    (only (npl hashtable) make-hash-table hash-table-ref/default hash-table-set!
                          hash-table-size)
    (only (npl comparator) make-default-comparator)
    (only (npl data set) set set-adjoin! set-contains?))
  (begin
    (define COMPILER-BITMASK-WIDTH 16)

    (define (compiler-bitmask-width)
      COMPILER-BITMASK-WIDTH)

    (define (compiler-bootstrap-stdlib-subset)
      '((scheme base)
        (npl match)
        (srfi 1)
        (srfi 113)
        (srfi 125)
        (srfi 128)
        (srfi 133)
        (srfi 178)))

    ;; Record type combining a hash table for O(1) key->value lookup with a set
    ;; for membership tracking.
    (define-record-type <compiler-name-table>
      (%make-compiler-name-table entries seen)
      compiler-name-table?
      (entries compiler-name-table-entries)
      (seen compiler-name-table-seen set-compiler-name-table-seen!))

    (define (make-compiler-name-table)
      (let ((cmp (make-default-comparator)))
        (%make-compiler-name-table
          (make-hash-table cmp)
          (set cmp))))

    (define (compiler-name-table-ref table key default)
      (hash-table-ref/default (compiler-name-table-entries table) key default))

    (define (compiler-name-table-set! table key value)
      (hash-table-set! (compiler-name-table-entries table) key value)
      (set-compiler-name-table-seen!
        table
        (set-adjoin! (compiler-name-table-seen table) key))
      value)

    (define (compiler-name-table-contains? table key)
      (set-contains? (compiler-name-table-seen table) key))

    (define (compiler-name-table-count table)
      (hash-table-size (compiler-name-table-entries table)))

    ;; Zero-allocation bitwise helpers over non-negative integer bitmasks
    ;; (no heap-allocated bitvectors, no fixed-width truncation).
    (define (bitmask-check-nonneg who n)
      (when (< n 0)
        (error (string-append who ": negative bitmask not supported") n)))

    (define (compiler-bitmask-ior a b)
      (bitmask-check-nonneg "compiler-bitmask-ior" a)
      (bitmask-check-nonneg "compiler-bitmask-ior" b)
      (cond
        ((= a b) a)
        ((= a 0) b)
        ((= b 0) a)
        (else
          (let loop ((x a) (y b) (bit 1) (acc 0))
            (if (and (= x 0) (= y 0))
                acc
                (let ((xb (remainder x 2))
                      (yb (remainder y 2)))
                  (loop (quotient x 2)
                        (quotient y 2)
                        (* bit 2)
                        (if (or (= xb 1) (= yb 1)) (+ acc bit) acc))))))))

    (define (compiler-bitmask-and a b)
      (bitmask-check-nonneg "compiler-bitmask-and" a)
      (bitmask-check-nonneg "compiler-bitmask-and" b)
      (cond
        ((= a b) a)
        ((or (= a 0) (= b 0)) 0)
        (else
          (let loop ((x a) (y b) (bit 1) (acc 0))
            (if (or (= x 0) (= y 0))
                acc
                (let ((xb (remainder x 2))
                      (yb (remainder y 2)))
                  (loop (quotient x 2)
                        (quotient y 2)
                        (* bit 2)
                        (if (and (= xb 1) (= yb 1)) (+ acc bit) acc))))))))

    (define (compiler-bitmask-clear a b)
      (bitmask-check-nonneg "compiler-bitmask-clear" a)
      (bitmask-check-nonneg "compiler-bitmask-clear" b)
      (cond
        ((or (= a 0) (= b 0)) a)
        ((= a b) 0)
        (else
          (let loop ((x a) (y b) (bit 1) (acc 0))
            (if (= x 0)
                acc
                (let ((xb (remainder x 2))
                      (yb (remainder y 2)))
                  (loop (quotient x 2)
                        (quotient y 2)
                        (* bit 2)
                        (if (and (= xb 1) (= yb 0)) (+ acc bit) acc))))))))

    ;; Test whether all bits in non-zero `bit` (a power-of-two flag or
    ;; composite mask) are set in `mask`. Returns #f when `bit` is 0.
    (define (compiler-bitmask-bit? mask bit)
      (bitmask-check-nonneg "compiler-bitmask-bit?" mask)
      (bitmask-check-nonneg "compiler-bitmask-bit?" bit)
      (if (or (= mask 0) (= bit 0))
          #f
          (= (compiler-bitmask-and mask bit) bit)))

    ;; Shared numeric-tag AST node predicate (Core AST and MIR nodes).
    (define (compiler-tagged-node? node tag)
      (and (pair? node)
           (number? (car node))
           (= (car node) tag)))

    ;; Shared path helpers for backend/driver.
    (define (compiler-path-base-name path)
      (let ((directory (path-dir path)))
        (substring path (string-length directory) (string-length path))))

    (define (compiler-path-stem path)
      (let ((name (compiler-path-base-name path)))
        (let loop ((index (- (string-length name) 1)))
          (cond
            ((< index 1) name)
            ((char=? (string-ref name index) #\.) (substring name 0 index))
            (else (loop (- index 1)))))))

    ;; Pattern matching + multiple return values.
    (define (compiler-split-pair value)
      (match value
        ((head . tail) (values head tail))
        (_ (values #f value))))

    (define (compiler-partition-strings pred items)
      (let ((acc (fold (lambda (item state)
                         (match state
                           ((yes . no)
                            (if (pred item)
                                (cons (cons item yes) no)
                                (cons yes (cons item no))))))
                       (cons '() '())
                       items)))
        (match acc
          ((yes . no) (values (reverse yes) (reverse no))))))))
