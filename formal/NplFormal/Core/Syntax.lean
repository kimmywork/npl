import NplFormal.Core.TagDefs

/-!
# NPL core syntax

Cons encoding of the lowered core shared by `src/compiler/frontend/forms.scm`
and `lib/scheme/internal/evaluator-compile.scm`.

`Expr` is the lexical fragment both paths already agree on: literals,
variables, `lambda`, application, `if`, `begin`, `let`, and `set!`.
`Code` records the numeric tags of the surrounding core. `decode` rejects
every tag outside this fragment. Quote, definitions, `let*`, `letrec`,
primitives, multiple values, continuation marks, CPS, and QBE are the
later passes in `Form`, `Pipeline`, `Cps`, and `Qbe`.

A body in the implementation is a list of expressions passed through
`core-body-expression`. Here a `lambda` or `let` body is one expression;
a sequence is `begin`. The encoder writes that one expression as the
one-element body list `lower-lambda` produces for a single body form.

An integer literal in operator position has no encoding. A numeric `car`
is a tag (`eval-compile`), so `encode` returns `numericOperator`.
-/

namespace NplFormal.Core

abbrev Name := String

/-- Numeric tags of the lowered core. Values are the integers in
`forms.scm`, `control.scm`, `direct-calls.scm`, and `evaluator-compile.scm`. -/
inductive Code where
  | symbol
  | string
  | char
  | vector
  | bytevector
  | unquoteSplicing
  | boolTrue
  | boolFalse
  | unspecified
  | define
  | quote
  | keyword
  | defineFunction
  | lambda
  | ite
  | letb
  | begin
  | setb
  | directFunction
  | directLambda
  | letStar
  | letrec
  | letrecStar
  | directCall
  | continuation
  | withContinuationMark
  | tailContinuationMark
  | tailApplication
  | variadicFormals
  deriving DecidableEq, Repr

def Code.value : Code → Int
  | .symbol => TagDefs.symbol
  | .string => TagDefs.string
  | .char => TagDefs.char
  | .vector => TagDefs.vector
  | .bytevector => TagDefs.bytevector
  | .unquoteSplicing => TagDefs.unquoteSplicing
  | .boolTrue => TagDefs.boolTrue
  | .boolFalse => TagDefs.boolFalse
  | .unspecified => TagDefs.unspecified
  | .define => TagDefs.define
  | .quote => TagDefs.quote
  | .keyword => TagDefs.keyword
  | .defineFunction => TagDefs.defineFunction
  | .lambda => TagDefs.lambda
  | .ite => TagDefs.ite
  | .letb => TagDefs.letb
  | .begin => TagDefs.begin
  | .setb => TagDefs.setb
  | .directFunction => TagDefs.directFunction
  | .directLambda => TagDefs.directLambda
  | .letStar => TagDefs.letStar
  | .letrec => TagDefs.letrec
  | .letrecStar => TagDefs.letrecStar
  | .directCall => TagDefs.directCall
  | .continuation => TagDefs.continuation
  | .withContinuationMark => TagDefs.withContinuationMark
  | .tailContinuationMark => TagDefs.tailContinuationMark
  | .tailApplication => TagDefs.tailApplication
  | .variadicFormals => TagDefs.variadicFormals

def Code.ofInt? : Int → Option Code
  | 100 => some .symbol
  | 101 => some .string
  | 102 => some .char
  | 103 => some .vector
  | 104 => some .bytevector
  | 105 => some .unquoteSplicing
  | 108 => some .boolTrue
  | 109 => some .boolFalse
  | 110 => some .unspecified
  | 200 => some .define
  | 204 => some .quote
  | 205 => some .keyword
  | 211 => some .defineFunction
  | 212 => some .lambda
  | 213 => some .ite
  | 214 => some .letb
  | 216 => some .begin
  | 217 => some .setb
  | 218 => some .directFunction
  | 219 => some .directLambda
  | 220 => some .letStar
  | 221 => some .letrec
  | 222 => some .letrecStar
  | 223 => some .directCall
  | 224 => some .continuation
  | 225 => some .withContinuationMark
  | 227 => some .tailContinuationMark
  | 228 => some .tailApplication
  | 230 => some .variadicFormals
  | _ => none

theorem Code.ofInt_value (c : Code) : Code.ofInt? (Code.value c) = some c := by
  cases c <;> rfl

def Code.all : List Code := [
  .symbol, .string, .char, .vector, .bytevector, .unquoteSplicing,
  .boolTrue, .boolFalse, .unspecified, .define, .quote, .keyword,
  .defineFunction, .lambda, .ite, .letb, .begin, .setb, .directFunction,
  .directLambda, .letStar, .letrec, .letrecStar, .directCall, .continuation,
  .withContinuationMark, .tailContinuationMark, .tailApplication,
  .variadicFormals
]

