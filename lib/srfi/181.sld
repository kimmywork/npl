;; (srfi 181) — Custom Ports and Transcoders, re-exported from (npl port custom).
(define-library (srfi 181)
  (export make-custom-binary-input-port
          make-custom-textual-input-port
          make-custom-binary-output-port
          make-custom-textual-output-port
          make-custom-binary-input/output-port
          make-file-error
          make-codec
          latin-1-codec
          utf-8-codec
          utf-16-codec
          unknown-encoding-error?
          unknown-encoding-error-name
          make-transcoder
          native-transcoder
          native-eol-style
          transcoded-port
          bytevector->string
          string->bytevector
          i/o-decoding-error?
          i/o-encoding-error?
          i/o-encoding-error-char)
  (import (npl port custom)))
