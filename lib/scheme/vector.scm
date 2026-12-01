; (scheme base) vector and bytevector procedures (R7RS 6.8, 6.9).
; Built on the vector/bytevector primitives; optional start/end arguments
; follow R7RS ranges and are validated before any mutation.

(define (range-error who start end)
  (argument-error who "index out of range" (list start end)))

(define (index-argument values default)
  (if (pair? values) (car values) default))

; Returns (start . end) for optional (start end) within [0, length].
(define (checked-range who length optional)
  (let ((start (index-argument optional 0))
        (end (if (if (pair? optional) (pair? (cdr optional)) #f)
                 (car (cdr optional))
                 length)))
    (if (if (exact-integer? start) (exact-integer? end) #f)
        (if (if (raw-less-equal 0 start) (raw-less-equal start end) #f)
            (if (raw-less-equal end length) (cons start end)
                (range-error who start end))
            (range-error who start end))
        (range-error who start end))))

; ---------------- vectors ----------------

(define (make-vector count . fill)
  (if (if (exact-integer? count) (raw-less-equal 0 count) #f)
      (list->vector (make-list count (index-argument fill #f)))
      (argument-error "make-vector" "expected a non-negative exact count"
                      count)))

(define (vector-slice->list source start end output)
  (if (raw-equal start end)
      output
      (vector-slice->list source start (raw-subtract end 1)
                          (cons (vector-ref source (raw-subtract end 1))
                                output))))

(define (vector->list source . range)
  (let ((bounds (checked-range "vector->list" (vector-length source) range)))
    (vector-slice->list source (car bounds) (cdr bounds) '())))

(define (vector-copy source . range)
  (list->vector (apply vector->list source range)))

(define (vector-fill-range! target fill index end)
  (if (raw-less index end)
      (begin
        (vector-set! target index fill)
        (vector-fill-range! target fill (raw-add index 1) end))))

(define (vector-fill! target fill . range)
  (let ((bounds (checked-range "vector-fill!" (vector-length target) range)))
    (vector-fill-range! target fill (car bounds) (cdr bounds))))

; Copies through a list, so overlapping source and destination are safe.
(define (vector-store! target at items)
  (if (pair? items)
      (begin
        (vector-set! target at (car items))
        (vector-store! target (raw-add at 1) (cdr items)))))

(define (vector-copy! target at source . range)
  (let ((bounds (checked-range "vector-copy!" (vector-length source) range)))
    (if (if (exact-integer? at)
            (if (raw-less-equal 0 at)
                (raw-less-equal (raw-add at (raw-subtract (cdr bounds)
                                                          (car bounds)))
                                (vector-length target))
                #f)
            #f)
        (vector-store! target at
          (vector-slice->list source (car bounds) (cdr bounds) '()))
        (argument-error "vector-copy!" "index out of range" at))))

(define (vector-append . vectors)
  (list->vector (apply append (map vector->list vectors))))

(define (vector-map procedure first . rest)
  (list->vector
    (apply map procedure (vector->list first) (map vector->list rest))))

(define (vector-for-each procedure first . rest)
  (apply for-each procedure (vector->list first) (map vector->list rest)))

; ---------------- bytevectors ----------------

(define (make-bytevector count . fill)
  (if (if (exact-integer? count) (raw-less-equal 0 count) #f)
      (let ((byte (index-argument fill 0)))
        (if (if (exact-integer? byte)
                (if (raw-less-equal 0 byte) (raw-less-equal byte 255) #f)
                #f)
            (let ((out (open-output-bytevector)))
              (let loop ((i 0))
                (if (raw-equal i count)
                    (get-output-bytevector out)
                    (begin
                      (write-u8 byte out)
                      (loop (raw-add i 1))))))
            (argument-error "make-bytevector" "expected a byte" byte)))
      (argument-error "make-bytevector"
                      "expected a non-negative exact count" count)))

(define (bytevector-copy source . range)
  (let* ((bounds (checked-range "bytevector-copy" (bytevector-length source)
                                range))
         (start (car bounds))
         (end (cdr bounds))
         (out (open-output-bytevector)))
    (let loop ((i start))
      (if (raw-equal i end)
          (get-output-bytevector out)
          (begin
            (write-u8 (bytevector-u8-ref source i) out)
            (loop (raw-add i 1)))))))

(define (bytevector-copy! target at source . range)
  (let* ((bounds (checked-range "bytevector-copy!" (bytevector-length source)
                                range))
         (start (car bounds))
         (end (cdr bounds))
         (count (raw-subtract end start)))
    (if (if (exact-integer? at)
            (if (raw-less-equal 0 at)
                (raw-less-equal (raw-add at count)
                                (bytevector-length target))
                #f)
            #f)
        (if (if (eq? target source) (raw-less start at) #f)
            (let loop ((i (raw-subtract count 1)))
              (if (raw-less-equal 0 i)
                  (begin
                    (bytevector-u8-set! target (raw-add at i)
                      (bytevector-u8-ref source (raw-add start i)))
                    (loop (raw-subtract i 1)))))
            (let loop ((i 0))
              (if (raw-less i count)
                  (begin
                    (bytevector-u8-set! target (raw-add at i)
                      (bytevector-u8-ref source (raw-add start i)))
                    (loop (raw-add i 1))))))
        (argument-error "bytevector-copy!" "index out of range" at))))

(define (bytevector-append . bytevectors)
  (let ((out (open-output-bytevector)))
    (let outer ((rest bytevectors))
      (if (null? rest)
          (get-output-bytevector out)
          (let* ((bv (car rest))
                 (len (bytevector-length bv)))
            (let inner ((i 0))
              (if (raw-equal i len)
                  (outer (cdr rest))
                  (begin
                    (write-u8 (bytevector-u8-ref bv i) out)
                    (inner (raw-add i 1))))))))))
