# Inspect Unix file metadata

Use `(npl unix)` when you need POSIX error names, descriptor ownership, permissions, or metadata. Start with [`(npl fs)`](io.md) if all you need is to read a file or join paths.

In a scratch directory, create the input with `printf 'ready\n' > report.txt`. Save this as `inspect.scm` and run `npli inspect.scm`:

```scheme
(import (scheme base) (scheme write) (npl unix))

(guard (condition
         ((posix-error? condition)
          (write (posix-error-name condition))
          (newline)))
  (let ((info (file-info "report.txt" #t)))
    (write (list (file-info-regular? info) (file-info:size info)))
    (newline)))
```

This prints `(#t 6)`. The second argument to `file-info` asks to follow symbolic links. Try changing the filename to a nonexistent one to see the POSIX error name rather than a normal metadata record.

When using `fd->port`, the port takes ownership of that descriptor; do not close it independently or wrap it twice. Directory iteration returns host order, so sort explicitly if you need stable output. See [SRFI 170](https://srfi.schemers.org/srfi-170/srfi-170.html) for details and the [SRFI inventory](../reference/srfis.md) for NPL's boundaries.

## Open with flags and transfer ownership once

In a scratch directory, use create plus exclusive flags to make a new file without silently overwriting one. The POSIX port returned by `open-file` owns its descriptor; `port-fileno` borrows the descriptor while the port remains open, not creates a second owner.

```scheme doc-run
(import (scheme base) (scheme write)
        (only (scheme file) delete-file)
        (npl unix))

(define output
  (open-file "ready.txt" textual-output (+ open/create open/exclusive) #o600))
(dynamic-wind
  (lambda () #f)
  (lambda ()
    (display "ready" output)
    (newline output)
    (write (exact-integer? (port-fileno output)))
    (newline))
  (lambda () (close-port output)))
(write (file-info:size (file-info "ready.txt" #t)))
(newline)
(delete-file "ready.txt")
;; #t
;; 6
```

The supported flag family covers append, create, exclusive, nofollow, and truncate; combining distinct single-bit flags with addition builds the mask. Unknown bits are rejected. The port type controls text versus binary and input versus output. The buffering argument is accepted but host `fdopen` buffering currently applies. The file's final mode can also be affected by the process umask; avoid changing the process-wide umask temporarily inside a multithreaded library.

## Pick the metadata or process operation you need

- Use `file-info` for inode, device, ownership, size, mode, type, and UTC access/change/modification timestamps. On ports the symlink-follow flag is ignored. `set-file-times` accepts explicit UTC times or `time/now` and `time/unchanged`; a timestamp before 1970 is still a timestamp.
- Use `open-directory`, `read-directory`, and `close-directory` when you need incremental reading. `directory-files` materializes entries; `make-directory-files-generator` provides a generator. Sort explicitly for deterministic output. When finished with a closed directory object, open a new object rather than reusing it.
- Use `user-info` or `group-info` for host database records and distinguish real IDs from effective IDs. For ownership changes use `owner/unchanged` or `group/unchanged` when only one field needs to change.
- Use `create-temp-file` for a temporary file. `call-with-temporary-filename` checks a candidate name using a create/remove sequence; the name is not a reservation afterward.
- Use `posix-time` for UTC and `monotonic-time` for elapsed time. Environment setters, current-directory setters, and the umask change process state, so coordinate calls that can affect other work.

The alias `(srfi 170)` exposes the same bindings. Determine what your supported hosts implement before depending on Unix-only operations and interpret `posix-error-name` instead of matching the platform-specific error message.
