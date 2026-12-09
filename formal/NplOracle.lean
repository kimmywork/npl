import NplFormal.Core.Pipeline
import NplFormal.Core.Hygiene

/-!
# `npl-oracle`: Executable Lean 4 semantic oracle for differential testing

Reads one Scheme core expression per line from stdin, evaluates it using the
formal model (`NplFormal.Core.Pipeline` + `NplFormal.Core.Hygiene`), and
prints one normalized outcome line per input:
  - `int:<n>`
  - `bool:true` / `bool:false`
  - `unspecified`
  - `datum:nil` / `datum:sym:<name>` / `datum:pair`
  - `proc`
  - `values:<k>` (for multi-value top-level results)
  - `err:<kind>`
-/

open NplFormal.Core

namespace NplOracle

inductive SExp where
  | int (n : Int)
  | bool (b : Bool)
  | sym (s : String)
  | list (items : List SExp)
  deriving Repr

inductive Tok where
  | lparen
  | rparen
  | quote
  | atom (s : String)
  deriving Repr

def isDelim (c : Char) : Bool :=
  c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '(' || c == ')' || c == '\'' || c == ';'

partial def tokenizeChars : List Char → List Tok
  | [] => []
  | c :: cs =>
    if c == ' ' || c == '\t' || c == '\r' || c == '\n' then
      tokenizeChars cs
    else if c == ';' then
      []
    else if c == '(' then
      .lparen :: tokenizeChars cs
    else if c == ')' then
      .rparen :: tokenizeChars cs
    else if c == '\'' then
      .quote :: tokenizeChars cs
    else
      let rec takeAtom (acc : List Char) : List Char → List Char × List Char
        | [] => (acc.reverse, [])
        | x :: xs => if isDelim x then (acc.reverse, x :: xs) else takeAtom (x :: acc) xs
      let (word, rest) := takeAtom [c] cs
      .atom (String.ofList word) :: tokenizeChars rest

def parseAtom (s : String) : SExp :=
  if s == "#t" || s == "#true" then .bool true
  else if s == "#f" || s == "#false" then .bool false
  else
    match s.toInt? with
    | some n => .int n
    | none => .sym s

