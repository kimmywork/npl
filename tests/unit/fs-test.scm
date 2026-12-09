;; Unit tests for (npl fs) — cross-platform filesystem & path utilities.
(import (scheme base)
        (npl test)
        (npl fs)
        (npl thread virtual))

(test-begin "npl-fs")

;; 1. Path utilities
(test-equal "path-ops"
  '(#t "a/b/c" ("a" "b" "c") "a/b" "file.txt" "txt" "a/b/file.scm" "a/c" #t #f)
  (list (path-separator? #\/)
        (path-join "a" "b" "c")
        (path-split "a/b/c")
        (path-dirname "a/b/file.txt")
        (path-basename "a/b/file.txt")
        (path-extension "a/b/file.txt")
        (path-replace-extension "a/b/file.txt" "scm")
        (path-normalize "a/b/../c")
        (path-absolute? "/usr/bin")
        (path-absolute? "rel/path")))

;; 2. Directory, file, stat, Unicode filename, rename, copy, walk, delete
(test-assert "fs-lifecycle-and-unicode"
  (let* ((cwd (fs-current-directory))
         (root (path-join cwd ".tmp-fs-test-dir"))
         (sub (path-join root "nested" "sub"))
         (f1 (path-join sub "hello-世界.txt"))
         (f2 (path-join sub "copy.bin"))
         (f3 (path-join sub "renamed.txt")))
    (when (fs-exists? root) (delete-directory* root))
    (dynamic-wind
      (lambda () (values))
      (lambda ()
        (make-directory* sub)
        (write-file-string f1 "你好 NPL")
        (write-file-bytevector f2 #u8(10 20 30))
        (copy-file f1 f3)
        (fs-rename f3 (path-join sub "moved.txt"))
        (let* ((st (fs-stat f1))
               (lst (fs-lstat f1))
               (rp (fs-realpath f1))
               (entries (fs-list-directory sub))
               (walked '()))
          (directory-walk root (lambda (p _s) (set! walked (cons p walked))))
          (fs-chmod f1 #o644)
          (let ((saved-cwd (fs-current-directory)))
            (fs-change-directory! sub)
            (let ((in-sub (fs-current-directory)))
              (fs-change-directory! saved-cwd)
              (and (fs-stat? st)
                   (fs-stat? lst)
                   (eq? (fs-stat-type st) 'file)
                   (> (fs-stat-size st) 0)
                   (integer? (fs-stat-mode st))
                   (integer? (fs-stat-mtime st))
                   (integer? (fs-stat-atime st))
                   (integer? (fs-stat-ctime st))
                   (fs-exists? f1)
                   (fs-file? f1)
                   (fs-directory? sub)
                   (not (fs-symlink? f1))
                   (string? rp)
                   (string? in-sub)
                   (string=? (read-file-string f1) "你好 NPL")
                   (equal? (read-file-bytevector f2) #u8(10 20 30))
                   (= (length entries) 3)
                   (>= (length walked) 4)
                   (begin
                     (fs-delete-file f2)
                     (not (fs-exists? f2)))
                   (begin
                     (let ((empty-dir (path-join root "empty")))
                       (fs-make-directory empty-dir)
                       (let ((ok (fs-directory? empty-dir)))
                         (fs-remove-directory empty-dir)
                         (and ok (not (fs-exists? empty-dir)))))))))))
      (lambda ()
        (when (fs-exists? root) (delete-directory* root))))))

;; 3. Symlink & readlink (skip gracefully on Windows without symlink privilege)
(test-assert "fs-symlink-and-readlink"
  (let* ((cwd (fs-current-directory))
         (root (path-join cwd ".tmp-fs-sym-dir"))
         (target (path-join root "target.txt"))
         (link (path-join root "link.txt")))
    (when (fs-exists? root) (delete-directory* root))
    (dynamic-wind
      (lambda () (values))
      (lambda ()
        (make-directory* root)
        (write-file-string target "sym-body")
        (guard (exn (else
                      (cond-expand
                        (windows #t)
                        (else (raise exn)))))
          (fs-symlink target link)
          (and (fs-symlink? link)
               (string? (fs-readlink link))
               (string=? (read-file-string link) "sym-body"))))
      (lambda ()
        (when (fs-exists? root) (delete-directory* root))))))

;; ---- Edge cases around links, creation races and long targets ----

;; copy-file must not resolve the destination before copying: when the
;; destination is a dangling symlink, fs-exists? (lstat) says yes and
;; fs-realpath raises ENOENT. The copy has to go through the link.
(test-equal "fs-copy-file-over-dangling-link"
  #t
  (let* ((root (path-join (fs-current-directory) ".tmp-fs-link-edge"))
         (src (path-join root "src.txt"))
         (link (path-join root "link.txt")))
    (dynamic-wind
      (lambda () (values))
      (lambda ()
        (when (fs-exists? root) (delete-directory* root))
        (make-directory* root)
        (write-file-string src "payload")
        (fs-symlink (path-join root "missing.txt") link)
        ;; The copy goes through the link to the file it names.
        (copy-file src link)
        (and (string=? (read-file-string link) "payload")
             (string=? (read-file-string (path-join root "missing.txt"))
                       "payload")))
      (lambda ()
        (when (fs-exists? root) (delete-directory* root))))))

;; Two virtual threads creating the same tree both pass the existence check
;; and one mkdir loses with EEXIST. That is not an error.
(test-equal "fs-make-directory-star-concurrent"
  '(#t #t #t)
  (let* ((root (path-join (fs-current-directory) ".tmp-fs-race-edge"))
         (target (path-join root "a" "b" "c")))
    (dynamic-wind
      (lambda () (values))
      (lambda ()
        (when (fs-exists? root) (delete-directory* root))
        (let ((vts
                (map (lambda (i)
                       (let ((vt (make-virtual-thread
                                   (lambda ()
                                     (make-directory* target)
                                     (virtual-thread-yield!)
                                     (make-directory* target)
                                     'done))))
                         (virtual-thread-start! vt)
                         vt))
                     '(1 2))))
          (let ((results (map virtual-thread-join! vts)))
            (list (equal? results '(done done))
                  (fs-directory? target)
                  (fs-directory? root)))))
      (lambda ()
        (when (fs-exists? root) (delete-directory* root))))))

;; readlink must return the whole target, not the first buffer's worth.
(test-equal "fs-readlink-long-target"
  #t
  (let* ((root (path-join (fs-current-directory) ".tmp-fs-long-edge"))
         (link (path-join root "link"))
         (target (let loop ((i 0) (acc ""))
                   (if (= i 8)
                       acc
                       (loop (+ i 1)
                             (string-append acc "abcdefghijklmnopqrstuvwxyz"
                                            "0123456789"))))))
    (dynamic-wind
      (lambda () (values))
      (lambda ()
        (when (fs-exists? root) (delete-directory* root))
        (make-directory* root)
        (fs-symlink target link)
        (string=? (fs-readlink link) target))
      (lambda ()
        (when (fs-exists? root) (delete-directory* root))))))

;; readlink on something that is not a link is an error, and that error path
;; must pop only its own cleanup frame: releasing the whole cleanup stack
;; would free whatever an enclosing runtime operation still holds.
(test-equal "fs-readlink-non-link-error"
  'raised
  (let* ((root (path-join (fs-current-directory) ".tmp-fs-readlink-edge"))
         (file (path-join root "plain.txt")))
    (dynamic-wind
      (lambda () (values))
      (lambda ()
        (when (fs-exists? root) (delete-directory* root))
        (make-directory* root)
        (write-file-string file "x")
        (guard (exn (else 'raised)) (fs-readlink file) 'no-error))
      (lambda ()
        (when (fs-exists? root) (delete-directory* root))))))

(test-end "npl-fs")
(finish-tests "npl-fs")
