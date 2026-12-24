(comment) @comment
(block_comment) @comment
(directive) @comment
(string) @string
(character) @string.special
(boolean) @boolean
(number) @number

(list
  .
  (symbol) @keyword
  (#match? @keyword "^(define|define-library|define-syntax|define-record-type|define-values|import|export|include|include-ci|begin|cond-expand|lambda|λ|let|let\\*|letrec|letrec\\*|let-values|let\\*-values|let-syntax|letrec-syntax|syntax-rules|if|cond|case|when|unless|and|or|do|guard|set!|quote|quasiquote|unquote|unquote-splicing|parameterize|else|=>)$"))

(list
  .
  (symbol) @function)

(symbol) @variable
["(" ")" "[" "]"] @punctuation.bracket
