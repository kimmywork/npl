import NplFormal.Core.Syntax

/-!
# Forms above the lexical core

`forms.scm` lowers these after the lexical fragment, and the evaluator
does not give them a second meaning:

* `quote` (204) freezes a datum
* `let*` (220) is `core-expand-letstar`: nested single-binding `let`s,
  ending in a `let` with no bindings around the original body
* a body with leading `define` / `define-function` (200 / 211) is
  `core-body-expression`: those bindings become one `letrec*` (222) and
  the forms after them are its body. A `define` after an expression is
  not lifted
-/

namespace NplFormal.Core

inductive Datum where
  | nil
  | int (n : Int)
  | sym (name : Name)
  | cons (car cdr : Datum)
  deriving Repr

def Datum.eq : Datum → Datum → Bool
  | .nil, .nil => true
  | .int a, .int b => a == b
  | .sym a, .sym b => a == b
  | .cons a b, .cons c d => Datum.eq a c && Datum.eq b d
  | _, _ => false
termination_by d => sizeOf d

inductive Prim where
  | add
  | sub
  | car
  | cdr
  | cons
  | null
  deriving DecidableEq, Repr, BEq

inductive Form where
  | core (e : Expr)
  | quote (d : Datum)
  | letb (bs : List (Name × Form)) (body : List Form)
  | letrec (bs : List (Name × Form)) (body : List Form)
  | letrecStar (bs : List (Name × Form)) (body : List Form)
  | defineVar (name : Name) (value : Form)
  | defineFun (name : Name) (params : List Name) (body : Expr)
  | prim (op : Prim) (args : List Form)
  | values (args : List Form)
  | callWithValues (producer consumer : Form)
  | ite (test consequent alternate : Form)
  | begin (body : List Form)
  | wcm (key value body : Form) (tail : Bool)
  | cwim (key none proc : Form)
  | markFrames
  deriving Repr

/-- `core-expand-letstar` / `core-single-let` on the lexical fragment.
An empty binding list is `(let () body)`, not the body alone. -/
def expandLetStarExpr : List (Name × Expr) → Expr → Expr
  | [], body => .letb [] body
  | (x, e) :: rest, body => .letb [(x, e)] (expandLetStarExpr rest body)

/-- The same expansion when an initializer is a form `Expr` cannot hold. -/
def expandLetStar : List (Name × Form) → List Form → Form
  | [], body => .letb [] body
  | (x, e) :: rest, body => .letb [(x, e)] [expandLetStar rest body]

def defineBinding? : Form → Option (Name × Form)
  | .defineVar x v => some (x, v)
  | .defineFun x ps body => some (x, .core (.lam ps body))
  | _ => none

/-- `core-leading-bindings` and `core-after-definitions`. -/
def splitLeading : List Form → List (Name × Form) × List Form
  | [] => ([], [])
  | f :: fs =>
    match defineBinding? f with
    | none => ([], f :: fs)
    | some b =>
      let (bs, rest) := splitLeading fs
      (b :: bs, rest)

/-- `core-body-expression`. The implementation stores the trailing forms
as the `letrec*` body list; evaluating that list is what `begin` does
for a body with no definitions. -/
def elabBody (fs : List Form) : Form :=
  let (bs, rest) := splitLeading fs
  if bs.isEmpty then .begin rest else .letrecStar bs rest

def encodeDatum : Datum → Node
  | .nil => .nil
  | .int n => .num n
  | .sym x => tag (Code.value .symbol) (.str x)
  | .cons a b => .cons (encodeDatum a) (encodeDatum b)

def joinDatum : Except DecodeError Datum → Except DecodeError Datum →
    Except DecodeError Datum
  | .ok a, .ok b => .ok (.cons a b)
  | .error e, _ => .error e
  | _, .error e => .error e

