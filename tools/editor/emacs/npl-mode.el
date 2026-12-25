;;; npl-mode.el --- Major mode for NPL (R7RS Scheme) with `npl lsp` and `npl fmt` -*- lexical-binding: t; -*-

;;; Commentary:
;; Provides `npl-mode' derived from `scheme-mode' with:
;; - Automatic registration for both built-in `eglot' and `lsp-mode' using `npl lsp'
;; - `npl-fmt-buffer' formatting via `npl fmt --stdin'
;; - Buffer-local 2/2 modern `if' indentation and `electric-pair-local-mode' bracket pairing

;;; Code:

(require 'scheme)

(defgroup npl nil
  "Support for the NPL R7RS Scheme language and toolchain."
  :group 'languages
  :prefix "npl-")

(defcustom npl-executable "npl"
  "Path to the `npl' toolchain executable."
  :type 'string
  :group 'npl)

(defcustom npl-lsp-args '("lsp")
  "Arguments passed to `npl-executable' to start the LSP server."
  :type '(repeat string)
  :group 'npl)

(defcustom npl-enable-electric-pair t
  "When non-nil, enable `electric-pair-local-mode' in `npl-mode' buffers."
  :type 'boolean
  :group 'npl)

(defconst npl--indent-specs
  '((if . 1)
    (when . 1)
    (unless . 1)
    (guard . 1)
    (define-library . 1)
    (define-record-type . 1))
  "Buffer-local NPL indentation overrides (aligned with default 2/2 `if' style).")

(defun npl-indent-function (indent-point state)
  "Buffer-local indentation function for `npl-mode' without mutating global `scheme-mode' properties."
  (let* ((normal-indent (current-column))
         (containing-form-start (elt state 1))
         (spec (when containing-form-start
                 (save-excursion
                   (goto-char (1+ containing-form-start))
                   (let ((sym (ignore-errors (intern-soft (buffer-substring-no-properties
                                                           (point)
                                                           (progn (forward-sexp 1) (point)))))))
                     (cdr (assq sym npl--indent-specs)))))))
    (if spec
        (lisp-indent-specform spec state indent-point normal-indent)
      (scheme-indent-function indent-point state))))

(defun npl-fmt-buffer ()
  "Format the current buffer in place using `npl fmt --stdin'."
  (interactive)
  (let* ((orig-point (point))
         (err-file (make-temp-file "npl-fmt-err-"))
         (out-buf (generate-new-buffer " *npl-fmt-out*")))
    (unwind-protect
        (let ((status (call-process-region
                       (point-min) (point-max)
                       npl-executable nil (list out-buf err-file) nil
                       "fmt" "--stdin")))
          (if (zerop status)
              (let ((formatted (with-current-buffer out-buf (buffer-string))))
                (unless (string= formatted (buffer-string))
                  (erase-buffer)
                  (insert formatted)
                  (goto-char (min orig-point (point-max)))))
            (let ((err-buf (get-buffer-create "*npl-fmt-errors*")))
              (with-current-buffer err-buf
                (erase-buffer)
                (when (file-exists-p err-file)
                  (insert-file-contents err-file)))
              (message "npl fmt failed (exit %s); see *npl-fmt-errors*" status))))
      (when (buffer-live-p out-buf)
        (kill-buffer out-buf))
      (when (file-exists-p err-file)
        (delete-file err-file)))))

;;;###autoload
(define-derived-mode npl-mode scheme-mode "NPL"
  "Major mode for editing NPL (R7RS Scheme) source files."
  (setq-local indent-tabs-mode nil)
  (setq-local lisp-indent-offset nil)
  (setq-local lisp-indent-function #'npl-indent-function)
  (when npl-enable-electric-pair
    (electric-pair-local-mode 1))
  (local-set-key (kbd "C-c C-f") #'npl-fmt-buffer))

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.\\(npl\\|scm\\|sld\\)\\'" . npl-mode))

;; Built-in Eglot integration (Emacs 29+)
(with-eval-after-load 'eglot
  (add-to-list 'eglot-server-programs
               `(npl-mode . ,(cons npl-executable npl-lsp-args))))

;; lsp-mode integration
(with-eval-after-load 'lsp-mode
  (add-to-list 'lsp-language-id-configuration '(npl-mode . "npl"))
  (lsp-register-client
   (make-lsp-client
    :new-connection (lsp-stdio-connection (lambda () (cons npl-executable npl-lsp-args)))
    :activation-fn (lsp-activate-on "npl")
    :server-id 'npl-lsp)))

(provide 'npl-mode)
;;; npl-mode.el ends here
