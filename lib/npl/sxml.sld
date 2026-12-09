;; (npl sxml) — Pure-NPL XML 1.0 parser, serializer, and SXML query helpers.
;;
;; SXML representation:
;;   Document: (*TOP* child ...)
;;   Element:  (tag (@ (attr "val") ...) child ...)  or  (tag child ...)
;;   PI:       (*PI* target "content")
(define-library (npl sxml)
  (export xml->sxml sxml->xml sxml->string
          sxml-element? sxml-tag sxml-attrs sxml-attr
          sxml-children sxml-text sxml-find-all)
  (import (scheme base)
          (scheme char)
          (scheme cxr)
          (scheme case-lambda))
  (begin
    ;; ---- XML 1.0 Reader ----

    (define (xml-ws? ch)
      (and (char? ch)
           (or (char=? ch #\space)
               (char=? ch #\tab)
               (char=? ch #\newline)
               (char=? ch #\return))))

    (define (xml-skip-ws port)
      (when (xml-ws? (peek-char port))
        (read-char port)
        (xml-skip-ws port)))

    ;; XML 1.0 §2.3: NameStartChar excludes digits, '.', '-' and ':', so
    ;; `<1a>` or `<.b>` is not a name. Reusing one predicate for both
    ;; positions accepted those and produced tags no XML parser accepts.
    (define (name-start-char? ch)
      (and (char? ch)
           (or (char-alphabetic? ch)
               (char=? ch #\_)
               (char=? ch #\:))))

    (define (name-char? ch)
      (and (char? ch)
           (or (name-start-char? ch)
               (char-numeric? ch)
               (char=? ch #\-)
               (char=? ch #\.))))

    (define (read-name port)
      (let ((out (open-output-string)))
        (let ((first (peek-char port)))
          (unless (name-start-char? first)
            (error "xml->sxml: expected XML name"))
          (write-char (read-char port) out))
        (let loop ()
          (let ((ch (peek-char port)))
            (if (name-char? ch)
                (begin (write-char (read-char port) out) (loop))
                (get-output-string out))))))

    (define (decode-entity name)
      (cond
        ((string=? name "amp") "&")
        ((string=? name "lt") "<")
        ((string=? name "gt") ">")
        ((string=? name "quot") "\"")
        ((string=? name "apos") "'")
        ((and (> (string-length name) 1) (char=? (string-ref name 0) #\#))
         (let* ((hex? (and (> (string-length name) 2)
                           (or (char=? (string-ref name 1) #\x)
                               (char=? (string-ref name 1) #\X))))
                (digits (substring name (if hex? 2 1) (string-length name)))
                (code (string->number digits (if hex? 16 10))))
           (unless (and (exact-integer? code)
                        (or (= code #x9) (= code #xA) (= code #xD)
                            (and (>= code #x20) (<= code #xD7FF))
                            (and (>= code #xE000) (<= code #xFFFD))
                            (and (>= code #x10000) (<= code #x10FFFF))))
             (error "xml->sxml: invalid XML 1.0 character reference" name))
           (string (integer->char code))))
        (else (error "xml->sxml: unknown entity reference" name))))

    (define MAX-XML-DEPTH 512)

    (define (read-entity port)
      ;; '&' has already been consumed
      (let ((out (open-output-string)))
        (let loop ((n 0))
          (when (> n 64)
            (error "xml->sxml: entity reference too long"))
          (let ((ch (read-char port)))
            (cond
              ((eof-object? ch) (error "xml->sxml: unterminated entity"))
              ((char=? ch #\;) (decode-entity (get-output-string out)))
              (else (write-char ch out) (loop (+ n 1))))))))

    (define (read-attr-value port)
      (let ((quote-ch (read-char port)))
        (unless (and (char? quote-ch)
                     (or (char=? quote-ch #\") (char=? quote-ch #\')))
          (error "xml->sxml: expected quoted attribute value"))
        (let ((out (open-output-string)))
          (let loop ()
            (let ((ch (read-char port)))
              (cond
                ((eof-object? ch) (error "xml->sxml: unterminated attribute"))
                ((char=? ch quote-ch) (get-output-string out))
                ((char=? ch #\&)
                 (write-string (read-entity port) out)
                 (loop))
                ;; XML 1.0 §2.3: a literal '<' in an attribute value is a
                ;; well-formedness error; it must be `&lt;`.
                ((char=? ch #\<)
                 (error "xml->sxml: literal '<' in attribute value"))
                (else (write-char ch out) (loop))))))))

    (define (read-attributes port)
      (let loop ((acc '()))
        (xml-skip-ws port)
        (let ((ch (peek-char port)))
          (cond
            ((or (eof-object? ch) (char=? ch #\>) (char=? ch #\/))
             (reverse acc))
            (else
             (let ((aname (string->symbol (read-name port))))
               (when (let check ((xs acc))
                       (cond ((null? xs) #f)
                             ((eq? (caar xs) aname) #t)
                             (else (check (cdr xs)))))
                 (error "xml->sxml: duplicate attribute" aname))
               (xml-skip-ws port)
               (let ((eq (read-char port)))
                 (unless (and (char? eq) (char=? eq #\=))
                   (error "xml->sxml: expected '=' after attribute name" aname)))
               (xml-skip-ws port)
               (let ((aval (read-attr-value port)))
                 (loop (cons (list aname aval) acc)))))))))

    (define (skip-comment port)
      ;; "<!--" already consumed. XML 1.0 §2.5: `--` may not appear inside a
      ;; comment, so two dashes mean the comment is malformed unless they
      ;; are the closing pair.
      (let loop ((dashes 0))
        (let ((ch (read-char port)))
          (cond
            ((eof-object? ch) (error "xml->sxml: unterminated comment"))
            ((and (char=? ch #\>) (>= dashes 2)) #t)
            ((char=? ch #\-)
             ;; The only legal pair of dashes is the closing one, followed
             ;; immediately by '>'. peek-char returns eof on truncated input,
             ;; and char=? on eof raises a type error where the caller needs
             ;; the syntax error.
             (if (>= dashes 1)
                 (let ((next (peek-char port)))
                   (cond
                     ((eof-object? next)
                      (error "xml->sxml: unterminated comment"))
                     ((char=? next #\>)
                      (read-char port)
                      #t)
                     (else (error "xml->sxml: '--' inside a comment"))))
                 (loop (+ dashes 1))))
            (else (loop 0))))))

    (define (read-cdata port)
      ;; "<![CDATA[" already consumed
      (let ((out (open-output-string)))
        (let loop ((brackets 0))
          (let ((ch (read-char port)))
            (cond
              ((eof-object? ch) (error "xml->sxml: unterminated CDATA"))
              ((and (char=? ch #\>) (>= brackets 2))
               (let ((s (get-output-string out)))
                 (substring s 0 (- (string-length s) 2))))
              ((char=? ch #\])
               (write-char ch out)
               (loop (+ brackets 1)))
              (else
               (write-char ch out)
               (loop 0)))))))

    ;; XML 1.0 §2.4: the sequence `]]>` must not appear in character data.
    (define (check-text-no-cdata-end txt)
      (let ((len (string-length txt)))
        (let loop ((i 0))
          (when (< i (- len 2))
            (when (and (char=? (string-ref txt i) #\])
                       (char=? (string-ref txt (+ i 1)) #\])
                       (char=? (string-ref txt (+ i 2)) #\>))
              (error "xml->sxml: ']]>' in character data"))
            (loop (+ i 1)))))
      txt)

    (define (skip-doctype port)
      ;; "<!DOCTYPE" already consumed. Counting angle brackets alone is wrong
      ;; inside the internal subset: a quoted entity value may contain '>'
      ;; (`<!ENTITY x ">">`) and a comment may contain both. Track quoted
      ;; strings and comments so only structural brackets affect the depth.
      (define (skip-quoted quote-ch)
        (let loop ()
          (let ((ch (read-char port)))
            (cond
              ((eof-object? ch)
               (error "xml->sxml: unterminated quote in DOCTYPE"))
              ((char=? ch quote-ch) #t)
              (else (loop))))))
      (let loop ((depth 1))
        (when (> depth 0)
          (let ((ch (read-char port)))
            (cond
              ((eof-object? ch) (error "xml->sxml: unterminated DOCTYPE"))
              ((char=? ch #\") (skip-quoted #\") (loop depth))
              ((char=? ch #\') (skip-quoted #\') (loop depth))
              ((char=? ch #\<)
               (let ((bang (peek-char port)))
                 (if (and (char? bang) (char=? bang #\!))
                     (begin
                       (read-char port)
                       (let ((dash (peek-char port)))
                         (if (and (char? dash) (char=? dash #\-))
                             (begin
                               (read-char port)
                               (let ((dash2 (peek-char port)))
                                 (if (and (char? dash2) (char=? dash2 #\-))
                                     (begin
                                       (read-char port)
                                       (skip-comment port)
                                       (loop depth))
                                     (loop (+ depth 1)))))
                             (loop (+ depth 1)))))
                     (loop (+ depth 1)))))
              ((char=? ch #\>) (loop (- depth 1)))
              (else (loop depth)))))))

    (define (read-pi port)
      ;; "<?" already consumed
      (let ((target (string->symbol (read-name port))))
        (xml-skip-ws port)
        (let ((out (open-output-string)))
          (let loop ((prev-q #f))
            (let ((ch (read-char port)))
              (cond
                ((eof-object? ch) (error "xml->sxml: unterminated processing instruction"))
                ((and prev-q (char=? ch #\>))
                 (let ((s (get-output-string out)))
                   (list '*PI* target (substring s 0 (- (string-length s) 1)))))
                (else
                 (write-char ch out)
                 (loop (char=? ch #\?)))))))))

    (define (expect-chars port expected)
      (let ((len (string-length expected)))
        (let loop ((i 0))
          (when (< i len)
            (let ((ch (read-char port)))
              (unless (and (char? ch) (char=? ch (string-ref expected i)))
                (error "xml->sxml: unexpected markup" expected))
              (loop (+ i 1)))))))

    (define (read-text port)
      (let ((out (open-output-string)))
        (let loop ()
          (let ((ch (peek-char port)))
            (cond
              ((or (eof-object? ch) (char=? ch #\<))
               (get-output-string out))
              ((char=? ch #\&)
               (read-char port)
               (write-string (read-entity port) out)
               (loop))
              (else
               (write-char (read-char port) out)
               (loop)))))))

    (define (read-element port depth)
      (when (> depth MAX-XML-DEPTH)
        (error "xml->sxml: maximum nesting depth exceeded" MAX-XML-DEPTH))
      ;; '<' already consumed, next char is name start
      (let* ((tag (string->symbol (read-name port)))
             (attrs (read-attributes port))
             (ch (read-char port)))
        (cond
          ((and (char? ch) (char=? ch #\/))
           (let ((gt (read-char port)))
             (unless (and (char? gt) (char=? gt #\>))
               (error "xml->sxml: expected '>' after '/'"))
             (if (null? attrs)
                 (list tag)
                 (list tag (cons '@ attrs)))))
          ((and (char? ch) (char=? ch #\>))
           (let ((children (read-children port tag (+ depth 1))))
             (if (null? attrs)
                 (cons tag children)
                 (cons tag (cons (cons '@ attrs) children)))))
          (else (error "xml->sxml: expected '>' or '/>' in start tag" tag)))))

    (define (read-children port closing-tag depth)
      (let loop ((acc '()))
        (let ((ch (peek-char port)))
          (cond
            ((eof-object? ch)
             (if closing-tag
                 (error "xml->sxml: unexpected EOF waiting for closing tag" closing-tag)
                 (reverse acc)))
            ((char=? ch #\<)
             (read-char port)
             (let ((next (peek-char port)))
               (cond
                 ((eof-object? next) (error "xml->sxml: unexpected EOF after '<'"))
                 ((char=? next #\/)
                  (read-char port)
                  (let ((end-tag (string->symbol (read-name port))))
                    (xml-skip-ws port)
                    (let ((gt (read-char port)))
                      (unless (and (char? gt) (char=? gt #\>))
                        (error "xml->sxml: expected '>' in closing tag" end-tag)))
                    (unless (eq? end-tag closing-tag)
                      (error "xml->sxml: mismatched closing tag" closing-tag end-tag))
                    (reverse acc)))
                 ((char=? next #\?)
                  (read-char port)
                  (let ((pi (read-pi port)))
                    ;; Skip <?xml ...?> declaration at document level
                    (if (and (not closing-tag) (eq? (cadr pi) 'xml))
                        (loop acc)
                        (loop (cons pi acc)))))
                 ((char=? next #\!)
                  (read-char port)
                  (let ((c2 (peek-char port)))
                    (cond
                      ((and (char? c2) (char=? c2 #\-))
                       (expect-chars port "--")
                       (skip-comment port)
                       (loop acc))
                      ((and (char? c2) (char=? c2 #\[))
                       (expect-chars port "[CDATA[")
                       (let ((txt (read-cdata port)))
                         (loop (cons txt acc))))
                      ((and (char? c2) (char=? c2 #\D))
                       (expect-chars port "DOCTYPE")
                       (skip-doctype port)
                       (loop acc))
                      (else (error "xml->sxml: unsupported <! markup")))))
                 (else
                  (loop (cons (read-element port depth) acc))))))
            (else
             (let ((txt (read-text port)))
               (check-text-no-cdata-end txt)
               (if (and (not closing-tag) (string-all-ws? txt))
                   (loop acc)
                   (loop (cons txt acc)))))))))

    (define (string-all-ws? s)
      (let ((len (string-length s)))
        (let loop ((i 0))
          (cond
            ((= i len) #t)
            ((xml-ws? (string-ref s i)) (loop (+ i 1)))
            (else #f)))))

    (define (xml->sxml input)
      (let* ((port (if (string? input) (open-input-string input) input))
             (children (read-children port #f 0)))
        ;; XML 1.0 requires exactly one root element. Zero roots (an empty or
        ;; declaration-only document) and two top-level elements are both
        ;; errors a lenient reader turns into an SXML tree nobody can
        ;; serialize back.
        (let count-elements ((xs children) (n 0))
          (cond
            ((null? xs)
             (unless (= n 1)
               (error "xml->sxml: document must have exactly one root element"
                      n)))
            ((and (pair? (car xs)) (symbol? (caar xs))
                  (not (eq? (caar xs) '*PI*))
                  (not (eq? (caar xs) '@)))
             (count-elements (cdr xs) (+ n 1)))
            (else (count-elements (cdr xs) n))))
        (cons '*TOP* children)))

    ;; ---- SXML Serializer ----

    (define (write-escaped str attr? port)
      (let ((len (string-length str)))
        (let loop ((i 0))
          (when (< i len)
            (let ((ch (string-ref str i)))
              (cond
                ((char=? ch #\&) (write-string "&amp;" port))
                ((char=? ch #\<) (write-string "&lt;" port))
                ((char=? ch #\>) (write-string "&gt;" port))
                ((and attr? (char=? ch #\")) (write-string "&quot;" port))
                ;; An attribute value is normalized by the parser: a literal
                ;; CR, LF or TAB becomes a space unless it is a character
                ;; reference, so a value holding one would not round-trip.
                ((and attr? (char=? ch #\newline))
                 (write-string "&#xA;" port))
                ((and attr? (char=? ch #\tab))
                 (write-string "&#x9;" port))
                ((and attr? (char=? ch #\return))
                 (write-string "&#xD;" port))
                (else (write-char ch port))))
            (loop (+ i 1))))))

    ;; A tag or attribute name goes into the output verbatim, so it has to be
    ;; an XML Name: otherwise `<script>` from a data value is markup.
    (define (assert-xml-name name who)
      (let ((s (symbol->string name)))
        (unless (and (> (string-length s) 0)
                     (name-start-char? (string-ref s 0)))
          (error who "invalid XML name" name))
        (let loop ((i 1))
          (when (< i (string-length s))
            (unless (name-char? (string-ref s i))
              (error who "invalid XML name" name))
            (loop (+ i 1))))))

    (define (write-node node port)
      (cond
        ((string? node) (write-escaped node #f port))
        ((and (pair? node) (eq? (car node) '*TOP*))
         (for-each (lambda (c) (write-node c port)) (cdr node)))
        ((and (pair? node) (eq? (car node) '*PI*))
         (assert-xml-name (cadr node) "sxml->xml")
         (when (and (pair? (cddr node))
                    (string? (caddr node))
                    (let ((len (string-length (caddr node))))
                      (let loop ((i 0))
                        (and (< i (- len 1))
                             (or (and (char=? (string-ref (caddr node) i) #\?)
                                      (char=? (string-ref (caddr node) (+ i 1)) #\>))
                                 (loop (+ i 1)))))))
           ;; `?>` inside the content would end the instruction early and let
           ;; the rest of the string be parsed as markup.
           (error "sxml->xml: '?>' not allowed inside a processing instruction"))
         (write-string "<?" port)
         (write-string (symbol->string (cadr node)) port)
         (when (and (pair? (cddr node))
                    (string? (caddr node))
                    (not (string=? (caddr node) "")))
           (write-char #\space port)
           (write-string (caddr node) port))
         (write-string "?>" port))
        ((and (pair? node) (symbol? (car node)))
         (assert-xml-name (car node) "sxml->xml")
         (let* ((tag (symbol->string (car node)))
                (attrs (sxml-attrs node))
                (children (sxml-children node)))
           ;; Validate every name before the first byte is written: a
           ;; serializer that emits half an element and then raises leaves
           ;; the caller's output stream holding broken markup.
           (for-each
             (lambda (a)
               (unless (and (pair? a) (symbol? (car a)))
                 (error "sxml->xml: attribute must be a (name value) list" a))
               (assert-xml-name (car a) "sxml->xml"))
             attrs)
           (write-char #\< port)
           (write-string tag port)
           (for-each
             (lambda (a)
               (unless (and (pair? a) (symbol? (car a)))
                 (error "sxml->xml: attribute must be a (name value) list" a))
               (assert-xml-name (car a) "sxml->xml")
               (write-char #\space port)
               (write-string (symbol->string (car a)) port)
               (write-string "=\"" port)
               (write-escaped (cadr a) #t port)
               (write-char #\" port))
             attrs)
           (if (null? children)
               (write-string "/>" port)
               (begin
                 (write-char #\> port)
                 (for-each (lambda (c) (write-node c port)) children)
                 (write-string "</" port)
                 (write-string tag port)
                 (write-char #\> port)))))
        (else (error "sxml->xml: invalid SXML node" node))))

    (define sxml->xml
      (case-lambda
        ((sxml) (sxml->xml sxml (current-output-port)))
        ((sxml port) (write-node sxml port))))

    (define (sxml->string sxml)
      (let ((out (open-output-string)))
        (write-node sxml out)
        (get-output-string out)))

    ;; ---- SXML Query Helpers ----

    (define (sxml-element? node)
      (and (pair? node)
           (symbol? (car node))
           (not (eq? (car node) '*TOP*))
           (not (eq? (car node) '*PI*))
           (not (eq? (car node) '@))))

    (define (sxml-tag node)
      (if (sxml-element? node) (car node) #f))

    (define (sxml-attrs node)
      (if (and (sxml-element? node)
               (pair? (cdr node))
               (pair? (cadr node))
               (eq? (caadr node) '@))
          (cdadr node)
          '()))

    (define (sxml-attr node name)
      (let ((entry (assq name (sxml-attrs node))))
        (and entry (pair? (cdr entry)) (cadr entry))))

    (define (sxml-children node)
      (cond
        ((and (pair? node) (eq? (car node) '*TOP*)) (cdr node))
        ((sxml-element? node)
         (if (and (pair? (cdr node))
                  (pair? (cadr node))
                  (eq? (caadr node) '@))
             (cddr node)
             (cdr node)))
        (else '())))

    (define (sxml-text node)
      (let ((out (open-output-string)))
        (let walk ((n node))
          (cond
            ((string? n) (write-string n out))
            ((pair? n) (for-each walk (sxml-children n)))))
        (get-output-string out)))

    (define (sxml-find-all node tag)
      (let ((acc '()))
        (let walk ((n node))
          (when (and (sxml-element? n) (eq? (car n) tag))
            (set! acc (cons n acc)))
          (when (pair? n)
            (for-each walk (sxml-children n))))
        (reverse acc)))))
