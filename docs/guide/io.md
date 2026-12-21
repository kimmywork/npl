# Read and write files

Use R7RS ports when you want portable, streaming I/O. Use `(npl fs)` for named paths, directory operations, file metadata, and small files you want to load all at once.

## Read one line at a time

From a scratch directory, create `input.txt`:

```sh
printf 'alpha\nbeta\n' > input.txt
```

Save the following as `count-lines.scm` and run `npli count-lines.scm`:

```scheme
(import (scheme base) (scheme file) (scheme write))

(define (count-lines port)
  (let loop ((count 0))
    (if (eof-object? (read-line port))
        count
        (loop (+ count 1)))))

(define port (open-input-file "input.txt"))
(define total
  (dynamic-wind
    (lambda () #f)
    (lambda () (count-lines port))
    (lambda () (close-port port))))
(display total)
(newline)
```

The result is `2`. `read-line` returns an EOF object rather than an empty string at end of input, so blank lines still count. This example does not capture continuations inside the resource scope. The cleanup thunk also closes the port if a read raises an error and unwinds the scope.

## Write a small file and inspect it

```scheme
(import (scheme base) (scheme write) (npl fs))

(define path (path-join "." "report.txt"))
(write-file-string path "ready\n")
(display (read-file-string path))
(write (fs-stat-size (fs-stat path)))
(newline)
```

This prints `ready` and then `6`, the size in bytes. Use `read-file-bytevector` for binary data; use a port instead for large inputs. `path-join` combines components without hard-coding a separator. For file descriptors, Unix permissions, or symbolic POSIX errors, see [POSIX](posix.md).
