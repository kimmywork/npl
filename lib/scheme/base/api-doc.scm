;; Static documentation blocks for exports without Scheme definition headers.
;; The Scheme reader ignores the comments; each empty begin is a no-op.

;;> \section{Core bindings in (scheme base)}
;;> This library provides Scheme's fundamental syntax, procedures and types. Some of its exports are implemented by the expander or runtime rather than by a Scheme definition. The signatures below describe those public interfaces without adding runtime wrappers.
;;> Start with \ref{define}, \ref{lambda} and \ref{let} for bindings. See \ref{values} and \ref{call-with-values} when a computation returns more than one result.
(begin)

;;> \binding{define}
;;> \macro{(define name expression)}
;;> \macro{(define (name formal ...) body ...)}
;;> \macro{(define (name formal ... . rest) body ...)}
;;> Create a binding in the surrounding definition context. The procedure shorthand binds a \ref{lambda}; it is not a procedure call. Internal definitions belong before the expressions in a body.
;;>
;;> \example{
;;> (define (twice x) (+ x x))
;;> (twice 9) ; => 18
;;> }
(begin)

;;> \binding{lambda}
;;> \macro{(lambda (formal ...) body ...)}
;;> \macro{(lambda (formal ... . rest) body ...)}
;;> \macro{(lambda rest body ...)}
;;> Create a procedure that closes over its lexical environment. A rest identifier receives a list of the remaining arguments; a bare identifier collects all arguments. The last body expression is in tail position.
;;>
;;> \example{
;;> ((lambda (first . rest) (cons first rest)) 1 2 3) ; => (1 2 3)
;;> }
(begin)

;;> \binding{set!}
;;> \macro{(set! name expression)}
;;> Assign to an existing variable rather than introducing a binding. Do not depend on the result of the assignment.
;;>
;;> \example{
;;> (let ((n 0)) (set! n (+ n 1)) n) ; => 1
;;> }
(begin)

