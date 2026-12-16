; Curated compiler support library validating full NPL language capabilities
; (define-library, import, define-record-type, pattern matching, multiple
; return values) and the bootstrap-safe standard library subset (lists,
; vectors, hash tables, sets, and bitvectors/bitwise operations).
(define-library (npl internal compiler-support)
  (export
    compiler-bootstrap-stdlib-subset
    ;; Record-backed symbol/name table (define-record-type + SRFI 125 + SRFI 113)
    make-compiler-name-table
    compiler-name-table?
    compiler-name-table-ref
    compiler-name-table-set!
    compiler-name-table-contains?
    compiler-name-table-count
    ;; Bitmask operations backed by SRFI 178 bitvectors
    compiler-bitmask-width
    compiler-bitmask-ior
    compiler-bitmask-and
    compiler-bitmask-clear
    compiler-bitmask-bit?
    ;; List & vector helpers backed by SRFI 1 and SRFI 133
    compiler-list-reverse
    compiler-string-member?
    compiler-string-assoc
    compiler-number-list=?
    compiler-vector-index
    ;; Pattern matching ((npl match)) + multiple return values (values)
    compiler-split-pair
    compiler-partition-strings)
  (import
    (scheme base)
    (npl match)
    (only (srfi 1) member assoc list= fold)
    (only (srfi 125) make-hash-table hash-table-ref/default hash-table-set!
                     hash-table-size)
    (only (srfi 128) make-default-comparator)
    (only (srfi 113) set set-adjoin! set-contains?)
    (only (srfi 133) vector-index)
    (only (srfi 178) integer->bitvector bitvector->integer
                     bitvector-ior bitvector-and bitvector-andc2
                     bitvector-ref/bool))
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

    ;; Bitmask helpers implemented via SRFI 178 bitvectors.
    (define (compiler-bitmask-ior a b)
      (cond
        ((= a b) a)
        ((= a 0) b)
        ((= b 0) a)
        (else
          (bitvector->integer
            (bitvector-ior
              (integer->bitvector a COMPILER-BITMASK-WIDTH)
              (integer->bitvector b COMPILER-BITMASK-WIDTH))))))

    (define (compiler-bitmask-and a b)
      (cond
        ((= a b) a)
        ((or (= a 0) (= b 0)) 0)
        (else
          (bitvector->integer
            (bitvector-and
              (integer->bitvector a COMPILER-BITMASK-WIDTH)
              (integer->bitvector b COMPILER-BITMASK-WIDTH))))))

    (define (compiler-bitmask-clear a b)
      (cond
        ((or (= a 0) (= b 0)) a)
        ((= a b) 0)
        (else
          (bitvector->integer
            (bitvector-andc2
              (integer->bitvector a COMPILER-BITMASK-WIDTH)
              (integer->bitvector b COMPILER-BITMASK-WIDTH))))))

    ;; Test whether all bits in `bit` (a power-of-two mask, e.g. 1, 2, 4, ...)
    ;; are set in `mask`.
    (define (compiler-bitmask-bit? mask bit)
      (if (or (= mask 0) (= bit 0))
          #f
          (= (compiler-bitmask-and mask bit) bit)))

    ;; List & vector helpers delegating to SRFI 1 and SRFI 133.
    (define (compiler-list-reverse xs)
      (reverse xs))

    (define (compiler-string-member? name names)
      (if (member name names string=?) #t #f))

    (define (compiler-string-assoc key entries)
      (let ((hit (assoc key entries string=?)))
        (if hit hit '())))

    (define (compiler-number-list=? left right)
      (list= = left right))

    (define (compiler-vector-index pred vec)
      (vector-index pred vec))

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
