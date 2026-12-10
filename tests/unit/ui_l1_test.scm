(import (except (scheme base) make-parameter)
        (scheme write)
        (npl control parameters)
        (npl ui signal)
        (npl ui scene)
        (npl ui sxml))

(define failures 0)
(define (check name cond)
  (if cond
      (begin (display "PASS: ") (display name) (newline))
      (begin
        (set! failures (+ failures 1))
        (display "FAIL: ") (display name) (newline))))

;; 1. Glitch-Free Diamond DAG
(let* ((a (make-signal 1))
       (b (make-computed (lambda () (+ (signal-get a) 1))))
       (c (make-computed (lambda () (* (signal-get a) 2))))
       (d (make-computed (lambda () (+ (signal-get b) (signal-get c)))))
       (seen '()))
  (define dispose
    (create-root
      (lambda (d-fn)
        (create-effect
          (lambda ()
            (set! seen (cons (list (signal-get b) (signal-get c) (signal-get d)) seen))))
        d-fn)))
  (check "diamond initial consistent" (equal? (car seen) '(2 2 4)))
  (signal-set! a 10)
  (check "diamond update glitch-free (single consistent observation)"
         (and (= (length seen) 2)
              (equal? (car seen) '(11 20 31))))
  ;; 2. Batch coalescing
  (batch
    (lambda ()
      (signal-set! a 20)
      (signal-set! a 30)))
  (check "batch coalesces multiple updates into 1 effect"
         (and (= (length seen) 3)
              (equal? (car seen) '(31 60 91))))
  ;; 3. Disposal stops further updates
  (dispose)
  (signal-set! a 99)
  (check "disposed root effect no longer fires" (= (length seen) 3)))

;; 4. Untrack
(let* ((s (make-signal 0))
       (runs 0))
  (define dispose
    (create-root
      (lambda (d-fn)
        (create-effect
          (lambda ()
            (set! runs (+ runs 1))
            (untrack (lambda () (signal-get s)))))
        d-fn)))
  (signal-set! s 1)
  (signal-set! s 2)
  (check "untrack prevents subscription" (= runs 1))
  (dispose))

;; 5. Suspense + Resource + ErrorBoundary (SRFI 226 prompts)
(let ((res (make-resource #f)))
  (check "suspense renders fallback while pending"
         (equal? (with-suspense
                   (lambda () 'loading)
                   (lambda () (resource-value res)))
                 'loading))
  (resource-resolve! res 42)
  (check "suspense returns value once resolved"
         (equal? (with-suspense
                   (lambda () 'loading)
                   (lambda () (resource-value res)))
                 42))
  (resource-reject! res "boom")
  (check "error-boundary catches rejected resource"
         (equal? (with-error-boundary
                   (lambda (e) (list 'caught e))
                   (lambda () (resource-value res)))
                 '(caught "boom"))))

;; 6. Parameterization Context Snapshot
(let ((theme-param (make-parameter 'light))
      (captured #f))
  (parameterize ((theme-param 'dark))
    (set! captured (current-parameterization)))
  (check "outer theme is light" (eq? (theme-param) 'light))
  (check "captured context restores dark"
         (eq? (call-with-parameterization captured (lambda () (theme-param))) 'dark)))

;; 7. SXML Fine-Grained Patching (DIRTY_PAINT without DIRTY_LAYOUT)
(let ((bg-sig (make-signal #x111111FF))
      (root #f))
  (define dispose
    (create-root
      (lambda (d-fn)
        (set! root
          (mount-vnode
            `(box (width 200 height 100 bg ,bg-sig)
               (text (color #xFFFFFFFF) "Hello"))))
        d-fn)))
  (let ((sr (make-scene-root root)))
    (scene-layout! sr 400.0 300.0)
    (check "initial bg applied" (= (node-prop-ref root 'bg 0) #x111111FF))
    (signal-set! bg-sig #x222222FF)
    (check "bg updated reactively" (= (node-prop-ref root 'bg 0) #x222222FF))
    (check "bg update sets DIRTY_PAINT without DIRTY_LAYOUT"
           (= (node-dirty root) DIRTY-PAINT)))
  (dispose))

;; 8. ui-show Owner cleanup
(let ((visible (make-signal #t))
      (cleaned 0)
      (host #f))
  (define dispose
    (create-root
      (lambda (d-fn)
        (set! host
          (mount-vnode
            (ui-show visible
              (lambda ()
                (on-cleanup (lambda () (set! cleaned (+ cleaned 1))))
                '(box (width 10 height 10))))))
        d-fn)))
  (check "ui-show mounted child" (= (length (node-children host)) 1))
  (signal-set! visible #f)
  (check "ui-show unmounted child and ran cleanup"
         (and (= (length (node-children host)) 0) (= cleaned 1)))
  (dispose))

;; 9. ui-for Keyed Reconciliation (node reuse + removal cleanup)
(let ((items (make-signal '((1 . "A") (2 . "B") (3 . "C"))))
      (disposed-keys '())
      (host #f))
  (define dispose
    (create-root
      (lambda (d-fn)
        (set! host
          (mount-vnode
            (ui-for items car
              (lambda (item-sig)
                (let ((k (car (untrack (lambda () (signal-get item-sig))))))
                  (on-cleanup (lambda () (set! disposed-keys (cons k disposed-keys))))
                  `(text () ,(lambda () (cdr (signal-get item-sig)))))))))
        d-fn)))
  (let ((node-a (car (node-children host)))
        (node-c (list-ref (node-children host) 2)))
    ;; Reorder and drop key 2, update key 1 text
    (signal-set! items '((3 . "C") (1 . "A-updated")))
    (let ((new-children (node-children host)))
      (check "ui-for has 2 children after removal" (= (length new-children) 2))
      (check "ui-for reused node C by key identity" (eq? (car new-children) node-c))
      (check "ui-for reused node A by key identity" (eq? (cadr new-children) node-a))
      (check "ui-for updated node A text in place"
             (string=? (node-prop-ref node-a 'text "") "A-updated"))
      (check "ui-for disposed removed key 2" (equal? disposed-keys '(2)))))
  (dispose))

;; 10. Hit-Testing & Click Dispatch
(let* ((clicked #f)
       (btn (mount-vnode `(box (width 100 height 40 focusable #t
                                on-click ,(lambda (_) (set! clicked #t) 'stop)))))
       (sr (make-scene-root btn)))
  (scene-layout! sr 200.0 200.0)
  (check "hit-test inside button" (eq? (scene-hit-test sr 50.0 20.0) btn))
  (check "hit-test outside button" (not (scene-hit-test sr 150.0 20.0)))
  (scene-dispatch-mouse! sr 4 0 50.0 20.0 0) ;; MOUSE_DOWN
  (scene-dispatch-mouse! sr 5 0 50.0 20.0 0) ;; MOUSE_UP -> triggers click
  (check "click dispatched and focused"
         (and clicked (eq? (scene-root-focused sr) btn))))

(if (> failures 0)
    (error "ui_l1_test failed" failures)
    (begin (display "ALL L1 TESTS PASSED") (newline)))
