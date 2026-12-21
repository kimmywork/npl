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
