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

## Keep source text separate from encoded bytes

Binary ports return bytes, not characters. Read a fixed-size buffer and use the number of bytes actually read, especially for the last chunk. Here an in-memory binary port stands in for a file so the example can run as-is.

```scheme doc-run
(import (scheme base) (scheme write))

(define (copy input output)
  (let ((buffer (make-bytevector 2)))
    (let loop ((total 0))
      (let ((n (read-bytevector! buffer input)))
        (if (eof-object? n)
            total
            (begin
              (write-bytevector buffer output 0 n)
              (loop (+ total n))))))))

(define dest (open-output-bytevector))
(define size (copy (open-input-bytevector (string->utf8 "NPLé")) dest))
(write (list size (utf8->string (get-output-bytevector dest))))
(newline)
;; (5 "NPLé")
```

The five bytes can be split inside the two-byte encoding of `é`. Do not decode each arbitrary chunk independently; use a textual input port, buffer the full framed field, or use a decoder that preserves state across chunks. With real files use `open-binary-input-file` and `open-binary-output-file` from `(scheme file)` and close both ports on errors as well as success. For text use `call-with-input-file` or an explicit resource scope.

## Handle partial writes from custom ports

With `(npl port custom)`, a binary output callback reports bytes consumed, and a textual output callback reports characters consumed. A positive short write can be retried for the remainder while the port is open. If the callback closes the port and leaves data unwritten, the write raises a file error without invoking the callback again; the portion already accepted is not rolled back.

## Discover files without depending on directory order

From an empty scratch directory, create a small input tree, then read the directory, select regular text files, and sort the names before printing. `fs-lstat` inspects a link itself, whereas `fs-stat` follows it. That distinction matters when enumerating a directory that can contain dangling links.

```scheme doc-run
(import (scheme base) (scheme write) (npl fs) (srfi 132))

(make-directory* (path-join "batch" "out"))
(write-file-string (path-join "batch" "b.txt") "beta")
(write-file-string (path-join "batch" "a.txt") "alpha")
(define (text-files root)
  (list-sort string<?
    (let loop ((entries (fs-list-directory root)) (out '()))
      (if (null? entries) out
          (let* ((name (car entries))
                 (path (path-join root name)))
            (loop (cdr entries)
                  (if (and (equal? (path-extension name) "txt")
                           (fs-file? path))
                      (cons name out) out)))))))

(write (text-files "batch"))
(newline)
(delete-directory* "batch")
;; ("a.txt" "b.txt")
```

Use `path-basename`, `path-dirname`, and `path-replace-extension` to construct output names; `path-normalize` is lexical, while `fs-realpath` asks the host about the actual path. When writing a replacement, write to a file in the same directory and rename after a successful close; handle the failure path, and do not assume a rename across filesystems is atomic. Do not call recursive deletion on an unchecked path. On Windows, the filesystem library uses Unicode path APIs; separators and permission semantics still differ from POSIX.

## Try it with input you do not control

Run the line counter on an empty file, a file with a blank line, and a final line without a newline. Test the binary copier on a payload shorter than the buffer and one with an embedded zero. For directory jobs, choose whether symlinks are supported, and treat a file disappearing between listing and opening as an error case, not an impossible state.
