(define-library (npl lsp)
  (export lsp-main)
  (import (scheme base)
          (scheme write)
          (scheme process-context)
          (only (scheme internal frontend-runtime) nplm-init-search-paths!)
          (npl lsp transport)
          (npl lsp analyzer)
          (npl lsp toolchain))
  (begin
    (define (alist-set alist key val)
      (cond
        ((null? alist) (list (cons key val)))
        ((equal? (caar alist) key) (cons (cons key val) (cdr alist)))
        (else (cons (car alist) (alist-set (cdr alist) key val)))))

    (define (alist-remove alist key)
      (cond
        ((null? alist) '())
        ((equal? (caar alist) key) (cdr alist))
        (else (cons (car alist) (alist-remove (cdr alist) key)))))

    (define (alist-lookup alist key default)
      (let ((p (assoc key alist)))
        (if p (cdr p) default)))

    (define (publish-diagnostics out root uri text)
      (let* ((syntax-diags (lsp-analyze-diagnostics text))
             (lint-diags (if (= (vector-length syntax-diags) 0)
                             (lsp-lint-diagnostics (uri->path uri) root text)
                             '()))
             (diags (lsp-merge-diagnostics syntax-diags lint-diags)))
        (lsp-notify out "textDocument/publishDiagnostics"
          (list (cons 'uri uri)
                (cons 'diagnostics diags)))))

    (define (clear-diagnostics out uri)
      (lsp-notify out "textDocument/publishDiagnostics"
        (list (cons 'uri uri)
              (cons 'diagnostics '#()))))

    (define (extract-root params)
      (let ((ruri (lsp-alist-ref 'rootUri params #f))
            (rpath (lsp-alist-ref 'rootPath params #f)))
        (cond
          ((string? ruri) (uri->path ruri))
          ((string? rpath) rpath)
          (else "."))))

    (define (server-capabilities)
      (list
        (cons 'capabilities
          (append
            (list
              (cons 'textDocumentSync 1)
              (cons 'hoverProvider #t)
              (cons 'definitionProvider #t)
              (cons 'referencesProvider #t)
              (cons 'documentSymbolProvider #t)
              (cons 'workspaceSymbolProvider #t)
              (cons 'renameProvider #t)
              (cons 'documentFormattingProvider #t)
              (cons 'completionProvider
                (list (cons 'resolveProvider #f)
                      (cons 'triggerCharacters (vector "(" " " "-")))))
            (lsp-toolchain-capabilities)))
        (cons 'serverInfo
          (list (cons 'name "npl-lsp")
                (cons 'version "0.1.0")))))

    (define (get-td-uri params)
      (let ((td (lsp-alist-ref 'textDocument params #f)))
        (and td (lsp-alist-ref 'uri td #f))))

    (define (get-pos params)
      (let ((pos (lsp-alist-ref 'position params #f)))
        (if pos
            (cons (lsp-alist-ref 'line pos 0)
                  (lsp-alist-ref 'character pos 0))
            (cons 0 0))))

    (define (lsp-main)
      (let ((in (current-input-port))
            (out (current-output-port)))
        (let loop ((docs '()) (root ".") (shutdown? #f))
          (let ((msg (lsp-read-message in)))
            (if (not msg)
                (exit (if shutdown? 0 1))
                (let ((method (lsp-alist-ref 'method msg #f))
                      (id (lsp-alist-ref 'id msg #f))
                      (params (lsp-alist-ref 'params msg '())))
                  (cond
                    ((not (string? method))
                     (loop docs root shutdown?))

                    ((string=? method "initialize")
                     (let ((new-root (extract-root params)))
                       ; The workspace joins the shared interface search paths,
                       ; so a library the editor analyzes resolves its
                       ; precompiled .nplm exactly as nplc and npli do.
                       (nplm-init-search-paths! (list new-root))
                       (when id (lsp-reply out id (server-capabilities)))
                       (loop docs new-root shutdown?)))

                    ((string=? method "initialized")
                     (loop docs root shutdown?))

                    ((string=? method "shutdown")
                     (when id (lsp-reply out id 'null))
                     (loop docs root #t))

                    ((string=? method "exit")
                     (exit (if shutdown? 0 1)))

                    ((string=? method "$/cancelRequest")
                     (loop docs root shutdown?))

                    ((string=? method "textDocument/didOpen")
                     (let* ((td (lsp-alist-ref 'textDocument params '()))
                            (uri (lsp-alist-ref 'uri td ""))
                            (txt (lsp-alist-ref 'text td "")))
                       (publish-diagnostics out root uri txt)
                       (loop (alist-set docs uri txt) root shutdown?)))

                    ((string=? method "textDocument/didChange")
                     (let* ((uri (or (get-td-uri params) ""))
                            (changes (lsp-alist-ref 'contentChanges params '#()))
                            (txt (if (and (vector? changes) (> (vector-length changes) 0))
                                     (lsp-alist-ref 'text
                                       (vector-ref changes (- (vector-length changes) 1))
                                       (alist-lookup docs uri ""))
                                     (alist-lookup docs uri ""))))
                       (publish-diagnostics out root uri txt)
                       (loop (alist-set docs uri txt) root shutdown?)))

                    ((string=? method "textDocument/didSave")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (lsp-alist-ref 'text params (alist-lookup docs uri ""))))
                       (publish-diagnostics out root uri txt)
                       (loop (alist-set docs uri txt) root shutdown?)))

                    ((string=? method "textDocument/didClose")
                     (let ((uri (or (get-td-uri params) "")))
                       (clear-diagnostics out uri)
                       (loop (alist-remove docs uri) root shutdown?)))

                    ((string=? method "textDocument/documentSymbol")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (alist-lookup docs uri "")))
                       (when id (lsp-reply out id (lsp-document-symbols txt)))
                       (loop docs root shutdown?)))

                    ((string=? method "workspace/symbol")
                     (let ((q (lsp-alist-ref 'query params "")))
                       (when id (lsp-reply out id (lsp-workspace-symbols docs q)))
                       (loop docs root shutdown?)))

                    ((string=? method "textDocument/definition")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (alist-lookup docs uri ""))
                            (pos (get-pos params)))
                       (when id
                         (lsp-reply out id
                           (lsp-definition root uri txt (car pos) (cdr pos))))
                       (loop docs root shutdown?)))

                    ((string=? method "textDocument/references")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (alist-lookup docs uri ""))
                            (pos (get-pos params)))
                       (when id
                         (lsp-reply out id
                           (lsp-references docs uri txt (car pos) (cdr pos))))
                       (loop docs root shutdown?)))

                    ((string=? method "textDocument/hover")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (alist-lookup docs uri ""))
                            (pos (get-pos params)))
                       (when id
                         (lsp-reply out id
                           (lsp-hover root txt (car pos) (cdr pos))))
                       (loop docs root shutdown?)))

                    ((string=? method "textDocument/completion")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (alist-lookup docs uri ""))
                            (pos (get-pos params))
                            (base (lsp-completion root txt (car pos) (cdr pos))))
                       (when id
                         (lsp-reply out id
                           (lsp-merge-completions base txt (car pos) (cdr pos))))
                       (loop docs root shutdown?)))

                    ((string=? method "textDocument/rename")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (alist-lookup docs uri ""))
                            (pos (get-pos params))
                            (new-name (lsp-alist-ref 'newName params "")))
                       (when id
                         (lsp-reply out id
                           (lsp-rename uri txt (car pos) (cdr pos) new-name)))
                       (loop docs root shutdown?)))

                    ((string=? method "textDocument/formatting")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (alist-lookup docs uri "")))
                       (when id (lsp-reply out id (lsp-format-document txt root)))
                       (loop docs root shutdown?)))

                    ((string=? method "textDocument/onTypeFormatting")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (alist-lookup docs uri ""))
                            (pos (get-pos params))
                            (ch (lsp-alist-ref 'ch params "\n")))
                       (when id
                         (lsp-reply out id
                           (lsp-on-type-format txt (car pos) ch root)))
                       (loop docs root shutdown?)))

                    ((string=? method "textDocument/semanticTokens/full")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (alist-lookup docs uri "")))
                       (when id (lsp-reply out id (lsp-semantic-tokens-full txt)))
                       (loop docs root shutdown?)))

                    ((string=? method "textDocument/foldingRange")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (alist-lookup docs uri "")))
                       (when id (lsp-reply out id (lsp-folding-ranges txt)))
                       (loop docs root shutdown?)))

                    ((string=? method "textDocument/selectionRange")
                     (let* ((uri (or (get-td-uri params) ""))
                            (txt (alist-lookup docs uri ""))
                            (positions-vec (lsp-alist-ref 'positions params '#()))
                            (positions (if (vector? positions-vec)
                                           (vector->list positions-vec)
                                           '())))
                       (when id
                         (lsp-reply out id
                           (lsp-selection-ranges txt positions)))
                       (loop docs root shutdown?)))

                    (else
                     (when id (lsp-reply-error out id -32601 "Method not found"))
                     (loop docs root shutdown?)))))))))))
