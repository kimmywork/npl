; Core-AST variable reference and assignment analysis.
; When REFS is #f, collects every variable mutated by set! (tag 217); when
; REFS is #t, also collects every variable reference (tag 100). Both results
; over-approximate (they ignore shadowing), which is the safe direction for
; cell allocation, direct-call analysis, MIR lowering, and closure capture.

(define (core-names-list es refs acc)
  (if (pair-shape? es)
      (core-names-list (cdr es) refs (core-names (car es) refs acc))
      acc))

(define (core-names-bindings bs refs acc)
  (if (pair-shape? bs)
      (core-names-bindings
        (cdr bs) refs
        (if (pair-shape? (car bs))
            (core-names (cdr (car bs)) refs acc)
            acc))
      acc))

(define (core-names e refs acc)
  (if (not (pair-shape? e))
      acc
      (if (not (number? (car e)))
          (core-names-list e refs acc)
          (case (car e)
            ((100) (if refs (cons (cdr e) acc) acc))
            ((101 102 103 104 108 109 110 204) acc)
            ((200) (core-names (car (cdr (cdr e))) refs acc))
            ((211 212) (core-names-list (car (cdr (cdr e))) refs acc))
            ; (224 lambda): the wrapped continuation lambda's names.
            ((224) (core-names (car (cdr e)) refs acc))
            ; (219 cps-lambda params body): the CPS lambda's names.
            ((219) (core-names (car (cdr e)) refs acc))
            ; (223 head arguments continuation): a closure call site.
            ((223)
             (core-names (car (cdr e)) refs
               (core-names-list (car (cdr (cdr e))) refs
                 (core-names (car (cdr (cdr (cdr e)))) refs acc))))
            ((214 220 221 222)
             (core-names-list
               (car (cdr (cdr e))) refs
               (core-names-bindings (car (cdr e)) refs acc)))
            ((217)
             (core-names
               (car (cdr (cdr e))) refs
               (if (sym-atom? (car (cdr e)))
                   (cons (cdr (car (cdr e))) acc)
                   acc)))
            (else (core-names-list (cdr e) refs acc))))))

(define (collect-assigned e acc) (core-names e #f acc))