theorem Code.all_complete (c : Code) : c ∈ Code.all := by
  cases c <;> decide

theorem Code.values_nodup : (Code.all.map Code.value).Nodup := by
  decide

inductive Lit where
  | bool (b : Bool)
  | unspecified
  | int (n : Int)
  deriving DecidableEq, Repr

inductive Expr where
  | lit (l : Lit)
  | var (x : Name)
  | lam (params : List Name) (body : Expr)
  | app (fn : Expr) (args : List Expr)
  | ife (test consequent alternate : Expr)
  | begin (body : List Expr)
  | letb (bindings : List (Name × Expr)) (body : Expr)
  | set (x : Name) (value : Expr)
  deriving Repr

inductive Node where
  | nil
  | num (n : Int)
  | str (s : String)
  | cons (hd tl : Node)
  deriving DecidableEq, Repr

def Node.isNum : Node → Bool
  | .num _ => true
  | _ => false

def tag (code : Int) (payload : Node) : Node :=
  .cons (.num code) payload

def encodeVar (x : Name) : Node :=
  tag (Code.value .symbol) (.str x)

def encodeNames : List Name → Node
  | [] => .nil
  | x :: xs => .cons (encodeVar x) (encodeNames xs)

def encodeLit : Lit → Node
  | .bool true => tag (Code.value .boolTrue) .nil
  | .bool false => tag (Code.value .boolFalse) .nil
  | .unspecified => tag (Code.value .unspecified) .nil
  | .int n => .num n

inductive EncodeError where
  | numericOperator
  deriving DecidableEq, Repr

inductive DecodeError where
  | empty
  | bareString
  | badSymbol
  | badLiteral
  | badFormals
  | badLambda
  | badIf
  | badLet
  | badBindings
  | badSet
  | badList
  | unsupportedTag (code : Int)
  deriving DecidableEq, Repr

mutual

def encode : Expr → Except EncodeError Node
  | .lit l => .ok (encodeLit l)
  | .var x => .ok (encodeVar x)
  | .lam ps body =>
    match encode body with
    | .error err => .error err
    | .ok b =>
      .ok (tag (Code.value .lambda)
        (.cons (encodeNames ps) (.cons (.cons b .nil) .nil)))
  | .app fn args =>
    match encode fn with
    | .error err => .error err
    | .ok f =>
      if f.isNum then
        .error .numericOperator
      else
        match encodeExprs args with
        | .error err => .error err
        | .ok spine => .ok (.cons f spine)
  | .ife t c a =>
    match encode t with
    | .error err => .error err
    | .ok tn =>
      match encode c with
      | .error err => .error err
      | .ok cn =>
        match encode a with
        | .error err => .error err
        | .ok an =>
          .ok (tag (Code.value .ite) (.cons tn (.cons cn (.cons an .nil))))
  | .begin es =>
    match encodeExprs es with
    | .error err => .error err
    | .ok spine => .ok (tag (Code.value .begin) spine)
  | .letb bs body =>
    match encodeBindings bs with
    | .error err => .error err
    | .ok bnode =>
      match encode body with
      | .error err => .error err
      | .ok bn =>
        .ok (tag (Code.value .letb)
          (.cons bnode (.cons (.cons bn .nil) .nil)))
  | .set x e =>
    match encode e with
    | .error err => .error err
    | .ok n =>
      .ok (tag (Code.value .setb) (.cons (encodeVar x) (.cons n .nil)))
termination_by e => sizeOf e

def encodeExprs : List Expr → Except EncodeError Node
  | [] => .ok .nil
  | e :: es =>
    match encode e with
    | .error err => .error err
    | .ok n =>
      match encodeExprs es with
      | .error err => .error err
      | .ok rest => .ok (.cons n rest)
termination_by es => sizeOf es

def encodeBindings : List (Name × Expr) → Except EncodeError Node
  | [] => .ok .nil
  | (x, e) :: rest =>
    match encode e with
    | .error err => .error err
    | .ok n =>
      match encodeBindings rest with
      | .error err => .error err
      | .ok r => .ok (.cons (.cons (encodeVar x) n) r)
termination_by bs => sizeOf bs

end

def decodeNames : Node → Except DecodeError (List Name)
  | .nil => .ok []
  | .cons (.cons (.num code) (.str x)) rest =>
    match Code.ofInt? code with
    | some .symbol =>
      match decodeNames rest with
      | .ok xs => .ok (x :: xs)
      | .error err => .error err
    | _ => .error .badFormals
  | _ => .error .badFormals

mutual

