;; (npl control marks) — SRFI 226 continuation marks .
;;
;; Marks live on the semantic continuation frames introduced by the compiler
;; (runtime/segment.c). The runtime stores persistent copy-on-write metadata;
;; this library owns the observable policy: delimiter filtering, nearest-first
;; order, absent values, list/list*/iterator/first and opaque keys. Compiled
;; and evaluated code share the same frames, continuation objects and
;; violation type.
(define-library (npl control marks)
  (export &continuation
          make-continuation-violation continuation-violation?
          continuation-violation-prompt-tag
          with-continuation-mark with-continuation-marks
          call-with-immediate-continuation-mark
          continuation-marks current-continuation-marks
          continuation-mark-set?
          continuation-mark-set->list
          continuation-mark-set->list*
          continuation-mark-set->iterator
          continuation-mark-set-first
          make-continuation-mark-key continuation-mark-key?)
  (import (except (scheme base)
                  call/cc call-with-current-continuation)
          (npl control))
  (begin
    ;; The expander recognizes with-continuation-mark as a core form. These
    ;; definitions exist for export resolution and metadata; the fallback is
    ;; only reached if a non-core expander fails to intercept the head. The
    ;; frontend exports the core-syntax binding, not this placeholder macro.
    (define-syntax with-continuation-mark
      (syntax-rules ()
        ((_ key value body)
         (syntax-error "with-continuation-mark is a core form"))))
    (define-syntax with-continuation-marks
      (syntax-rules ()
        ((_ bindings body ...)
         (syntax-error "with-continuation-marks is a core form"))))

    (define-c-primitive (%segment-current) any "npl_segment_current")
    (define-c-primitive (%segment-parent (segment any)) any
      "npl_segment_parent")
    (define-c-primitive (%segment-marks (segment any)) any
      "npl_segment_marks")
    (define-c-primitive (%segment-id (segment any)) any "npl_segment_id")
    (define-c-primitive (%mark-scope-current) any "npl_mark_scope_current")
    (define-c-primitive (%marks-continuation? (value any)) any
      "npl_continuation_p")
    (define-c-primitive (%continuation-segment (value any)) any
      "npl_continuation_segment")
    (define-c-primitive (%marks-continuation-prompts (value any)) any
      "npl_continuation_prompts")
    (define-c-primitive (%marks-prompt-tag (prompt any)) any "npl_prompt_tag")
    (define-c-primitive (%marks-prompt-list-current) any "npl_prompt_list_current")
    (define-c-primitive (%prompt-inside? (prompt any) (segment any) (splices any)) any
      "npl_prompt_inside_p")
    (define-c-primitive (%prompt-splices) any "npl_prompt_splices_capture")
    (define-c-primitive (%continuation-splices (value any)) any
      "npl_continuation_splices")

    ;; A mark set is an immutable snapshot: the runtime's segments and their
    ;; mark lists are persistent, so later marks cannot change it. Queries
    ;; re-apply the requested delimiter to the captured frame chain.
    (define-record-type continuation-mark-set
      (make-mark-set segment scope prompts splices)
      continuation-mark-set?
      (segment mark-set-segment)
      (scope mark-set-scope)
      (prompts mark-set-prompts)
      (splices mark-set-splices))

    ;; The hidden identity closure makes two keys unequal? even when their
    ;; display names match; equal? compares procedures by identity.
    (define-record-type continuation-mark-key
      (make-mark-key-record name identity)
      continuation-mark-key?
      (name continuation-mark-key-name)
      (identity continuation-mark-key-identity))

    (define (make-continuation-mark-key . rest)
      (make-mark-key-record
        (if (null? rest) (if #f #f) (car rest))
        (lambda () #f)))

    (define (default-mark-tag tag)
      (if tag tag (default-continuation-prompt-tag)))

    (define (find-prompt-by-tag tag prompts)
      (cond
        ((null? prompts) #f)
        ((eq? (%marks-prompt-tag (car prompts)) tag) (car prompts))
        (else (find-prompt-by-tag tag (cdr prompts)))))

    (define (raise-missing-mark-prompt tag)
      (raise (make-continuation-violation tag)))

    ;; One frame's marks for one key, or #f. The runtime compares keys with
    ;; identity, including for separately allocated numeric objects.
    (define (frame-mark marks key)
      (cond
        ((null? marks) #f)
        ((eq? (car (car marks)) key) (car marks))
        (else (frame-mark (cdr marks) key))))

    (define (frame-has-any? marks keys)
      (cond
        ((null? keys) #f)
        ((frame-mark marks (car keys)) #t)
        (else (frame-has-any? marks (cdr keys)))))

    ;; Frames with marks, nearest first, as (id . alist), up to (excluding)
    ;; the frame just outside the delimiter prompt. A missing delimiter
    ;; means the whole captured chain (the list*/iterator "if at all" rule).
    (define (collect-frames segment prompt bounded splices acc)
      (cond
        ((null? segment) (reverse acc))
        ((if bounded (not (%prompt-inside? prompt segment splices)) #f)
         (reverse acc))
        (else
         (let ((marks (%segment-marks segment)))
           (collect-frames (%segment-parent segment) prompt bounded splices
             (if (null? marks)
                 acc
                 (cons (cons (%segment-id segment) marks) acc)))))))

    (define (frame-id-present? id frames)
      (cond
        ((null? frames) #f)
        ((eqv? id (car (car frames))) #t)
        (else (frame-id-present? id (cdr frames)))))

    ;; The evaluator adapter can keep the marked frame in CTX->marks while
    ;; helper activations change the actual segment chain. Merge the actual
    ;; chain first, then the scope chain, keeping nearest-first order and one
    ;; entry per semantic frame id.
    (define (merge-scope-frames actual scope)
      (let loop ((rest scope) (extra '()))
        (cond
          ((null? rest)
           (if (null? extra) actual (append actual (reverse extra))))
          ((frame-id-present? (car (car rest)) actual)
           (loop (cdr rest) extra))
          (else
           (loop (cdr rest) (cons (car rest) extra))))))

    (define (mark-set-frames mark-set tag)
      (let ((prompt (find-prompt-by-tag tag (mark-set-prompts mark-set)))
            (segment (mark-set-segment mark-set))
            (scope (mark-set-scope mark-set)))
        (let ((bounded (if prompt #t #f)))
          (let ((actual (collect-frames segment prompt bounded
                          (mark-set-splices mark-set) '())))
            (if (if (null? scope) #t (eq? scope segment))
                actual
                (merge-scope-frames
                  actual
                  (collect-frames scope prompt bounded
                    (mark-set-splices mark-set) '())))))))

    (define (current-mark-set-frame tag)
      (let ((prompt (find-prompt-by-tag tag (%marks-prompt-list-current))))
        (if (not prompt)
            (raise-missing-mark-prompt tag)
            (make-mark-set (%segment-current) (%mark-scope-current)
                           (%marks-prompt-list-current) (%prompt-splices)))))

    (define (current-continuation-marks . rest)
      (let ((tag (default-mark-tag (if (null? rest) #f (car rest)))))
        (current-mark-set-frame tag)))

    (define (continuation-marks continuation . rest)
      (if (not (%marks-continuation? continuation))
          (error "continuation-marks: not a continuation" continuation))
      (let ((tag (default-mark-tag (if (null? rest) #f (car rest))))
            (prompts (%marks-continuation-prompts continuation)))
        (if (find-prompt-by-tag tag prompts)
            (let ((segment (%continuation-segment continuation)))
              (make-mark-set segment segment prompts
                             (%continuation-splices continuation)))
            (raise-missing-mark-prompt tag))))

    (define (require-mark-set mark-set tag who)
      (cond
        ((continuation-mark-set? mark-set) mark-set)
        ((not mark-set) (current-mark-set-frame tag))
        (else (error who "expected a continuation mark set or #f" mark-set))))

    ;; (list mark-set key) / (list mark-set key tag)
    (define (continuation-mark-set->list mark-set key . rest)
      (let ((tag (default-mark-tag (if (null? rest) #f (car rest)))))
        (let ((marks (require-mark-set mark-set tag
                                       "continuation-mark-set->list")))
          (mark-list-frames (mark-set-frames marks tag) key '()))))

    (define (mark-list-frames frames key acc)
      (if (null? frames)
          (reverse acc)
          (let ((entry (frame-mark (cdr (car frames)) key)))
            (mark-list-frames (cdr frames) key
              (if entry (cons (cdr entry) acc) acc)))))

    ;; (list* mark-set keys) / (list* mark-set keys obj) /
    ;; (list* mark-set keys obj tag)
    (define (continuation-mark-set->list* mark-set keys . rest)
      (let* ((obj (if (pair? rest) (car rest) #f))
             (tag (default-mark-tag
                    (if (if (pair? rest) (pair? (cdr rest)) #f)
                        (car (cdr rest))
                        #f)))
             (marks (require-mark-set mark-set tag
                                      "continuation-mark-set->list*")))
        (mark-vector-frames (mark-set-frames marks tag) keys obj '())))

    (define (mark-vector-frames frames keys obj acc)
      (if (null? frames)
          (reverse acc)
          (let ((marks (cdr (car frames))))
            (if (frame-has-any? marks keys)
                (mark-vector-frames (cdr frames) keys obj
                  (cons (mark-frame-vector marks keys obj) acc))
                (mark-vector-frames (cdr frames) keys obj acc)))))

    (define (mark-frame-vector marks keys obj)
      (list->vector
        (mark-vector-values marks keys obj)))

    (define (mark-vector-values marks keys obj)
      (if (null? keys)
          '()
          (let ((entry (frame-mark marks (car keys))))
            (cons (if entry (cdr entry) obj)
                  (mark-vector-values marks (cdr keys) obj)))))

    (define (mark-first-frame frames key obj)
      (if (null? frames)
          obj
          (let ((entry (frame-mark (cdr (car frames)) key)))
            (if entry
                (cdr entry)
                (mark-first-frame (cdr frames) key obj)))))

    ;; (first mark-set key) / (first mark-set key obj [tag])
    (define (continuation-mark-set-first mark-set key . rest)
      (let* ((obj (if (pair? rest) (car rest) #f))
             (tag (default-mark-tag
                    (if (if (pair? rest) (pair? (cdr rest)) #f)
                        (car (cdr rest))
                        #f)))
             (marks (require-mark-set mark-set tag
                                      "continuation-mark-set-first")))
        (mark-first-frame (mark-set-frames marks tag) key obj)))

    ;; The reference's functional iterator: each step returns (values item
    ;; next) and past-the-end returns #f plus a raising iterator.
    (define (continuation-mark-set->iterator mark-set keys . rest)
      (let ((items (apply continuation-mark-set->list* mark-set keys rest)))
        (mark-iterator items)))

    (define (mark-iterator items)
      (lambda ()
        (if (null? items)
            (values #f (lambda ()
                         (error "continuation-mark-set->iterator"
                                "attempt to iterate past the end")))
            (values (car items) (mark-iterator (cdr items))))))

    ;; Immediacy: only the activation frame of this call is inspected.
    (define (call-with-immediate-continuation-mark key procedure . rest)
      (let ((obj (if (null? rest) #f (car rest)))
            ;; Immediate lookup deliberately inspects only the actual call
            ;; frame; the evaluator's effective mark scope is an outward
            ;; view used by the list/first/iterator queries.
            (segment (%segment-current)))
        (let ((entry
               (if (null? segment)
                   #f
                   (frame-mark (%segment-marks segment) key))))
          (procedure (if entry (cdr entry) obj)))))))
