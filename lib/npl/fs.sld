;; (npl fs) — Cross-platform filesystem and path utilities.
;;
;; Thin OS syscalls live in lib/npl/fs/native/fs.c (POSIX / Win32 UTF-16 W);
;; all path manipulation, recursive directory operations, and whole-file I/O
;; are implemented in pure NPL.
(define-library (npl fs)
  (export fs-stat? fs-stat-type fs-stat-size fs-stat-mode
          fs-stat-mtime fs-stat-atime fs-stat-ctime
          fs-stat fs-lstat fs-exists? fs-file? fs-directory? fs-symlink?
          fs-list-directory fs-make-directory fs-remove-directory
          fs-delete-file fs-rename fs-symlink fs-readlink fs-realpath
          fs-chmod fs-current-directory fs-change-directory!
          ;; Path utilities (re-exporting path-separator?, path-join, path-normalize from (npl util))
          path-separator? path-join path-normalize
          path-split path-dirname path-basename path-extension
          path-replace-extension path-absolute?
          ;; High-level pure-NPL directory & file utilities
          make-directory* delete-directory* copy-file directory-walk
          read-file-string read-file-bytevector
          write-file-string write-file-bytevector)
  (import (scheme base)
          (scheme case-lambda)
          (scheme file)
          (only (npl util) path-separator? path-join path-normalize path-absolute?))
  (include "fs/path.scm")
  (begin
    (native-package "npl_fs")

    (define-c-primitive (%fs-stat (path any)) any "npl_fs_stat")
    (define-c-primitive (%fs-lstat (path any)) any "npl_fs_lstat")
    (define-c-primitive (%fs-listdir (path any)) any "npl_fs_listdir")
    (define-c-primitive (%fs-mkdir (path any) (mode any)) any "npl_fs_mkdir")
    (define-c-primitive (%fs-rmdir (path any)) any "npl_fs_rmdir")
    (define-c-primitive (%fs-unlink (path any)) any "npl_fs_unlink")
    (define-c-primitive (%fs-rename (old any) (new any)) any "npl_fs_rename")
    (define-c-primitive (%fs-symlink (target any) (link any)) any "npl_fs_symlink")
    (define-c-primitive (%fs-readlink (path any)) any "npl_fs_readlink")
    (define-c-primitive (%fs-realpath (path any)) any "npl_fs_realpath")
    (define-c-primitive (%fs-chmod (path any) (mode any)) any "npl_fs_chmod")
    (define-c-primitive (%fs-cwd) any "npl_fs_cwd")
    (define-c-primitive (%fs-chdir (path any)) any "npl_fs_chdir")

    (define-record-type <fs-stat>
      (make-fs-stat type size mode mtime atime ctime)
      fs-stat?
      (type fs-stat-type)
      (size fs-stat-size)
      (mode fs-stat-mode)
      (mtime fs-stat-mtime)
      (atime fs-stat-atime)
      (ctime fs-stat-ctime))

    (define (vec->stat v)
      (if (not v)
          #f
          (make-fs-stat (vector-ref v 0)
                        (vector-ref v 1)
                        (vector-ref v 2)
                        (vector-ref v 3)
                        (vector-ref v 4)
                        (vector-ref v 5))))

    (define (fs-stat path) (vec->stat (%fs-stat path)))
    (define (fs-lstat path) (vec->stat (%fs-lstat path)))

    (define (fs-exists? path) (if (fs-lstat path) #t #f))
    (define (fs-file? path)
      (let ((st (fs-stat path)))
        (and st (eq? (fs-stat-type st) 'file))))
    (define (fs-directory? path)
      (let ((st (fs-stat path)))
        (and st (eq? (fs-stat-type st) 'directory))))
    (define (fs-symlink? path)
      (let ((st (fs-lstat path)))
        (and st (eq? (fs-stat-type st) 'symlink))))

    (define (fs-list-directory path) (%fs-listdir path))

    (define fs-make-directory
      (case-lambda
        ((path) (%fs-mkdir path #o755))
        ((path mode) (%fs-mkdir path mode))))

    (define (fs-remove-directory path) (%fs-rmdir path))
    (define (fs-delete-file path) (%fs-unlink path))
    (define (fs-rename old new) (%fs-rename old new))
    (define (fs-symlink target link) (%fs-symlink target link))
    (define (fs-readlink path) (%fs-readlink path))
    (define (fs-realpath path) (%fs-realpath path))
    (define (fs-chmod path mode) (%fs-chmod path mode))
    (define (fs-current-directory) (%fs-cwd))
    (define (fs-change-directory! path) (%fs-chdir path))

    ;; Pure-NPL recursive directory & whole-file helpers
    (define (make-directory* path)
      (let ((norm (path-normalize path)))
        (unless (or (string=? norm "") (string=? norm ".") (fs-directory? norm))
          (let ((parent (path-dirname norm)))
            (unless (or (string=? parent norm) (string=? parent ".")
                        (fs-directory? parent))
              (make-directory* parent)))
          ;; Two threads creating the same tree both pass the check above and
          ;; one of their mkdir calls loses with EEXIST. If the name is a
          ;; directory now, the other thread did the work and this is not an
          ;; error.
          (unless (fs-directory? norm)
            (guard (exn
                     (else
                      (unless (fs-directory? norm) (raise exn))))
              (fs-make-directory norm))))))


    (define (delete-directory* path)
      (let ((st (fs-lstat path)))
        (when st
          (cond
            ;; A link is removed itself, never the tree it names. Following
            ;; it here also raised on a dangling or over-long target, which a
            ;; recursive delete has no business doing. On Windows a junction
            ;; is a directory reparse point, so RemoveDirectoryW removes the
            ;; link where DeleteFileW fails.
            ((eq? (fs-stat-type st) 'symlink)
             (cond-expand
               (windows
                (guard (exn (else (fs-delete-file path)))
                  (fs-remove-directory path)))
               (else (fs-delete-file path))))
            ((eq? (fs-stat-type st) 'directory)
             (for-each
               (lambda (entry)
                 (delete-directory* (path-join path entry)))
               (fs-list-directory path))
             (fs-remove-directory path))
            (else (fs-delete-file path))))))

    (define (directory-walk root proc)
      (let walk ((dir root))
        (for-each
          (lambda (entry)
            (let* ((full (path-join dir entry))
                   (st (fs-lstat full)))
              (proc full st)
              (when (and st (eq? (fs-stat-type st) 'directory))
                (walk full))))
          (fs-list-directory dir))))

    (define (read-file-bytevector path)
      (let ((p (open-binary-input-file path)))
        (dynamic-wind
          (lambda () (values))
          (lambda ()
            (let ((out (open-output-bytevector)))
              (let loop ()
                (let ((chunk (read-bytevector 8192 p)))
                  (if (eof-object? chunk)
                      (get-output-bytevector out)
                      (begin
                        (write-bytevector chunk out)
                        (loop)))))))
          (lambda () (close-port p)))))

    (define (read-file-string path)
      (utf8->string (read-file-bytevector path)))

    (define (write-file-bytevector path bv)
      (let ((p (open-binary-output-file path)))
        (dynamic-wind
          (lambda () (values))
          (lambda () (write-bytevector bv p))
          (lambda () (close-port p)))))

    (define (write-file-string path str)
      (write-file-bytevector path (string->utf8 str)))

    ;; realpath raises on a dangling link, and fs-exists? uses lstat, so a
    ;; destination that is a dangling symlink looked present and then made
    ;; this raise ENOENT before any copying happened. Compare only paths that
    ;; resolve.
    (define (same-file? src dst)
      (and (fs-exists? src)
           (fs-exists? dst)
           (let ((resolved (guard (exn (else #f)) (fs-realpath dst))))
             (and resolved
                  (string=? (guard (exn (else "")) (fs-realpath src))
                            resolved)))))

    (define (copy-file src dst)
      (when (same-file? src dst)
        (error "copy-file: source and destination are the same file" src dst))
      (let ((in (open-binary-input-file src)))
        (dynamic-wind
          (lambda () (values))
          (lambda ()
            (let ((out (open-binary-output-file dst)))
              (dynamic-wind
                (lambda () (values))
                (lambda ()
                  (let loop ()
                    (let ((chunk (read-bytevector 8192 in)))
                      (unless (eof-object? chunk)
                        (write-bytevector chunk out)
                        (loop)))))
                (lambda () (close-port out)))))
          (lambda () (close-port in)))))))
