; (scheme internal reader) — Unified R7RS/NPL port-streaming datum reader,
; readtable parameter, and extensible #!... reader directive registry.
;
; Layer 1 (imports only (scheme base) and (npl internal primitive)) so it
; can be imported by (scheme read), (npl reader), (npl repl), and
; (scheme internal frontend) without circular dependencies.
(define-library (scheme internal reader)
  (export
    read-datum
    read-result
    reader-skip
    current-readtable-parameter
    reader-state?
    reader-state-fold-case?
    reader-state-fold-case-set!
    reader-state-colon-keyword?
    reader-state-colon-keyword-set!
    reader-state-neoteric?
    reader-state-neoteric-set!
    reader-state-ref
    reader-state-set!
    port-reader-state
    register-reader-directive!
    unregister-reader-directive!
    reader-directive-ref
    reader-directives)
  (import (except (scheme base)
                  + - * = < <= > >=
                  set-car! set-cdr! vector-set!
                  bytevector-length bytevector-u8-ref bytevector-u8-set!
                  string-length string-ref string-set! substring
                  char->integer integer->char
                  symbol->string string->symbol)
          (only (npl internal primitive)
                + - * = < <= > >=
                set-car! set-cdr! vector-set!
                bytevector-length bytevector-u8-ref bytevector-u8-set!
                string-length string-ref string-set! substring
                char->integer integer->char
                symbol->string string->symbol
                npl_make_record
                npl_number_from_string
                npl_make_hash_table
                npl_hash_table_contains_p
                npl_hash_table_set
                npl_port_reader_state
                npl_port_reader_state_set
                string->keyword))
  (begin
    (define-c-primitive (%port-reader-state-init! (port any) (fresh any)) any
      "npl_port_reader_state_init"))
  (include "reader/state.scm")
  (include "reader/atoms.scm")
  (include "curly.scm")
  (include "reader/datum.scm"))