def decodeList : Node → Except DecodeError (List Expr)
  | .nil => .ok []
  | .cons hd tl =>
    match decode hd with
    | .error err => .error err
    | .ok e =>
      match decodeList tl with
      | .error err => .error err
      | .ok es => .ok (e :: es)
  | .num _ | .str _ => .error .badList
termination_by n => 2 * sizeOf n

def decodeBindings : Node → Except DecodeError (List (Name × Expr))
  | .nil => .ok []
  | .cons (.cons (.cons (.num code) (.str x)) init) rest =>
    match Code.ofInt? code with
    | some .symbol =>
      match decode init with
      | .error err => .error err
      | .ok e =>
        match decodeBindings rest with
        | .error err => .error err
        | .ok bs => .ok ((x, e) :: bs)
    | _ => .error .badBindings
  | _ => .error .badBindings
termination_by n => 2 * sizeOf n

def decode : Node → Except DecodeError Expr
  | .nil => .error .empty
  | .str _ => .error .bareString
  | .num n => .ok (.lit (.int n))
  | .cons hd tl => decodeCons hd tl
termination_by n => 2 * sizeOf n

def decodeCons (hd tl : Node) : Except DecodeError Expr :=
  match hd with
  | .num code => decodeTagged code tl
  | .nil => .error .empty
  | .str _ => .error .bareString
  | .cons a b =>
    match decode (.cons a b) with
    | .error err => .error err
    | .ok fn =>
      match decodeList tl with
      | .error err => .error err
      | .ok args => .ok (.app fn args)
termination_by 2 * sizeOf hd + 2 * sizeOf tl
decreasing_by
  all_goals
    cases tl <;>
      simp [Node.nil.sizeOf_spec, Node.cons.sizeOf_spec,
        Node.num.sizeOf_spec, Node.str.sizeOf_spec] <;>
      omega

def decodeTagged (code : Int) (tl : Node) : Except DecodeError Expr :=
  match Code.ofInt? code with
  | some .symbol =>
    match tl with
    | .str x => .ok (.var x)
    | _ => .error .badSymbol
  | some .boolTrue =>
    match tl with
    | .nil => .ok (.lit (.bool true))
    | _ => .error .badLiteral
  | some .boolFalse =>
    match tl with
    | .nil => .ok (.lit (.bool false))
    | _ => .error .badLiteral
  | some .unspecified =>
    match tl with
    | .nil => .ok (.lit .unspecified)
    | _ => .error .badLiteral
  | some .lambda =>
    match tl with
    | .cons params (.cons (.cons body .nil) .nil) =>
      match decodeNames params with
      | .error err => .error err
      | .ok ps =>
        match decode body with
        | .error err => .error err
        | .ok b => .ok (.lam ps b)
    | _ => .error .badLambda
  | some .ite =>
    match tl with
    | .cons t (.cons c (.cons a .nil)) =>
      match decode t with
      | .error err => .error err
      | .ok te =>
        match decode c with
        | .error err => .error err
        | .ok ce =>
          match decode a with
          | .error err => .error err
          | .ok ae => .ok (.ife te ce ae)
    | _ => .error .badIf
  | some .begin =>
    match decodeList tl with
    | .error err => .error err
    | .ok es => .ok (.begin es)
  | some .letb =>
    match tl with
    | .cons bs (.cons (.cons body .nil) .nil) =>
      match decodeBindings bs with
      | .error err => .error err
      | .ok bindings =>
        match decode body with
        | .error err => .error err
        | .ok b => .ok (.letb bindings b)
    | _ => .error .badLet
  | some .setb =>
    match tl with
    | .cons (.cons (.num nameCode) (.str x)) (.cons v .nil) =>
      match Code.ofInt? nameCode with
      | some .symbol =>
        match decode v with
        | .error err => .error err
        | .ok e => .ok (.set x e)
      | _ => .error .badSet
    | _ => .error .badSet
  | _ => .error (.unsupportedTag code)
termination_by 2 * sizeOf tl + 1

end

mutual

def exprSize : Expr → Nat
  | .lit _ | .var _ => 1
  | .lam _ b => exprSize b + 1
  | .app f args => exprSize f + exprsSize args + 1
  | .ife t c a => exprSize t + exprSize c + exprSize a + 1
  | .begin es => exprsSize es + 1
  | .letb bs b => bindingsSize bs + exprSize b + 1
  | .set _ e => exprSize e + 1

def exprsSize : List Expr → Nat
  | [] => 0
  | e :: es => exprSize e + exprsSize es + 1

def bindingsSize : List (Name × Expr) → Nat
  | [] => 0
  | (_, e) :: bs => exprSize e + bindingsSize bs + 1

end

end NplFormal.Core
