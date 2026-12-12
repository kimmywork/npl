(define (absolute path)
  (path-normalize (if (path-absolute? path) path (path-join (fs-current-directory) path))))

(define (environment name fallback)
  (let ((value (get-environment-variable name)))
    (if (and value (not (string=? value ""))) value fallback)))

(define (npl-home)
  (absolute (or (environment "NPL_HOME" #f)
                (let ((home (environment "HOME" #f)))
                  (if home (path-join home ".npl") (error "set NPL_HOME or HOME"))))))

(define (sdk-path . parts)
  (apply path-join (path-dirname (path-dirname (executable-path))) parts))

(define (sdk-tool name) (sdk-path "bin" name))

(define (checked args output)
  (let ((status (run-process args output)))
    (unless (zero? status) (error "command failed" status args))))

(define (with-work proc)
  (let ((dir (make-temporary-directory)))
    (dynamic-wind (lambda () #f) (lambda () (proc dir)) (lambda () (delete-directory* dir)))))

(define (capture args)
  (with-work
    (lambda (dir)
      (let ((file (path-join dir "stdout")))
        (checked args file)
        (read-file-string file)))))

(define (with-stage parent proc)
  (make-directory* parent)
  (let ((dir (string-trim-both (capture (list "mktemp" "-d" (path-join parent ".stage.XXXXXXXX"))))))
    (dynamic-wind (lambda () #f) (lambda () (proc dir)) (lambda () (delete-directory* dir)))))

(define (with-variable name value thunk)
  (let ((saved (get-environment-variable name)))
    (dynamic-wind
      (lambda () (set-environment-variable! name value))
      thunk
      (lambda () (if saved (set-environment-variable! name saved) (delete-environment-variable! name))))))

(define (read-data port)
  (let loop ((items '()))
    (let ((item (read port)))
      (if (eof-object? item) (reverse items) (loop (cons item items))))))

(define (read-datum-file path)
  (call-with-input-file path
    (lambda (port)
      (let ((datum (read port)))
        (unless (and (not (eof-object? datum)) (eof-object? (read port)))
          (error "expected one datum" path))
        datum))))

(define (write-datums path items)
  (call-with-output-file path
    (lambda (port) (for-each (lambda (item) (write item port) (newline port)) items))))

(define (write-atomic path datum)
  (with-stage (path-dirname path)
    (lambda (stage)
      (let ((next (path-join stage "next")))
        (write-datums next (list datum))
        (fs-rename next path)))))

(define (sha256 path)
  (let ((result (capture (list "cmake" "-E" "sha256sum" path))))
    (substring result 0 64)))

(define (hash-datum datum)
  (with-work
    (lambda (dir)
      (let ((path (path-join dir "key")))
        (write-datums path (list datum))
        (sha256 path)))))
