" tools/editor/vim/syntax/npl.vim — Syntax highlighting for NPL (R7RS Scheme)
if exists('b:current_syntax')
  finish
endif

runtime! syntax/scheme.vim
unlet! b:current_syntax

syn keyword nplKeyword define define-library define-syntax define-record-type
syn keyword nplKeyword define-values import export include include-ci begin
syn keyword nplKeyword cond-expand lambda let let* letrec letrec* let-values
syn keyword nplKeyword let*-values let-syntax letrec-syntax syntax-rules
syn keyword nplKeyword if cond case when unless and or do guard set!
syn keyword nplKeyword parameterize else

syn region nplBlockComment start="#|" end="|#" contains=nplBlockComment
syn match nplDatumComment "#;"

hi def link nplKeyword Keyword
hi def link nplBlockComment Comment
hi def link nplDatumComment Comment

let b:current_syntax = 'npl'
