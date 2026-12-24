(import (scheme base)
        (npl test)
        (only (npl fs) fs-chmod)
        (only (npl process) make-temporary-directory)
        (only (npl test util) remove-tree with-environment write-text)
        (only (npl util) path-join)
        (only (scheme internal frontend)
              datum-string datum-symbol
              pkg-split-tokens pkg-system-lib-flags package-meta-link-args))

(test-begin "package-meta")

(test-equal "bare libs and framework"
  (lambda ()
    (pkg-system-lib-flags
      (list (datum-string "m")
            (list (datum-symbol "framework") (datum-string "Cocoa")))))
  '("-lm" "-framework" "Cocoa"))

(test-equal "lib-dir, lib-dirs, flag, link-flags"
  (lambda ()
    (pkg-system-lib-flags
      (list (list (datum-symbol "lib-dir") (datum-string "/opt/homebrew/lib"))
            (list (datum-symbol "lib-dirs")
                  (datum-string "/usr/local/lib")
                  (datum-string "/opt/local/lib"))
            (list (datum-symbol "flag") (datum-string "-Wl,--as-needed"))
            (list (datum-symbol "link-flags")
                  (datum-string "-L/custom/lib")
                  (datum-string "-lfoo")))))
  '("-L/opt/homebrew/lib"
    "-L/usr/local/lib"
    "-L/opt/local/lib"
    "-Wl,--as-needed"
    "-L/custom/lib"
    "-lfoo"))

(test-equal "pkg-split-tokens preserves escaped spaces"
  (lambda ()
    (pkg-split-tokens "-L/opt/vendor\\ sdk/lib -lfoo"))
  '("-L/opt/vendor sdk/lib" "-lfoo"))

(let* ((dir (make-temporary-directory))
       (meta (path-join dir "package.meta"))
       (mock (path-join dir "mock-pkg-config.sh")))
  (dynamic-wind
    (lambda () #f)
    (lambda ()
      (write-text mock
        (string-append
          "#!/bin/sh\n"
          "for arg in \"$@\"; do\n"
          "  if [ \"$arg\" = \"libavcodec\" ]; then\n"
          "    printf '%s\\n' '-L/opt/homebrew/lib -lavcodec -lavutil'\n"
          "    exit 0\n"
          "  fi\n"
          "done\n"
          "exit 1\n"))
      (fs-chmod mock #o755)
      (write-text meta
        (string-append
          "(package\n"
          "  (schema-version 3)\n"
          "  (name pkg-meta-test)\n"
          "  (version \"0.1.0\")\n"
          "  (native\n"
          "    (lib-dirs\n"
          "      (static \"/opt/static-lib\")\n"
          "      (shared \"/opt/shared-only-lib\")\n"
          "      \"/opt/common-lib\")\n"
          "    (lib-dirs (darwin (\"/opt/darwin-only\")))\n"
          "    (link-flags\n"
          "      (shared \"-Wl,-rpath,/opt/shared-lib\")\n"
          "      (static \"-Wl,--whole-archive\"))\n"
          "    (link-flags (windows (\"-lws2_32\")))\n"
          "    (pkg-config\n"
          "      (static \"libavcodec\")\n"
          "      (optional \"missing-lib\"))\n"
          "    (system-libs\n"
          "      (linux (\"m\" (static \"pthread\") (shared \"dl\")))\n"
          "      (darwin (\"m\" (static \"pthread\") (shared \"dl\")))\n"
          "      (windows (\"m\" (static \"pthread\") (shared \"dl\"))))))\n"))

      (let ((darwin-dir (cond-expand (darwin '("-L/opt/darwin-only")) (else '())))
            (win-flag (cond-expand (windows '("-lws2_32")) (else '()))))
        (with-environment "PKG_CONFIG" mock
          (lambda ()
            (test-equal "shared link args omit static-only entries"
              (lambda () (package-meta-link-args meta "shared"))
              (append '("-L/opt/shared-only-lib" "-L/opt/common-lib")
                      darwin-dir
                      '("-Wl,-rpath,/opt/shared-lib")
                      win-flag
                      '("-lm" "-ldl")))

            (test-equal "static link args with pkg-config and optional missing"
              (lambda () (package-meta-link-args meta "static"))
              (append '("-L/opt/static-lib" "-L/opt/common-lib")
                      darwin-dir
                      '("-Wl,--whole-archive")
                      win-flag
                      '("-L/opt/homebrew/lib" "-lavcodec" "-lavutil"
                        "-lm" "-lpthread")))))))
    (lambda ()
      (remove-tree dir))))

(test-end "package-meta")
(finish-tests "package-meta")
