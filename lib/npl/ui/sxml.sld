; (npl ui sxml) — SXML / S-exp Declarative Component Engine.
;
; Compiles SXML-like trees into Retained Scene Nodes with:
;   - Static props applied once at mount time (zero runtime subscription overhead)
;   - Dynamic props (Signal, Computed, or 0-arg thunk) bound to single-node
;     fine-grained effects that patch ONLY the affected property
;   - ui-show (conditional branch with child Owner disposal)
;   - ui-for  (keyed list reconciliation reusing item Owners & Scene Nodes)
;   - define-component macro with optional keyword defaults
(define-library (npl ui sxml)
  (export define-component mount-vnode read-reactive
          ui-show ui-for
          vnode-tag vnode-props vnode-children)
  (import (scheme base)
          (npl control marks)
          (npl ui signal)
          (npl ui scene)
          (npl ui anim))
  (begin
    (define-syntax define-component
      (syntax-rules ()
        ((_ (name arg ...) body ...)
         (define (name arg ...) body ...))))

    ;; Dynamic branch markers returned by ui-show and ui-for
    (define-record-type <ui-show-node>
      (%make-ui-show cond-fn then-fn else-fn)
      ui-show-node?
      (cond-fn show-cond)
      (then-fn show-then)
      (else-fn show-else))

    (define-record-type <ui-for-node>
      (%make-ui-for items-fn key-fn render-fn)
      ui-for-node?
      (items-fn for-items)
      (key-fn for-key)
      (render-fn for-render))

    (define (ui-show cond-src then-fn . opt-else)
      (%make-ui-show cond-src then-fn (if (null? opt-else) #f (car opt-else))))

    (define (ui-for items-src key-fn render-fn)
      (%make-ui-for items-src key-fn render-fn))

    ;; Normalize SXML attribute list:
    ;;   Supports both '(@ (k v) ...) and plist '(k v k2 v2 ...) and '()
    (define (normalize-props raw)
      (cond
        ((null? raw) '())
        ((and (pair? raw) (eq? (car raw) '@))
         (map (lambda (kv) (cons (car kv) (cadr kv))) (cdr raw)))
        ((and (pair? raw) (pair? (car raw)))
         (map (lambda (kv) (cons (car kv) (if (pair? (cdr kv)) (cadr kv) (cdr kv)))) raw))
        (else
         (let loop ((xs raw) (acc '()))
           (if (or (null? xs) (null? (cdr xs)))
               (reverse acc)
               (loop (cddr xs) (cons (cons (car xs) (cadr xs)) acc)))))))

    (define (vnode-tag v) (car v))
    (define (vnode-props v)
      (if (and (pair? (cdr v)) (or (null? (cadr v)) (list? (cadr v))))
          (normalize-props (cadr v))
          '()))
    (define (vnode-children v)
      (if (and (pair? (cdr v)) (or (null? (cadr v)) (list? (cadr v))))
          (cddr v)
          (cdr v)))

    (define (reactive-value? x)
      (or (signal? x) (computed? x) (procedure? x)))

    (define (read-reactive x)
      (cond
        ((or (signal? x) (computed? x)) (signal-get x))
        ((procedure? x) (x))
        (else x)))

    (define (event-prop? key)
      (and (memq key '(on-click on-mouse-down on-mouse-up on-mouse-move
                       on-hover-change on-wheel on-key-down on-key-up
                       on-char on-ime on-focus on-blur on-paint))
           #t))

    (define (bind-prop! node key val)
      (if (and (not (event-prop? key)) (reactive-value? val))
          (create-effect
            (lambda ()
              (node-prop-set! node key (read-reactive val))))
          (node-prop-set! node key val)))

    ;; Mount a vnode tree into a Retained <scene-node> under the current Owner.
    (define (mount-vnode vnode)
      (cond
        ((scene-node? vnode) vnode)
        ((string? vnode)
         (let ((n (make-scene-node 'text)))
           (node-prop-set! n 'text vnode)
           n))
        ((reactive-value? vnode)
         (let ((n (make-scene-node 'text)))
           (create-effect
             (lambda ()
               (let ((v (read-reactive vnode)))
                 (node-prop-set! n 'text (if (string? v) v "")))))
           n))
        ((ui-show-node? vnode)
         (let ((host (make-scene-node 'fragment))
               (branch-owner #f)
               (last-truthy 'unset))
           (create-effect
             (lambda ()
               (let ((t (if (read-reactive (show-cond vnode)) #t #f)))
                 (if (not (eq? t last-truthy))
                     (begin
                       (set! last-truthy t)
                       (if branch-owner (dispose-owner! branch-owner))
                       (set! branch-owner #f)
                       (let ((fn (if t (show-then vnode) (show-else vnode))))
                         (if fn
                             (let ((child
                                    (create-root
                                      (lambda (dispose)
                                        (set! branch-owner (current-owner))
                                        (mount-vnode (fn))))))
                               (node-replace-children! host (list child)))
                             (node-replace-children! host '()))))))))
           (on-cleanup (lambda () (if branch-owner (dispose-owner! branch-owner))))
           host))
        ((ui-for-node? vnode)
         (let ((host (make-scene-node 'fragment))
               ;; alist of (key . (item-sig owner node))
               (entries '()))
           (create-effect
             (lambda ()
               (let* ((items (read-reactive (for-items vnode)))
                      (key-fn (for-key vnode))
                      (render-fn (for-render vnode))
                      (next-entries '())
                      (next-nodes '()))
                 (for-each
                   (lambda (item)
                     (let* ((k (key-fn item))
                            (existing (assoc k entries)))
                       (if existing
                           (let ((rec (cdr existing)))
                             ;; Update existing item signal without remounting!
                             (signal-set! (car rec) item)
                             (set! next-entries (cons existing next-entries))
                             (set! next-nodes (cons (list-ref rec 2) next-nodes)))
                           (let ((item-sig (make-signal item))
                                 (item-owner #f)
                                 (item-node #f))
                             (set! item-node
                               (create-root
                                 (lambda (dispose)
                                   (set! item-owner (current-owner))
                                   (mount-vnode (render-fn item-sig)))))
                             (set! next-entries
                               (cons (cons k (list item-sig item-owner item-node))
                                     next-entries))
                             (set! next-nodes (cons item-node next-nodes))))))
                   items)
                 ;; Dispose removed keys
                 (for-each
                   (lambda (old-entry)
                     (if (not (assoc (car old-entry) next-entries))
                         (dispose-owner! (cadr (cdr old-entry)))))
                   entries)
                 (set! entries (reverse next-entries))
                 (node-replace-children! host (reverse next-nodes)))))
           (on-cleanup
             (lambda ()
               (for-each (lambda (e) (dispose-owner! (cadr (cdr e)))) entries)
               (set! entries '())))
           host))
        ((pair? vnode)
         (let* ((tag (vnode-tag vnode))
                (props (vnode-props vnode))
                (children (vnode-children vnode))
                (node (make-scene-node tag)))
           (for-each (lambda (kv) (bind-prop! node (car kv) (cdr kv))) props)
           (apply-motion! node props)
           (if (and (eq? tag 'text) (= (length children) 1))
               (bind-prop! node 'text (car children))
               (for-each
                 (lambda (ch)
                   (if ch
                       (if (and (list? ch) (not (null? ch)) (scene-node? (car ch)))
                           (for-each (lambda (sn) (node-append-child! node sn)) ch)
                           (node-append-child! node (mount-vnode ch)))))
                 children))
           node))
        (else (make-scene-node 'empty)))))
)
