;; Record types, constructors, sorting, and formatters for (npl lint).

(define-record-type <lint-diagnostic>
  (make-lint-diagnostic path line col severity rule-id message)
  lint-diagnostic?
  (path lint-diagnostic-path)
  (line lint-diagnostic-line)
  (col lint-diagnostic-col)
  (severity lint-diagnostic-severity)
  (rule-id lint-diagnostic-rule-id)
  (message lint-diagnostic-message))

(define-record-type <lint-rule>
  (make-lint-rule id severity config-keys layer check)
  lint-rule?
  (id lint-rule-id)
  (severity lint-rule-severity)
  (config-keys lint-rule-config-keys)
  (layer lint-rule-layer)
  (check lint-rule-check))

(define-record-type <lint-context>
  (make-lint-context path abs-path content lines ends-with-newline? rule-config forms)
  lint-context?
  (path lint-context-path)
  (abs-path lint-context-abs-path)
  (content lint-context-content)
  (lines lint-context-lines)
  (ends-with-newline? lint-context-ends-with-newline?)
  (rule-config lint-context-rule-config)
  (forms lint-context-forms))

(define-record-type <lint-config-error>
  (make-lint-config-error message irritants)
  lint-config-error?
  (message lint-config-error-message)
  (irritants lint-config-error-irritants))

(define (lint-config-fail message . irritants)
  (raise (make-lint-config-error message irritants)))

(define (lint-severity->string sev)
  (if (symbol? sev) (symbol->string sev) sev))

(define (lint-rule-id->string id)
  (if (symbol? id) (symbol->string id) id))

(define (lint-valid-severity? sev)
  (and (symbol? sev) (memq sev '(error warning info)) #t))

(define (lint-diagnostic<? a b)
  (let ((pa (lint-diagnostic-path a))
        (pb (lint-diagnostic-path b)))
    (cond
      ((string<? pa pb) #t)
      ((string>? pa pb) #f)
      ((< (lint-diagnostic-line a) (lint-diagnostic-line b)) #t)
      ((> (lint-diagnostic-line a) (lint-diagnostic-line b)) #f)
      ((< (lint-diagnostic-col a) (lint-diagnostic-col b)) #t)
      ((> (lint-diagnostic-col a) (lint-diagnostic-col b)) #f)
      (else
       (let ((ra (lint-rule-id->string (lint-diagnostic-rule-id a)))
             (rb (lint-rule-id->string (lint-diagnostic-rule-id b))))
         (cond
           ((string<? ra rb) #t)
           ((string>? ra rb) #f)
           (else (string<? (lint-diagnostic-message a)
                           (lint-diagnostic-message b)))))))))

(define (lint-sort-diagnostics diags)
  (list-sort lint-diagnostic<? diags))

(define (lint-format-diagnostic-text d)
  (string-append
    (lint-diagnostic-path d) ":"
    (number->string (lint-diagnostic-line d)) ":"
    (number->string (lint-diagnostic-col d)) ": "
    (lint-severity->string (lint-diagnostic-severity d)) " ["
    (lint-rule-id->string (lint-diagnostic-rule-id d)) "] "
    (lint-diagnostic-message d)))

(define (lint-format-text diags)
  (if (null? diags)
      ""
      (string-append
        (string-join (map lint-format-diagnostic-text diags) "\n")
        "\n")))

(define (lint-diagnostic->json-obj d)
  `((path . ,(lint-diagnostic-path d))
    (line . ,(lint-diagnostic-line d))
    (col . ,(lint-diagnostic-col d))
    (severity . ,(lint-severity->string (lint-diagnostic-severity d)))
    (rule-id . ,(lint-rule-id->string (lint-diagnostic-rule-id d)))
    (message . ,(lint-diagnostic-message d))))

(define (lint-format-json diags)
  (string-append
    (json->string
      `((version . 1)
        (diagnostics . ,(list->vector (map lint-diagnostic->json-obj diags)))))
    "\n"))
