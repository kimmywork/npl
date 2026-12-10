; 2D path command builder for (npl ui draw).
;
; Commands are little-endian float32 records consumed by the C tessellator:
;   0 move x y
;   1 line x y
;   2 quad cx cy x y
;   3 cubic c1x c1y c2x c2y x y
;   4 close
;   5 arc cx cy r start-angle end-angle
(define-library (npl ui path)
  (export make-path path? path-reset!
          path-move-to! path-line-to! path-quad-to! path-cubic-to!
          path-arc! path-close!
          path-bytes path-length)
  (import (scheme base)
          (scheme inexact)
          (npl ui native))
  (begin
    (define OP-MOVE 0)
    (define OP-LINE 1)
    (define OP-QUAD 2)
    (define OP-CUBIC 3)
    (define OP-CLOSE 4)
    (define OP-ARC 5)

    (define-record-type <path>
      (%make-path buf len)
      path?
      (buf path-buf path-buf-set!)
      (len path-len path-len-set!))

    (define (make-path)
      (%make-path (make-bytevector 256 0) 0))

    (define (path-reset! p)
      (path-len-set! p 0))

    ;; Only the used prefix; the backing buffer keeps spare capacity.
    (define (path-bytes p) (bytevector-copy (path-buf p) 0 (path-len p)))
    (define (path-length p) (path-len p))

    (define (path-ensure! p extra)
      (let* ((buf (path-buf p))
             (need (+ (path-len p) extra))
             (cap (bytevector-length buf)))
        (if (> need cap)
            (let ((ncap (max need (* cap 2))))
              (let ((nbuf (make-bytevector ncap 0)))
                (bytevector-copy! nbuf 0 buf 0 (path-len p))
                (path-buf-set! p nbuf))))))

    (define (path-move-to! p x y)
      (path-ensure! p 12)
      (let ((bv (path-buf p))
            (off (path-len p)))
        (bv-set-u32-le! bv off OP-MOVE)
        (bv-set-f32-le! bv (+ off 4) x)
        (bv-set-f32-le! bv (+ off 8) y)
        (path-len-set! p (+ off 12))))

    (define (path-line-to! p x y)
      (path-ensure! p 12)
      (let ((bv (path-buf p))
            (off (path-len p)))
        (bv-set-u32-le! bv off OP-LINE)
        (bv-set-f32-le! bv (+ off 4) x)
        (bv-set-f32-le! bv (+ off 8) y)
        (path-len-set! p (+ off 12))))

    (define (path-quad-to! p cx cy x y)
      (path-ensure! p 20)
      (let ((bv (path-buf p))
            (off (path-len p)))
        (bv-set-u32-le! bv off OP-QUAD)
        (bv-set-f32-le! bv (+ off 4) cx)
        (bv-set-f32-le! bv (+ off 8) cy)
        (bv-set-f32-le! bv (+ off 12) x)
        (bv-set-f32-le! bv (+ off 16) y)
        (path-len-set! p (+ off 20))))

    (define (path-cubic-to! p c1x c1y c2x c2y x y)
      (path-ensure! p 28)
      (let ((bv (path-buf p))
            (off (path-len p)))
        (bv-set-u32-le! bv off OP-CUBIC)
        (bv-set-f32-le! bv (+ off 4) c1x)
        (bv-set-f32-le! bv (+ off 8) c1y)
        (bv-set-f32-le! bv (+ off 12) c2x)
        (bv-set-f32-le! bv (+ off 16) c2y)
        (bv-set-f32-le! bv (+ off 20) x)
        (bv-set-f32-le! bv (+ off 24) y)
        (path-len-set! p (+ off 28))))

    ;; Angles are screen-space radians (0 = +x, pi/2 = +y/down); the arc starts
    ;; at start-angle and sweeps to end-angle.
    (define (path-arc! p cx cy r start-angle end-angle)
      (path-ensure! p 24)
      (let ((bv (path-buf p))
            (off (path-len p)))
        (bv-set-u32-le! bv off OP-ARC)
        (bv-set-f32-le! bv (+ off 4) cx)
        (bv-set-f32-le! bv (+ off 8) cy)
        (bv-set-f32-le! bv (+ off 12) r)
        (bv-set-f32-le! bv (+ off 16) start-angle)
        (bv-set-f32-le! bv (+ off 20) end-angle)
        (path-len-set! p (+ off 24))))

    (define (path-close! p)
      (path-ensure! p 4)
      (let ((bv (path-buf p))
            (off (path-len p)))
        (bv-set-u32-le! bv off OP-CLOSE)
        (path-len-set! p (+ off 4))))))