def decodeDatum : Node → Except DecodeError Datum
  | .nil => .ok .nil
  | .num n => .ok (.int n)
  | .str _ => .error .bareString
  | .cons (.num c) (.str s) =>
    if c = Code.value .symbol then .ok (.sym s) else .error .badSymbol
  | .cons hd tl => joinDatum (decodeDatum hd) (decodeDatum tl)

def encodeQuote (d : Datum) : Node :=
  tag (Code.value .quote) (.cons (encodeDatum d) .nil)

def decodeQuote : Node → Except DecodeError Form
  | .cons (.num c) payload =>
    if c = Code.value .quote then
      match payload with
      | .cons d .nil =>
        match decodeDatum d with
        | .ok v => .ok (.quote v)
        | .error e => .error e
      | _ => .error .badLiteral
    else
      .error (.unsupportedTag c)
  | _ => .error .badLiteral

def encodeExprBindings : List (Name × Expr) → Except EncodeError Node
  | [] => .ok .nil
  | (x, e) :: rest =>
    match encode e with
    | .error err => .error err
    | .ok n =>
      match encodeExprBindings rest with
      | .error err => .error err
      | .ok ns => .ok (.cons (.cons (encodeVar x) n) ns)

/-- Tag 220 uses the same spine as `let`: bindings, then a one-element
body list. -/
def encodeLetStar (bs : List (Name × Expr)) (body : Expr) :
    Except EncodeError Node :=
  match encodeExprBindings bs with
  | .error err => .error err
  | .ok bsn =>
    match encode body with
    | .error err => .error err
    | .ok bn =>
      .ok (tag (Code.value .letStar) (.cons bsn (.cons (.cons bn .nil) .nil)))

theorem expand_letstar_shape :
    expandLetStarExpr [("x", .lit (.int 1)), ("y", .var "x")] (.var "y")
      = .letb [("x", .lit (.int 1))]
          (.letb [("y", .var "x")] (.letb [] (.var "y"))) := rfl

theorem internal_define_is_letrec_star :
    elabBody
        [.defineVar "x" (.core (.lit (.int 1))), .core (.var "x")]
      = .letrecStar [("x", .core (.lit (.int 1)))] [.core (.var "x")] := rfl

theorem define_after_expression_stays :
    elabBody
        [.core (.lit (.int 1)), .defineVar "x" (.core (.lit (.int 2)))]
      = .begin
          [.core (.lit (.int 1)), .defineVar "x" (.core (.lit (.int 2)))] :=
      rfl

theorem encodeDatum_ne_str (d : Datum) (s : String) : encodeDatum d ≠ .str s := by
  cases d <;> simp [encodeDatum, tag]

theorem decode_cons_join (hd tl : Node) (h : ∀ s, tl ≠ .str s) :
    decodeDatum (.cons hd tl) = joinDatum (decodeDatum hd) (decodeDatum tl) := by
  cases tl with
  | str s => exact absurd rfl (h s)
  | nil => cases hd <;> rfl
  | num _ => cases hd <;> rfl
  | cons _ _ => cases hd <;> rfl

theorem datum_round : (d : Datum) → decodeDatum (encodeDatum d) = .ok d
  | .nil => rfl
  | .int _ => rfl
  | .sym _ => by simp [encodeDatum, decodeDatum, tag, Code.value]
  | .cons a b => by
    have iha := datum_round a
    have ihb := datum_round b
    rw [encodeDatum, decode_cons_join (encodeDatum a) (encodeDatum b) (encodeDatum_ne_str b)]
    rw [iha, ihb]
    rfl

theorem quote_round (d : Datum) : decodeQuote (encodeQuote d) = .ok (.quote d) := by
  simp [encodeQuote, decodeQuote, tag, Code.value, datum_round d]

theorem empty_letstar_uses_tag_220 :
    encodeLetStar [] (.lit (.int 1))
      = .ok (tag (Code.value .letStar)
          (.cons .nil (.cons (.cons (.num 1) .nil) .nil))) := by
  simp [encodeLetStar, encodeExprBindings, encode, encodeLit, Code.value, tag]

end NplFormal.Core
