(define (windows-host?)
  (platform-feature? 'windows))

(define (path-list-separator-char)
  (if (windows-host?) #\; #\:))

(define (path-list-separator-string)
  (if (windows-host?) ";" ":"))

(define (executable-name name)
  (if (and (windows-host?)
           (not (string-suffix? ".exe" (string-downcase name))))
      (string-append name ".exe")
      name))

(define (absolute path)
  (path-normalize (if (path-absolute? path) path (path-join (fs-current-directory) path))))

(define (environment name fallback)
  (let ((value (get-environment-variable name)))
    (if (and value (not (string=? value ""))) value fallback)))

(define (npl-home)
  (absolute (or (environment "NPL_HOME" #f)
                (let ((home (or (environment "HOME" #f)
                                (and (windows-host?) (environment "USERPROFILE" #f)))))
                  (if home (path-join home ".npl") (error "set NPL_HOME or HOME"))))))

(define (sdk-root)
  (path-dirname (path-dirname (executable-path))))

(define (sdk-path . parts)
  (apply path-join (sdk-root) parts))

(define (sdk-tool name) (sdk-path "bin" (executable-name name)))

(define (string-split-char text sep)
  (let ((len (string-length text)))
    (let loop ((i 0) (start 0) (acc '()))
      (cond
        ((>= i len) (reverse (cons (substring text start len) acc)))
        ((char=? (string-ref text i) sep)
         (loop (+ i 1) (+ i 1) (cons (substring text start i) acc)))
        (else (loop (+ i 1) start acc))))))

(define (program-in-dir? dir name)
  (or (fs-file? (path-join dir name))
      (and (windows-host?)
           (let ((exe (executable-name name)))
             (and (not (string=? exe name))
                  (fs-file? (path-join dir exe)))))))

(define (program-available? name)
  (let ((path-env (environment "PATH" #f)))
    (if (not path-env)
        #f
        (let loop ((dirs (string-split-char path-env (path-list-separator-char))))
          (cond
            ((null? dirs) #f)
            ((and (not (string=? (car dirs) ""))
                  (program-in-dir? (car dirs) name))
             #t)
            (else (loop (cdr dirs))))))))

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

(define *stage-counter* 0)
(define *stage-counter-lock* (make-mutex))

(define (next-stage-id!)
  (mutex-lock! *stage-counter-lock*)
  (set! *stage-counter* (+ *stage-counter* 1))
  (let ((n *stage-counter*))
    (mutex-unlock! *stage-counter-lock*)
    n))

(define (create-stage-directory parent)
  (make-directory* parent)
  (let ((stamp (number->string (current-jiffy))))
    (let loop ((attempt 0))
      (when (>= attempt 64)
        (error "unable to create staging directory" parent))
      (let* ((id (next-stage-id!))
             (candidate (path-join parent
                                   (string-append ".stage-" stamp "-"
                                                  (number->string id)))))
        (if (guard (exn (else #f))
              (fs-make-directory candidate)
              #t)
            candidate
            (loop (+ attempt 1)))))))

(define (with-stage parent proc)
  (let ((dir (create-stage-directory parent)))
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

(define *sha256-cmd* #f)

(define (sha256-command)
  (unless *sha256-cmd*
    (set! *sha256-cmd*
          (cond
            ((program-available? "sha256sum") '("sha256sum" "--"))
            ((program-available? "shasum") '("shasum" "-a" "256" "--"))
            (else '("cmake" "-E" "sha256sum")))))
  *sha256-cmd*)

(define (parse-sha256-lines text expected)
  (let loop ((lines (string-split-char text #\newline)) (acc '()))
    (if (null? lines)
        (let ((result (reverse acc)))
          (unless (= (length result) expected)
            (error "unexpected sha256 output count" expected (length result)))
          result)
        (let ((line (string-trim-both (car lines))))
          (if (string=? line "")
              (loop (cdr lines) acc)
              (let* ((start (if (char=? (string-ref line 0) #\\) 1 0))
                     (end (+ start 64)))
                (when (< (string-length line) end)
                  (error "malformed sha256 output line" line))
                (loop (cdr lines) (cons (substring line start end) acc))))))))

(define (sha256-many paths)
  (if (null? paths)
      '()
      (let ((cmd (sha256-command)))
        (let chunk-loop ((rest paths) (acc '()))
          (if (null? rest)
              acc
              (let take-loop ((xs rest) (n 64) (batch '()))
                (if (or (null? xs) (= n 0))
                    (let* ((ordered (reverse batch))
                           (out (capture (append cmd ordered)))
                           (digests (parse-sha256-lines out (length ordered))))
                      (chunk-loop xs (append acc digests)))
                    (take-loop (cdr xs) (- n 1) (cons (car xs) batch)))))))))

(define (sha256 path)
  (car (sha256-many (list path))))

(define (hash-datum datum)
  (with-work
    (lambda (dir)
      (let ((path (path-join dir "key")))
        (write-datums path (list datum))
        (sha256 path)))))

(define-c-primitive (%open-exclusive-temp-file (prefix any)) any
  "npl_open_exclusive_temp_file")
