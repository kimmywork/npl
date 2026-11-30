(define-library (scheme load)
  (export load)
  (import (only (scheme base) not null? car eof-object? close-input-port
                dynamic-wind)
          (only (scheme file) open-input-file)
          (only (scheme read) read)
          (only (scheme eval) eval)
          (only (scheme internal eval-runtime) load-file))
  (begin
    (define (load-in-environment filename env)
      (let ((port (open-input-file filename)))
        (dynamic-wind
          (lambda () #f)
          (lambda ()
            (let loop ()
              (let ((form (read port)))
                (if (not (eof-object? form))
                    (begin
                      (eval form env)
                      (loop))))))
          (lambda () (close-input-port port)))))

    (define (load filename . rest)
      (if (null? rest)
          (load-file filename)
          (load-in-environment filename (car rest))))))