mutual
partial def parseOne : List Tok → Except String (SExp × List Tok)
  | [] => .error "eof"
  | .rparen :: _ => .error "unexpected-rparen"
  | .atom s :: rest => .ok (parseAtom s, rest)
  | .quote :: rest => do
    let (inner, rest') ← parseOne rest
    .ok (.list [.sym "quote", inner], rest')
  | .lparen :: rest => do
    let (items, rest') ← parseList [] rest
    .ok (.list items, rest')

partial def parseList (acc : List SExp) : List Tok → Except String (List SExp × List Tok)
  | [] => .error "unclosed-list"
  | .rparen :: rest => .ok (acc.reverse, rest)
  | toks => do
    let (item, rest) ← parseOne toks
    parseList (item :: acc) rest
end

def parseSExp (line : String) : Except String SExp := do
  let toks := tokenizeChars line.toList
  let (sexp, rest) ← parseOne toks
  if rest.isEmpty then .ok sexp else .error "trailing-tokens"

def sexpToDatum : SExp → Except String Datum
  | .int n => .ok (.int n)
  | .sym s => .ok (.sym s)
  | .bool _ => .error "unsupported-datum-bool"
  | .list [] => .ok .nil
  | .list (x :: xs) => do
    let dx ← sexpToDatum x
    let dxs ← sexpToDatum (.list xs)
    .ok (.cons dx dxs)

def sexpToSyn : SExp → Syn
  | .int n => .int n
  | .bool b => .bool b
  | .sym s => .id { name := s, mark := 0, source := 0 }
  | .list [] => .nil
  | .list (x :: xs) => .cons (sexpToSyn x) (sexpToSyn (.list xs))

def parseClause : SExp → List Ident → Except String Clause
  | .list [.list (_ :: patTail), tmpl], lits =>
    .ok { literals := lits, pat := sexpToSyn (.list patTail), template := sexpToSyn tmpl }
  | _, _ => .error "bad-syntax-clause"

def parseSyntaxRules : SExp → Except String (List Clause)
  | .list (.sym "syntax-rules" :: .list litSexps :: clauseSexps) => do
    let lits ← litSexps.mapM fun
      | .sym s => .ok ({ name := s, mark := 0, source := 0 } : Ident)
      | _ => .error "bad-literal"
    clauseSexps.mapM (parseClause · lits)
  | _ => .error "bad-syntax-rules"

def primOfName : String → Option Prim
  | "+" => some .add
  | "-" => some .sub
  | "car" => some .car
  | "cdr" => some .cdr
  | "cons" => some .cons
  | "null?" => some .null
  | _ => none

mutual
partial def sexpToExpr : SExp → Except String Expr
  | .int n => .ok (.lit (.int n))
  | .bool b => .ok (.lit (.bool b))
  | .sym s => .ok (.var s)
  | .list [.sym "if", t, c, a] => do
    .ok (.ife (← sexpToExpr t) (← sexpToExpr c) (← sexpToExpr a))
  | .list (.sym "begin" :: es) => do
    .ok (.begin (← es.mapM sexpToExpr))
  | .list [.sym "set!", .sym x, e] => do
    .ok (.set x (← sexpToExpr e))
  | .list (.sym "lambda" :: .list ps :: body) => do
    let params ← ps.mapM fun | .sym s => .ok s | _ => .error "bad-param"
    let bExprs ← body.mapM sexpToExpr
    let b := match bExprs with | [e] => e | es => .begin es
    .ok (.lam params b)
  | .list (.sym "let" :: .list bs :: body) => do
    let binds ← bs.mapM fun
      | .list [.sym x, e] => do .ok (x, ← sexpToExpr e)
      | _ => .error "bad-let-binding"
    let bExprs ← body.mapM sexpToExpr
    let b := match bExprs with | [e] => e | es => .begin es
    .ok (.letb binds b)
  | .list (fn :: args) => do
    .ok (.app (← sexpToExpr fn) (← args.mapM sexpToExpr))
  | .list [] => .error "empty-application"

partial def lowerAppForm (bound : List Name) (fn : SExp) (args : List SExp) : Except String Form := do
  let fnForm ← sexpToForm false bound fn
  let argForms ← args.mapM (sexpToForm false bound)
  let fnName := "__app_fn"
  let argBinds := argForms.zipIdx.map fun (f, i) => ("__app_arg_" ++ toString i, f)
  let argVars := argBinds.map fun (n, _) => Expr.var n
  .ok (.letb ((fnName, fnForm) :: argBinds) [.core (.app (.var fnName) argVars)])

partial def sexpToForm (tail : Bool) (bound : List Name) : SExp → Except String Form
  | .int n => .ok (.core (.lit (.int n)))
  | .bool b => .ok (.core (.lit (.bool b)))
  | .sym s => .ok (.core (.var s))
  | .list [.sym "quote", d] => do .ok (.quote (← sexpToDatum d))
  | .list [.sym "if", t, c, a] => do
    .ok (.ite (← sexpToForm false bound t) (← sexpToForm tail bound c) (← sexpToForm tail bound a))
  | .list (.sym "begin" :: es) => do
    .ok (.begin (← formsSeq tail bound es))
  | .list [.sym "set!", .sym x, e] => do
    .ok (.core (.set x (← sexpToExpr e)))
  | .list (.sym "values" :: args) => do
    .ok (.values (← args.mapM (sexpToForm false bound)))
  | .list [.sym "call-with-values", prod, cons] => do
    let prodForm ← match prod with
      | .list [.sym "lambda", .list [], body] => sexpToForm false bound body
      | _ => lowerAppForm bound prod []
    .ok (.callWithValues prodForm (← sexpToForm false bound cons))
  | .list [.sym "with-continuation-mark", k, v, b] => do
    .ok (.wcm (← sexpToForm false bound k) (← sexpToForm false bound v) (← sexpToForm tail bound b) tail)
  | .list [.sym "call-with-immediate-continuation-mark", k, proc, defVal] => do
    .ok (.cwim (← sexpToForm false bound k) (← sexpToForm false bound defVal) (← sexpToForm false bound proc))
  | .list [.sym "current-mark-depth"] => .ok .markFrames
  | .list (.sym "let" :: .list bs :: body) => do
    let binds ← bs.mapM (parseFormBind bound)
    let bound' := binds.map Prod.fst ++ bound
    .ok (.letb binds (← formsSeq tail bound' body))
  | .list (.sym "let*" :: .list bs :: body) => do
    let (binds, bound') ← bs.foldlM (fun (acc, env) b => do
      let (x, f) ← parseFormBind env b
      .ok (acc ++ [(x, f)], x :: env)) ([], bound)
    .ok (expandLetStar binds (← formsSeq tail bound' body))
  | .list (.sym "letrec" :: .list bs :: body) => do
    let names ← bs.mapM fun | .list [.sym x, _] => .ok x | _ => .error "bad-binding"
    let bound' := names ++ bound
    let binds ← bs.mapM (parseFormBind bound')
    .ok (.letrec binds (← formsSeq tail bound' body))
  | .list (.sym "letrec*" :: .list bs :: body) => do
    let names ← bs.mapM fun | .list [.sym x, _] => .ok x | _ => .error "bad-binding"
    let bound' := names ++ bound
    let binds ← bs.mapM (parseFormBind bound')
    .ok (.letrecStar binds (← formsSeq tail bound' body))
  | .list (.sym "let-syntax" :: .list mbs :: body) => do
    let macs ← mbs.foldlM (fun acc mb =>
      match mb with
      | .list [.sym name, rules] => do
        let clauses ← parseSyntaxRules rules
        .ok (.bind name 0 (.rules clauses [] acc) :: acc)
      | _ => .error "bad-let-syntax") basicMacros
    let bodySyn := match body with
      | [single] => sexpToSyn single
      | many => .cons (.id { name := "begin", mark := 0, source := 0 }) (sexpToSyn (.list many))
    match expand 60 startGen [] macs bodySyn with
    | .ok (_, form) => .ok form
    | .error e => .error ("expand:" ++ e)
  | .list (.sym "lambda" :: .list ps :: body) => do
    let params ← ps.mapM fun | .sym s => .ok s | _ => .error "bad-param"
    let bExprs ← body.mapM sexpToExpr
    let b := match bExprs with | [e] => e | es => .begin es
    .ok (.core (.lam params b))
  | .list (.sym fn :: args) => do
    if !bound.contains fn then
      match primOfName fn with
      | some op => .ok (.prim op (← args.mapM (sexpToForm false bound)))
      | none => lowerAppForm bound (.sym fn) args
    else
      lowerAppForm bound (.sym fn) args
  | .list (fn :: args) =>
    lowerAppForm bound fn args
  | .list [] => .error "empty-form"

partial def parseFormBind (bound : List Name) : SExp → Except String (Name × Form)
  | .list [.sym x, e] => do .ok (x, ← sexpToForm false bound e)
  | _ => .error "bad-binding"

partial def formsSeq (tail : Bool) (bound : List Name) : List SExp → Except String (List Form)
  | [] => .ok []
  | [e] => do .ok [← sexpToForm tail bound e]
  | e :: es => do
    let f ← sexpToForm false bound e
    let fs ← formsSeq tail bound es
    .ok (f :: fs)
end

def initStore : List V :=
  [.prim .add, .prim .sub, .prim .car, .prim .cdr, .prim .cons, .prim .null]

def initEnv : Env :=
  [("+", 0), ("-", 1), ("car", 2), ("cdr", 3), ("cons", 4), ("null?", 5)]

def formatDatum : Datum → String
  | .nil => "nil"
  | .int n => "int:" ++ toString n
  | .sym s => "sym:" ++ s
  | .cons a b => "(" ++ formatDatum a ++ " . " ++ formatDatum b ++ ")"

def formatV : V → String
  | .base (.int n) => "int:" ++ toString n
  | .base (.bool true) => "bool:true"
  | .base (.bool false) => "bool:false"
  | .base .unspecified => "unspecified"
  | .base (.clos _ _ _) => "proc"
  | .prim _ => "proc"
  | .datum (.int n) => "int:" ++ toString n
  | .datum d => "datum:" ++ formatDatum d

def formatError : Error → String
  | .fuel => "err:fuel"
  | .unbound _ => "err:unbound"
  | .arity _ _ => "err:arity"
  | .notProcedure => "err:not-procedure"
  | .dangling => "err:dangling"
  | .values n => "err:values:" ++ toString n
  | .type => "err:type"
  | .definition => "err:definition"

def evalLine (line : String) : String :=
  match parseSExp line with
  | .error e => "err:parse:" ++ e
  | .ok sexp =>
    match sexpToForm true [] sexp with
    | .error e => "err:lower:" ++ e
    | .ok form =>
      match evalF 256 initStore initEnv [] [] form with
      | .error err => formatError err
      | .ok ([v], _, _) => formatV v
      | .ok (vs, _, _) =>
        "values:" ++ String.intercalate "," (vs.map formatV)

end NplOracle

def trimLine (s : String) : String :=
  let cs := s.toList.dropWhile (fun c => c == ' ' || c == '\t' || c == '\r' || c == '\n')
  let cs' := cs.reverse.dropWhile (fun c => c == ' ' || c == '\t' || c == '\r' || c == '\n')
  String.ofList cs'.reverse

def main : IO Unit := do
  let stdin ← IO.getStdin
  let stdout ← IO.getStdout
  let mut line ← stdin.getLine
  while !line.isEmpty do
    let trimmed := trimLine line
    if !trimmed.isEmpty && !trimmed.startsWith ";" then
      stdout.putStrLn (NplOracle.evalLine trimmed)
    line ← stdin.getLine
  stdout.flush
