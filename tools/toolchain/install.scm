    (define (clean-command root work . arguments)
      (let ((home (if (get-environment-variable "HOME")
                      (get-environment-variable "HOME")
                      "/tmp")))
        (append (list "/usr/bin/env" "-i" "PATH=/usr/bin:/bin"
                      (string-append "HOME=" home)
                      (string-append "TMPDIR=" work))
                ; Let the installed executable write counters without
                ; reintroducing compiler, library or loader overrides.
                (let collect ((keys '("NPL_ENABLE_PROFILING" "NPL_PROFILE_ROOT" "NPL_PROFILE_OUT")))
                  (if (null? keys)
                      '()
                      (let ((value (get-environment-variable (car keys))))
                        (if value
                            (cons (string-append (car keys) "=" value) (collect (cdr keys)))
                            (collect (cdr keys))))))
                arguments)))

    (define (install-files-present? prefix)
      (let loop ((rest
                   (list (path-join prefix "bin/nplc")
                         (path-join prefix "bin/npli")
                         (path-join prefix "libexec/npl/qbe")
                         (path-join prefix "lib/npl/libnpl_runtime.a")
                         (path-join prefix "lib/npl/native/native.meta")
                         (path-join prefix "lib/npl/native/c-struct-layouts.meta")
                         (path-join prefix "share/npl/lib/scheme/base.sld")
                         (path-join prefix "share/npl/lib/scheme/internal/frontend.sld")
                         (path-join prefix "share/npl/lib/npl/compiler/driver.sld")
                         (path-join prefix "include/npl/npl.h"))))
        (cond
          ((null? rest) #t)
          ((file-exists? (car rest)) (loop (cdr rest)))
          (else #f))))

    (define (check-install root)
      (let* ((build (string-append root "/build"))
             (work (make-temporary-directory))
             (prefix (path-join work "prefix with space"))
             (project (path-join work "project"))
             (source (string-append root "/src/compiler/tests/driver-hello.scm"))
             (extension (string-append root "/src/compiler/tests/c-extension"))
             (version (trim-newline (read-text-file (string-append root "/VERSION"))))
             (nplc (path-join prefix "bin/nplc"))
             (npli (path-join prefix "bin/npli"))
             (runtime (path-join prefix "lib/npl/libnpl_runtime.a")))
        (define (step label ok?)
          (if ok? #t (driver-fail label)))
        (dynamic-wind
          (lambda () #f)
          (lambda ()
            (create-directory project)
            (and
              (step "install"
                    (= (run-command "cmake" "--install" build "--prefix" prefix) 0))
              (step "install files" (install-files-present? prefix))
              (step "tests installed"
                    (not (file-exists? (path-join prefix "share/npl/src"))))
              (let ((hello (path-join project "hello.scm"))
                    (script (path-join project "script.scm")))
                (write-text hello (read-text-file source))
                (write-text script
                  (string-append
                    "(import (scheme base) (scheme write) (scheme char)"
                    " (scheme process-context))\n"
                    "(write (list (char-upcase #\\a) (cdr (command-line))))\n"
                    "(newline)\n"))
                (with-directory project
                  (lambda ()
                    (let ((hello-out (path-join work "hello.out"))
                          (typed-out (path-join work "typed.out"))
                          (version-out (path-join work "v1"))
                          (script-out (path-join work "script.out"))
                          (prompt (path-join work "prompt.in"))
                          (prompt-out (path-join work "prompt.out"))
                          (installed-ssa (path-join work "installed.ssa"))
                          (tree-ssa (path-join work "tree.ssa")))
                      (and
                        (step "installed nplc"
                              (= (run-command (clean-command root work nplc "hello.scm")) 0))
                        (step "installed hello status"
                              (= (run-process* (list (path-join project "hello"))
                                               #f hello-out
                                               (path-join work "hello.err"))
                                 0))
                        (step "installed hello output"
                              (string=? (read-text-file hello-out) "hello from nplc\n"))
                        (step "installed -c"
                              (= (run-command (clean-command root work nplc "-c" "hello.scm")) 0))
                        (step "installed link"
                              (= (run-command (clean-command root work "cc" "-o" "linked"
                                                             "hello.o" runtime "-lm"))
                                 0))
                        (step "installed header"
                              (= (run-command (clean-command root work "cc" "-std=c99"
                                                             "-Wall" "-Werror" "-I"
                                                             (path-join prefix "include/npl")
                                                             "-c" "-o" "clamp.o"
                                                             (path-join extension "clamp.c")))
                                 0))
                        (step "typed object"
                              (= (run-command (clean-command root work "cc" "-std=c99" "-c"
                                                             "-o" "typed.o"
                                                             (path-join extension "typed.c")))
                                 0))
                        (step "ar"
                              (= (run-command (clean-command root work "ar" "rcs"
                                                             "libdemotyped.a" "typed.o"))
                                 0))
                        (begin
                          (write-text (path-join project "typed.scm")
                                      (read-text-file (path-join extension "typed.scm")))
                          #t)
                        (step "typed link"
                              (= (run-command (clean-command root work nplc "typed.scm"
                                                             "-L" "." "-l" "demotyped"))
                                 0))
                        (step "typed status"
                              (= (run-process* (list (path-join project "typed"))
                                               #f typed-out
                                               (path-join work "typed.err"))
                                 0))
                        (step "typed output"
                              (file-equal? (path-join extension "typed.out") typed-out))
                        (step "installed version status"
                              (= (run-process* (clean-command root work nplc "--version")
                                               #f version-out
                                               (path-join work "v1.err"))
                                 0))
                        (step "installed version"
                              (string=? (trim-newline (read-text-file version-out))
                                        (string-append "nplc " version)))
                        (step "installed npli script status"
                              (= (run-process* (clean-command root work npli "script.scm" "x")
                                               #f script-out
                                               (path-join work "script.err"))
                                 0))
                        (step "installed npli script"
                              (string=? (trim-newline (read-text-file script-out))
                                        "(#\\A (\"x\"))"))
                        (begin
                          (write-text prompt "(+ 40 2)\n")
                          #t)
                        (step "installed prompt status"
                              (= (run-process* (clean-command root work npli "--no-prompt")
                                               prompt prompt-out
                                               (path-join work "prompt.err"))
                                 0))
                        (step "installed prompt"
                              (string=? (trim-newline (read-text-file prompt-out)) "42"))
                        (step "installed SSA status"
                              (= (run-process* (clean-command root work nplc
                                                              "--emit=ssa" "hello.scm")
                                               #f installed-ssa
                                               (path-join work "ssa.err"))
                                 0))
                        (step "tree SSA status"
                              (= (run-process* (list (path-join root "build/bin/nplc")
                                                     "--emit=ssa" "hello.scm")
                                               #f tree-ssa
                                               (path-join work "ssa2.err"))
                                 0))
                        (step "installed SSA"
                              (file-equal? installed-ssa tree-ssa))
                        (begin
                          (display "install layout: PASS")
                          (newline)
                          #t))))))))
          (lambda ()
            (remove-tree work)))))

    (define (driver-temporaries-clean? directory)
      (let ((entries (directory-files directory #t)))
        (or (null? entries)
            ;; Xcode can leave its tool lookup cache in the caller's TMPDIR.
            (and (platform-feature? 'darwin)
                 (equal? entries '("xcrun_db"))
                 (file-info-regular? (file-info (path-join directory "xcrun_db") #f))))))

    (define (line-after-prefix text prefix)
      (let ((index (string-contains text prefix)))
        (if (not index)
            #f
            (let ((start (+ index (string-length prefix)))
                  (end (let loop ((cursor (+ index (string-length prefix))))
                         (if (= cursor (string-length text))
                             cursor
                             (if (char=? (string-ref text cursor) #\newline)
                                 cursor
                                 (loop (+ cursor 1)))))))
              (substring text start end)))))