;;> \binding{if}
;;> \macro{(if test consequent)}
;;> \macro{(if test consequent alternate)}
;;> Evaluate the test once. Only #f is false. Evaluate exactly one branch; if the test is false and no alternate was written, the result is unspecified.
;;>
;;> \example{
;;> (if '() 'truthy 'false) ; => truthy
;;> }
(begin)

;;> \binding{begin}
;;> \macro{(begin expression ...)}
;;> \macro{(begin definition-or-expression ...)}
;;> Evaluate a sequence in order and return the final expression's results. In a definition context, begin can splice definitions into the enclosing body.
;;>
;;> \example{
;;> (let ((n 0)) (begin (set! n 7) (+ n 1))) ; => 8
;;> }
(begin)

;;> \binding{let}
;;> \macro{(let ((name init) ...) body ...)}
;;> \macro{(let loop ((name init) ...) body ...)}
;;> Initializers see the enclosing bindings, not the new bindings. Their evaluation order is unspecified. Named let introduces a local recursive procedure callable from its body, often to express a tail-recursive loop.
;;>
;;> \example{
;;> (let ((x 10)) (let ((x 1) (y x)) y)) ; => 10
;;> (let loop ((i 3) (sum 0))
;;>   (if (= i 0) sum (loop (- i 1) (+ sum i)))) ; => 6
;;> }
(begin)

;;> \binding{let*}
;;> \macro{(let* ((name init) ...) body ...)}
;;> Bind from left to right, making each new binding visible to subsequent initializers. Use \ref{let} instead when the initializers are independent.
;;>
;;> \example{
;;> (let* ((x 3) (y (+ x 2))) (* x y)) ; => 15
;;> }
(begin)

;;> \binding{letrec}
;;> \macro{(letrec ((name init) ...) body ...)}
;;> All names are in scope throughout the initializers and body. Initializer order is unspecified; do not read or assign the recursive variables while initializing them. Procedures that only read the bindings when later called are a common use.
;;>
;;> \example{
;;> (letrec ((even (lambda (n) (or (= n 0) (odd (- n 1)))))
;;>          (odd (lambda (n) (and (> n 0) (even (- n 1))))))
;;>   (even 8)) ; => #t
;;> }
(begin)

;;> \binding{letrec*}
;;> \macro{(letrec* ((name init) ...) body ...)}
;;> All names are in scope throughout. Initializers run left to right: they can use earlier initialized variables, but must not read or assign their own or a later variable before it is initialized.
;;>
;;> \example{
;;> (letrec* ((x 4) (y (+ x 1))) y) ; => 5
;;> }
(begin)

;;> \binding{let-syntax}
;;> \macro{(let-syntax ((keyword transformer) ...) body ...)}
;;> Introduce local syntactic bindings for the body. The new keywords are not in scope inside the transformer specifications; use \ref{letrec-syntax} for references among the new keywords.
;;>
;;> \example{
;;> (let-syntax ((inc (syntax-rules () ((_ x) (+ x 1))))) (inc 9)) ; => 10
;;> }
(begin)

;;> \binding{letrec-syntax}
;;> \macro{(letrec-syntax ((keyword transformer) ...) body ...)}
;;> Introduce local syntactic bindings whose scope covers both the body and the transformer specifications. This lets one macro's template expand into another local macro use.
;;>
;;> \example{
;;> (letrec-syntax ((a (syntax-rules () ((_) (b))))
;;>                  (b (syntax-rules () ((_) 'ok))))
;;>   (a)) ; => ok
;;> }
(begin)

;;> \binding{syntax-rules}
;;> \macro{(syntax-rules (literal ...) (pattern template) ...)}
;;> \macro{(syntax-rules ellipsis (literal ...) (pattern template) ...)}
;;> Build a hygienic pattern transformer. The first matching rule supplies the template; literals match identifiers by binding, and ellipses repeat patterns and matching template pieces. The optional first identifier replaces the default ellipsis.
;;>
;;> \example{
;;> (let-syntax ((pack (syntax-rules () ((_ x ...) (list x ...)))))
;;>   (pack 1 2 3)) ; => (1 2 3)
;;> }
(begin)

;;> \binding{quote}
;;> \macro{(quote datum)}
;;> Return the literal datum without evaluating it. The reader abbreviation \code{'datum} is equivalent. Do not mutate literal pairs, strings or vectors.
;;>
;;> \example{
;;> '(a (+ 1 2)) ; => (a (+ 1 2))
;;> }
(begin)

;;> \binding{quasiquote}
;;> \macro{(quasiquote template)}
;;> Build a datum from a template, evaluating \ref{unquote} and \ref{unquote-splicing} at the active nesting level. A backtick abbreviates quasiquote.
;;>
;;> \example{
;;> (let ((x 2)) `(item ,x ,@(list 3 4))) ; => (item 2 3 4)
;;> }
(begin)

;;> \binding{unquote}
;;> \macro{(unquote expression)}
;;> Inside a \ref{quasiquote} template, evaluate the expression and insert its result as one part. A comma abbreviates unquote. This is not a procedure to call outside a template.
;;>
;;> \example{
;;> (let ((xs (list 2 3))) `(1 ,xs 4)) ; => (1 (2 3) 4)
;;> }
(begin)

;;> \binding{unquote-splicing}
;;> \macro{(unquote-splicing expression)}
;;> Inside a \ref{quasiquote} list or vector template, splice the elements of a list result into the enclosing sequence. Use comma-at for the short form.
;;>
;;> \example{
;;> (let ((xs (list 2 3))) `(1 ,@xs 4)) ; => (1 2 3 4)
;;> }
(begin)

;;> \binding{and}
;;> \macro{(and expression ...)}
;;> Evaluate left to right, stopping and returning #f at the first false result. With no operands the result is #t; otherwise the final operand is in tail position.
;;>
;;> \example{
;;> (and #t 42) ; => 42
;;> (and #f (error "not reached")) ; => #f
;;> }
(begin)

;;> \binding{or}
;;> \macro{(or expression ...)}
;;> Evaluate left to right and return the first result other than #f. With no operands the result is #f. If reached, the last operand is in tail position.
;;>
;;> \example{
;;> (or #f 'found (error "not reached")) ; => found
;;> }
(begin)

;;> \binding{when}
;;> \macro{(when test body ...)}
;;> Evaluate the body in order when the test returns a value other than #f. Use \ref{if} when you need a value on both paths.
;;>
;;> \example{
;;> (let ((n 0)) (when (< n 2) (set! n 2)) n) ; => 2
;;> }
(begin)

;;> \binding{unless}
;;> \macro{(unless test body ...)}
;;> Evaluate the body in order only when the test returns #f. Use it for conditional side effects.
;;>
;;> \example{
;;> (let ((items '())) (unless (pair? items) (set! items (list 1))) items) ; => (1)
;;> }
(begin)

;;> \binding{cond}
;;> \macro{(cond clause ... [else-clause])}
;;> \macro{(test expression ...)}
;;> \macro{(test => recipient)}
;;> \macro{(else expression ...)}
;;> Try the tests in order. A test-only clause returns its successful test value; an arrow clause calls its recipient with that value. A final else handles the fallback. Without a matching clause the result is unspecified.
;;>
;;> \example{
;;> (cond ((assq 'b '((a . 1) (b . 2))) => cdr)
;;>       (else 'missing)) ; => 2
;;> }
(begin)

;;> \binding{case}
;;> \macro{(case key clause ... [else-clause])}
;;> \macro{((datum ...) expression ...)}
;;> \macro{((datum ...) => recipient)}
;;> \macro{(else expression ...)}
;;> \macro{(else => recipient)}
;;> Evaluate the key once. Match it against literal datums using \ref{eqv?}; evaluate the first matching body or pass the key to its recipient. The optional else clause must be last.
;;>
;;> \example{
;;> (case 'b ((a e i o u) 'vowel) ((b c d) => symbol->string) (else #f)) ; => "b"
;;> }
(begin)

;;> \binding{do}
;;> \macro{(do ((name init [step]) ...) (test result ...) command ...)}
;;> Establish loop variables, then test before each iteration. If the test is false, run the commands and compute the next values from the current variables. Omit a step to retain that variable. When the test succeeds, evaluate the result expressions.
;;>
;;> \example{
;;> (do ((i 0 (+ i 1)) (sum 0 (+ sum i))) ((= i 5) sum)) ; => 10
;;> }
(begin)

;;> \binding{let-values}
;;> \macro{(let-values ((formals producer) ...) body ...)}
;;> Bind each producer's multiple results using lambda-style formals. Producers run outside the new bindings; use \ref{let*-values} if a later producer needs an earlier result.
;;>
;;> \example{
;;> (let-values (((q r) (floor/ 17 5))) (list q r)) ; => (3 2)
;;> }
(begin)

;;> \binding{let*-values}
;;> \macro{(let*-values ((formals producer) ...) body ...)}
;;> Bind multiple results sequentially. Results from one clause are visible to the producers in subsequent clauses.
;;>
;;> \example{
;;> (let*-values (((a b) (values 2 3)) ((total) (values (+ a b)))) total) ; => 5
;;> }
(begin)

;;> \binding{define-values}
;;> \macro{(define-values formals producer)}
;;> Bind the multiple results of a single expression in a definition context. Formals use \ref{lambda} syntax; a bare identifier collects all result values in a list.
;;>
;;> \example{
;;> (define-values (q r) (floor/ 17 5))
;;> (list q r) ; => (3 2)
;;> }
(begin)

;;> \binding{define-record-type}
;;> \macro{(define-record-type type (constructor field ...) predicate (field accessor [mutator]) ...)}
;;> \macro{(define-record-type type #f predicate (field accessor [mutator]) ...)}
;;> Declare a distinct record type and its predicate and field accessors. Constructor parameters name fields; omit a mutator to leave a field without a generated setter. NPL also accepts #f in place of the constructor specification.
;;>
;;> \example{
;;> (define-record-type <point> (point x y) point? (x point-x) (y point-y))
;;> (point-x (point 3 4)) ; => 3
;;> }
(begin)

;;> \binding{guard}
;;> \macro{(guard (condition clause ...) body ...)}
;;> Run the body with an exception handler. On a raise, bind the raised object and test the clauses like \ref{cond}. If no clause matches, propagate the exception to the enclosing handler.
;;>
;;> \example{
;;> (guard (problem ((eq? problem 'missing) 'fallback))
;;>   (raise 'missing)) ; => fallback
;;> }
(begin)

;;> \binding{parameterize}
;;> \macro{(parameterize ((parameter value) ...) body ...)}
;;> Temporarily rebind parameters in the dynamic extent of the body. Converters supplied to \ref{make-parameter} apply to the new values. The previous bindings are restored when the extent exits, including continuation transfers.
;;>
;;> \example{
;;> (let ((mode (make-parameter 'normal)))
;;>   (list (parameterize ((mode 'debug)) (mode)) (mode))) ; => (debug normal)
;;> }
(begin)

;;> \binding{delay}
;;> \macro{(delay expression)}
;;> Create a promise without evaluating the expression. \ref{force} evaluates it when needed and reuses the result on later forces.
;;>
;;> \example{
;;> (let* ((n 0) (p (delay (begin (set! n (+ n 1)) n))))
;;>   (let* ((first (force p)) (second (force p)))
;;>     (list first second n))) ; => (1 1 1)
;;> }
(begin)

;;> \binding{delay-force}
;;> \macro{(delay-force expression)}
;;> Create a promise whose delayed expression returns a promise. Forcing it continues into the returned promise without retaining a chain of intermediate forces, unlike wrapping a force call in \ref{delay}.
;;>
;;> \example{
;;> (force
;;>   (let loop ((n 100))
;;>     (if (= n 0) (delay 'done) (delay-force (loop (- n 1)))))) ; => done
;;> }
(begin)

;;> \binding{dynamic-wind}
;;> \procedure{(dynamic-wind before thunk after)}
;;> Call before, thunk and after, all without arguments. Return the results of thunk; also run after when a continuation leaves its dynamic extent and before when one re-enters it.
;;>
;;> \example{
;;> (let ((events '()))
;;>   (dynamic-wind (lambda () (set! events (cons 'enter events)))
;;>                 (lambda () (set! events (cons 'body events)))
;;>                 (lambda () (set! events (cons 'exit events))))
;;>   (reverse events)) ; => (enter body exit)
;;> }
(begin)

;;> \binding{raise}
;;> \procedure{(raise object)}
;;> Pass an object to the current exception handler as a non-continuable exception. Returning from the handler does not resume the expression that called raise. Use \ref{raise-continuable} when resumption is intended.
;;>
;;> \example{
;;> (guard (x ((eq? x 'bad) 'handled)) (raise 'bad)) ; => handled
;;> }
(begin)

;;> \binding{raise-continuable}
;;> \procedure{(raise-continuable object)}
;;> Call the current exception handler with the object. If the handler returns, use its results as the results of this call.
;;>
;;> \example{
;;> (with-exception-handler (lambda (x) 41)
;;>   (lambda () (+ 1 (raise-continuable 'retry)))) ; => 42
;;> }
(begin)

;;> \binding{values}
;;> \procedure{(values object ...)}
;;> Return zero, one or multiple values to the current continuation. This does not construct a list. Use \ref{call-with-values} or \ref{let-values} in a context that accepts multiple values.
;;>
;;> \example{
;;> (call-with-values (lambda () (values 'a 'b)) list) ; => (a b)
;;> }
(begin)

;;> \binding{call-with-current-continuation}
;;> \procedure{(call-with-current-continuation receiver)}
;;> Capture the current continuation and call receiver with an escape procedure. Invoking that procedure later abandons the current computation and resumes the captured continuation with the supplied values. It obeys \ref{dynamic-wind} transitions.
;;>
;;> \example{
;;> (+ 1 (call-with-current-continuation (lambda (exit) (exit 9) 0))) ; => 10
;;> }
(begin)

;;> \binding{call/cc}
;;> \procedure{(call/cc receiver)}
;;> Short name for \ref{call-with-current-continuation}. The escape procedure can return a result from a surrounding computation without executing the rest of receiver.
;;>
;;> \example{
;;> (call/cc (lambda (exit) (for-each (lambda (n) (when (> n 3) (exit n))) '(1 4 5)) #f)) ; => 4
;;> }
(begin)

;;> \binding{call-with-values}
;;> \procedure{(call-with-values producer consumer)}
;;> Call the producer with no arguments, then tail-call the consumer with its returned values as separate arguments.
;;>
;;> \example{
;;> (call-with-values (lambda () (values 3 4)) +) ; => 7
;;> }
(begin)

;;> \binding{with-exception-handler}
;;> \procedure{(with-exception-handler handler thunk)}
;;> Run thunk with handler dynamically installed. Handler accepts one raised object. Use \ref{guard} for a fallback expression or \ref{raise-continuable} when the handler may directly supply a return value.
;;>
;;> \example{
;;> (with-exception-handler (lambda (condition) 'recovered)
;;>   (lambda () (raise-continuable 'notice))) ; => recovered
;;> }
(begin)

;;> \binding{current-input-port}
;;> \procedure{(current-input-port)}
;;> Return the current default textual input port. This binding is a parameter: use \ref{parameterize} to redirect input for a dynamic extent.
;;>
;;> \example{
;;> (parameterize ((current-input-port (open-input-string "N"))) (read-char)) ; => #\N
;;> }
(begin)

;;> \binding{current-output-port}
;;> \procedure{(current-output-port)}
;;> Return the current default textual output port. Procedures such as \ref{write-string} use it when the port argument is omitted.
;;>
;;> \example{
;;> (let ((out (open-output-string)))
;;>   (parameterize ((current-output-port out)) (write-string "hello"))
;;>   (get-output-string out)) ; => "hello"
;;> }
(begin)

;;> \binding{current-error-port}
;;> \procedure{(current-error-port)}
;;> Return the current error output port. This parameter is distinct from \ref{current-output-port}; redirect it separately if you want to collect diagnostics.
;;>
;;> \example{
;;> (let ((out (open-output-string)))
;;>   (parameterize ((current-error-port out)) (write-string "oops" (current-error-port)))
;;>   (get-output-string out)) ; => "oops"
;;> }
(begin)

;;> \binding{cons}
;;> \procedure{(cons first rest)}
;;> Allocate a pair holding two values. When rest is a proper list, this adds one element to its front without copying the tail.
;;>
;;> \example{
;;> (cons 'a (list 'b 'c)) ; => (a b c)
;;> (cons 'a 'b) ; => (a . b)
;;> }
(begin)

;;> \binding{car}
;;> \procedure{(car pair)}
;;> Return the first field of a pair. The empty list is not a pair.
;;>
;;> \example{
;;> (car '(first . rest)) ; => first
;;> }
(begin)

;;> \binding{cdr}
;;> \procedure{(cdr pair)}
;;> Return the second field of a pair. For a proper nonempty list this is the remaining list; for a dotted pair it may be any object.
;;>
;;> \example{
;;> (cdr '(first . rest)) ; => rest
;;> }
(begin)

;;> \binding{eq?}
;;> \procedure{(eq? first second)}
;;> Test identity rather than recursively comparing contents. It is suitable for interned symbols and for checking whether two variables refer to the same pair. Use \ref{equal?} for structural comparisons and numeric predicates for numbers.
;;>
;;> \example{
;;> (let ((p (cons 1 2))) (list (eq? p p) (eq? p (cons 1 2)))) ; => (#t #f)
;;> }
(begin)

;;> \binding{eqv?}
;;> \procedure{(eqv? first second)}
;;> Test Scheme equivalence without recursively traversing pairs or vectors. Use \ref{equal?} for structural equality and numeric = when exactness should not distinguish numeric values.
;;>
;;> \example{
;;> (list (eqv? 'ready 'ready) (eqv? 1 1.0)) ; => (#t #f)
;;> }
(begin)

;;> \binding{apply}
;;> \procedure{(apply procedure argument ... final-list)}
;;> Call a procedure with any leading arguments followed by the members of a proper list. The last argument is spread, not passed as a single value.
;;>
;;> \example{
;;> (apply + 1 '(2 3)) ; => 6
;;> }
(begin)

;;> \binding{vector}
;;> \procedure{(vector element ...)}
;;> Construct a fresh vector with the given elements in order.
;;>
;;> \example{
;;> (vector 'a 'b) ; => #(a b)
;;> }
(begin)

;;> \binding{vector-length}
;;> \procedure{(vector-length vector)}
;;> Return the number of elements in the vector as an exact integer.
;;>
;;> \example{
;;> (vector-length #(a b c)) ; => 3
;;> }
(begin)

;;> \binding{vector-ref}
;;> \procedure{(vector-ref vector index)}
;;> Read an element at a zero-based index. An index must be smaller than the vector length.
;;>
;;> \example{
;;> (vector-ref #(a b c) 1) ; => b
;;> }
(begin)

;;> \binding{vector-set!}
;;> \procedure{(vector-set! vector index value)}
;;> Replace one element of a mutable vector at a zero-based index. Do not mutate literal vectors.
;;>
;;> \example{
;;> (let ((v (vector 'before))) (vector-set! v 0 'after) v) ; => #(after)
;;> }
(begin)

;;> \binding{open-input-string}
;;> \procedure{(open-input-string string)}
;;> Open a textual input port that reads the string's characters and then reaches EOF.
;;>
;;> \example{
;;> (read-char (open-input-string "abc")) ; => #\a
;;> }
(begin)

;;> \binding{open-output-string}
;;> \procedure{(open-output-string)}
;;> Open a textual output port backed by memory. Use \ref{get-output-string} to retrieve its contents.
;;>
;;> \example{
;;> (let ((p (open-output-string))) (write-char #\x p) (get-output-string p)) ; => "x"
;;> }
(begin)

;;> \binding{get-output-string}
;;> \procedure{(get-output-string port)}
;;> Return the text accumulated by a port created with \ref{open-output-string}.
;;>
;;> \example{
;;> (let ((p (open-output-string))) (write-string "abc" p) (get-output-string p)) ; => "abc"
;;> }
(begin)

;;> \binding{read-char}
;;> \procedure{(read-char)}
;;> \procedure{(read-char port)}
;;> Read and advance over the next character from a textual input port, or return an EOF object. If no port is supplied, use \ref{current-input-port}.
;;>
;;> \example{
;;> (eof-object? (read-char (open-input-string ""))) ; => #t
;;> }
(begin)

;;> \binding{write-char}
;;> \procedure{(write-char char)}
;;> \procedure{(write-char char port)}
;;> Write a character without quoting it. The default destination is \ref{current-output-port}.
;;>
;;> \example{
;;> (let ((p (open-output-string))) (write-char #\x p) (get-output-string p)) ; => "x"
;;> }
(begin)

;;> \binding{read-u8}
;;> \procedure{(read-u8)}
;;> \procedure{(read-u8 port)}
;;> Read and advance over one byte from a binary input port, returning an exact integer from 0 to 255 or an EOF object. With no port argument, the current input port must support binary input.
;;>
;;> \example{
;;> (read-u8 (open-input-bytevector #u8(10 20))) ; => 10
;;> }
(begin)

;;> \binding{write-u8}
;;> \procedure{(write-u8 byte)}
;;> \procedure{(write-u8 byte port)}
;;> Write an exact integer from 0 to 255 as one byte to a binary output port. Supply the port explicitly when the current output port is textual.
;;>
;;> \example{
;;> (let ((p (open-output-bytevector))) (write-u8 255 p) (get-output-bytevector p)) ; => #u8(255)
;;> }
(begin)
