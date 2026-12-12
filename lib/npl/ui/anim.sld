; (npl ui anim) — declarative SXML motion helpers.
;
; Motion declarations are expanded at mount time into existing C-owned spring
; channels (tx=0, ty=1, scale=2, opacity=3).  No Scheme callback runs per
; frame; the C tick advances all springs at 120Hz.
(define-library (npl ui anim)
  (export motion-prop? apply-motion! motion-target!
          ui-timeline to stagger parallel)
  (import (scheme base)
          (npl ui native)
          (npl ui scene)
          (npl ui async)
          (npl thread virtual))
  (begin
    (define (motion-prop? key)
      (and (memq key '(transition initial animate exit while-hover while-tap
                                  layout-id))
           #t))

    (define (motion-get vals key default)
      (let ((p (if (pair? vals) (assq key vals) #f)))
        (if p
            (let ((v (cdr p)))
              (if (pair? v) (car v) v))
            default)))

    (define (spring-params props)
      (let ((tr (if (pair? props) (assq 'transition props) #f)))
        (let loop ((xs (if tr (cdr tr) '())) (k 380.0) (d 28.0))
          (if (null? xs)
              (cons k d)
              (let ((a (car xs)))
                (if (and (pair? a) (eq? (car a) 'transform))
                    (loop (cdr xs)
                          (if (> (length a) 2) (inexact (cadr a)) k)
                          (if (> (length a) 3) (inexact (car (cdr (cdr a)))) d))
                    (loop (cdr xs) k d)))))))

    (define (motion-target! node props . opt-kd)
      (let* ((kd (if (null? opt-kd) (cons 380.0 28.0) (car opt-kd)))
             (k (car kd))
             (d (cdr kd)))
        (let ((v (motion-get props 'translate-x #f)))
          (if v (node-animate-spring! node 0 (inexact v) k d)))
        (let ((v (motion-get props 'translate-y #f)))
          (if v (node-animate-spring! node 1 (inexact v) k d)))
        (let ((v (motion-get props 'scale #f)))
          (if v (node-animate-spring! node 2 (inexact v) k d)))
        (let ((v (motion-get props 'opacity #f)))
          (if v (node-animate-spring! node 3 (inexact v) k d)))))

    (define (default-values)
      '((translate-x 0.0) (translate-y 0.0) (scale 1.0) (opacity 1.0)))

    (define (compose-callback node key base-props target-props kd)
      (let ((prev (node-prop-ref node key #f)))
        (node-prop-set!
          node key
          (lambda args
            (if prev (apply prev args))
            (motion-target! node target-props kd)
            #t))))

    (define (apply-motion! node props)
      (let* ((kd (spring-params props))
             (init (assq 'initial props))
             (anim (assq 'animate props))
             (base (if anim (cdr anim) (default-values)))
             (hover (assq 'while-hover props))
             (tap (assq 'while-tap props)))
        ;; Initial state is written to the C node before any spring starts.
        (if init
            (let ((vals (cdr init)))
              (node-transform-set!
                node
                (inexact (motion-get vals 'translate-x
                                     (node-translate-x node)))
                (inexact (motion-get vals 'translate-y
                                     (node-translate-y node)))
                (inexact (motion-get vals 'scale (node-scale-x node)))
                (inexact (node-scale-y node))
                (inexact (motion-get vals 'opacity (node-opacity node))))))
        (if anim (motion-target! node (cdr anim) kd))
        (if hover
            (begin
              (let* ((hv (cdr hover))
                     (prev (node-prop-ref node 'on-hover-change #f)))
                (node-prop-set!
                  node 'on-hover-change
                  (lambda (h)
                    (if prev (prev h))
                    (motion-target! node (if h hv base) kd))))
              ;; Hover target for the false branch is restored by the same
              ;; callback; compose-callback is used for tap state below.
              ))
        (if tap
            (let ((tv (cdr tap)))
              (let ((prev-down (node-prop-ref node 'on-mouse-down #f)))
                (node-prop-set!
                  node 'on-mouse-down
                  (lambda args
                    (if prev-down (apply prev-down args))
                    (motion-target! node tv kd)
                    'stop)))
              (let ((prev-up (node-prop-ref node 'on-mouse-up #f)))
                (node-prop-set!
                  node 'on-mouse-up
                  (lambda args
                    (if prev-up (apply prev-up args))
                    (motion-target! node base kd)
                    'stop)))))))

    ;; ---- Timeline sugar -------------------------------------------------
    (define (to target props . opt)
      (let* ((kd (cond
                   ((and (pair? opt) (eq? (car opt) 'spring))
                    (cons (if (> (length opt) 1) (inexact (cadr opt)) 380.0)
                          (if (> (length opt) 2)
                              (inexact (car (cdr (cdr opt)))) 28.0)))
                   ((pair? opt) (car opt))
                   (else (cons 380.0 28.0))))
             (nodes (if (pair? target) target (list target))))
        (for-each (lambda (n) (motion-target! n props kd)) nodes)))

    (define (parallel . actions)
      (for-each (lambda (a) (if (procedure? a) (a))) actions))

    (define (stagger delay nodes action)
      (let loop ((ns nodes) (i 0))
        (if (pair? ns)
            (begin
              (ui-spawn-async
                (lambda ()
                  (virtual-thread-sleep! (* i delay))
                  (ui-enqueue-main! (lambda () (action (car ns)))))
                #f)
              (loop (cdr ns) (+ i 1))))))

    (define (ui-timeline . actions)
      (for-each (lambda (a) (if (procedure? a) (a))) actions))))
