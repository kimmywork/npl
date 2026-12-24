;; `npl lsp` subcommand — exposes the NPL Language Server over stdio JSON-RPC.

(define (lsp-usage)
  (display
    (string-append
      "usage: npl lsp [--stdio]\n"
      "options:\n"
      "  --stdio            run JSON-RPC 2.0 server over stdin/stdout (default)\n"
      "  -h, --help         show this help and exit\n")))

(define (lsp-command args)
  (cond
    ((and (pair? args)
          (member (car args) '("-h" "--help" "help")))
     (lsp-usage)
     0)
    ((or (null? args)
         (and (= (length args) 1)
              (string=? (car args) "--stdio")))
     (lsp-main)
     0)
    (else
     (display "npl lsp: unknown option " (current-error-port))
     (display (car args) (current-error-port))
     (newline (current-error-port))
     (lsp-usage)
     2)))
