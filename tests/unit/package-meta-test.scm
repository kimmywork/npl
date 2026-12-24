(import (scheme base)
        (scheme process-context)
        (npl test)
        (only (npl process) make-temporary-directory)
        (only (npl test util) remove-tree write-text)
        (only (npl util) path-join)
        (only (scheme internal frontend)
              datum-string datum-symbol
              pkg-system-lib-flags package-meta-link-args))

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

(let* ((dir (make-temporary-directory))
       (meta (path-join dir "package.meta")))
  (dynamic-wind
    (lambda () #f)
    (lambda ()
      (write-text meta
        (string-append
          "(package\n"
          "  (schema-version 3)\n"
          "  (name pkg-meta-test)\n"
          "  (version \"0.1.0\")\n"
          "  (native\n"
          "    (lib-dirs (static \"/opt/static-lib\"))\n"
          "    (link-flags (shared \"-Wl,-rpath,/opt/shared-lib\"))\n"
          "    (pkg-config\n"
          "      (static \"libavcodec\")\n"
          "      (optional \"missing-lib\"))\n"
          "    (system-libs\n"
          "      (linux (\"m\" (static \"pthread\") (shared \"dl\")))\n"
          "      (darwin (\"m\" (static \"pthread\") (shared \"dl\")))\n"
          "      (windows (\"m\" (static \"pthread\") (shared \"dl\"))))))\n"))

      (test-equal "shared link args omit static-only entries"
        (lambda () (package-meta-link-args meta "shared"))
        '("-Wl,-rpath,/opt/shared-lib" "-lm" "-ldl"))

      (if (let ((pc (get-environment-variable "PKG_CONFIG")))
            (and (string? pc) (> (string-length pc) 0)))
          (test-equal "static link args with pkg-config and optional missing"
            (lambda () (package-meta-link-args meta "static"))
            '("-L/opt/static-lib"
              "-L/opt/homebrew/lib" "-lavcodec" "-lavutil"
              "-lm" "-lpthread"))))
    (lambda ()
      (remove-tree dir))))

(test-end "package-meta")
