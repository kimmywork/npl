;;; npl-mode.el --- Major mode for NPL (R7RS Scheme) with `npl lsp` and `npl fmt` -*- lexical-binding: t; -*-

;;; Commentary:
;; Provides `npl-mode' derived from `scheme-mode' with:
;; - Automatic registration for both built-in `eglot' and `lsp-mode' using `npl lsp`
;; - `npl-fmt-buffer' formatting via `npl fmt --stdin`
;; - 2/2 modern `if` indentation and `electric-pair-local-mode' bracket pairing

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

(defun npl-fmt-buffer ()
  "Format the current buffer in place using `npl fmt --stdin'."
  (interactive)
  (let* ((orig-point (point))
         (err-buf (get-buffer-create "*npl-fmt-errors*"))
         (out-buf (generate-new-buffer " *npl-fmt-out*")))
    (unwind-protect
        (let ((status (call-process-region
                       (point-min) (point-max)
                       npl-executable nil (list out-buf err-buf) nil
                       "fmt" "--stdin")))
          (if (zerop status)
              (let ((formatted (with-current-buffer out-buf (buffer-string))))
                (unless (string= formatted (buffer-string))
                  (erase-buffer)
                  (insert formatted)
                  (goto-char (min orig-point (point-max)))))
            (message "npl fmt failed (exit %s); see *npl-fmt-errors*" status)))
      (when (buffer-live-p out-buf)
        (kill-buffer out-buf)))))

;;;###autoload
(define-derived-mode npl-mode scheme-mode "NPL"
  "Major mode for editing NPL (R7RS Scheme) source files."
  (setq-local indent-tabs-mode nil)
  (setq-local lisp-indent-offset nil)
  ;; Align `if' with NPL default 2/2 style
  (put 'if 'scheme-indent-function 1)
  (put 'when 'scheme-indent-function 1)
  (put 'unless 'scheme-indent-function 1)
  (put 'guard 'scheme-indent-function 1)
  (put 'define-library 'scheme-indent-function 1)
  (put 'define-record-type 'scheme-indent-function 1)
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
