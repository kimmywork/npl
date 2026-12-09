import NplFormal.Core.Syntax

/-!
# NPL core evaluation

Big-step semantics for the fragment in `NplFormal.Core.Syntax`.
The rules follow `lib/scheme/internal/evaluator-compile.scm`:

* only `#f` is false; unspecified selects the consequent
* `let` evaluates every initializer in the outer environment
* `begin` returns its last expression, or unspecified when empty
* `set!` writes the existing cell and yields unspecified
* a `lambda` captures the locations of its lexical environment, so a
  later `set!` of a captured variable is visible to the closure

Fuel bounds recursion. A result at fuel `n` is the same result the
implementation returns; running out of fuel is `.fuel`, not a value.
There is no global environment in this fragment: a missing name is `.unbound`.
-/

namespace NplFormal.Core

inductive Error where
  | fuel
  | unbound (name : Name)
  | arity (expected got : Nat)
  | notProcedure
  | dangling
  /-- Multiple values reached a single-value context. `got` is the count. -/
  | values (got : Nat)
  /-- A primitive received a value outside its domain. -/
  | type
  /-- `define` in expression position. Only a program or `elabBody` may bind. -/
  | definition
  deriving DecidableEq, Repr

abbrev Loc := Nat
abbrev Env := List (Name × Loc)

inductive Val where
  | bool (b : Bool)
  | unspecified
  | int (n : Int)
  | clos (params : List Name) (body : Expr) (env : Env)
  deriving Repr

abbrev Store := List Val

def Val.ofLit : Lit → Val
  | .bool b => .bool b
  | .unspecified => .unspecified
  | .int n => .int n

/-- Scheme falsehood: only `#f`. Unspecified is not false. -/
def Val.isFalse : Val → Bool
  | .bool false => true
  | _ => false

def lookup : Env → Name → Option Loc
  | [], _ => none
  | (y, loc) :: ρ, x =>
    if x == y then some loc else lookup ρ x

def Store.set? : Store → Nat → Val → Option Store
  | [], _, _ => none
  | _ :: xs, 0, v => some (v :: xs)
  | x :: xs, i + 1, v =>
    match Store.set? xs i v with
    | none => none
    | some ys => some (x :: ys)

def bind : List Name → List Val → Store → Except Error (Store × Env)
  | [], [], σ => .ok (σ, [])
  | p :: ps, v :: vs, σ =>
    match bind ps vs (σ ++ [v]) with
    | .error err => .error err
    | .ok (σ', rest) => .ok (σ', (p, σ.length) :: rest)
  | ps, vs, _ => .error (.arity ps.length vs.length)

def allocBindings (σ : Store) : List (Name × Val) → Store × Env
  | [] => (σ, [])
  | (x, v) :: rest =>
    let loc := σ.length
    let (σ', ext) := allocBindings (σ ++ [v]) rest
    (σ', (x, loc) :: ext)

mutual

def eval : Nat → Store → Env → Expr → Except Error (Val × Store)
  | 0, _, _, _ => .error .fuel
  | fuel + 1, σ, ρ, e =>
    match e with
    | .lit l => .ok (.ofLit l, σ)
    | .var x =>
      match lookup ρ x with
      | none => .error (.unbound x)
      | some loc =>
        match σ[loc]? with
        | none => .error .dangling
        | some v => .ok (v, σ)
    | .lam params body => .ok (.clos params body ρ, σ)
    | .app fn args =>
      match eval fuel σ ρ fn with
      | .error err => .error err
      | .ok (fv, σ1) =>
        match evalArgs fuel σ1 ρ args with
        | .error err => .error err
        | .ok (vs, σ2) =>
          match fv with
          | .clos params body ρ' =>
            if params.length = vs.length then
              match bind params vs σ2 with
              | .error err => .error err
              | .ok (σ3, ext) => eval fuel σ3 (ext ++ ρ') body
            else
              .error (.arity params.length vs.length)
          | _ => .error .notProcedure
    | .ife test consequent alternate =>
      match eval fuel σ ρ test with
      | .error err => .error err
      | .ok (vt, σt) =>
        if vt.isFalse then
          eval fuel σt ρ alternate
        else
          eval fuel σt ρ consequent
    | .begin es => evalSeq fuel σ ρ es
    | .letb bs body =>
      match evalInits fuel σ ρ bs with
      | .error err => .error err
      | .ok (vs, σ1) =>
        let (σ2, ext) := allocBindings σ1 vs
        eval fuel σ2 (ext ++ ρ) body
    | .set x value =>
      match lookup ρ x with
      | none => .error (.unbound x)
      | some loc =>
        match eval fuel σ ρ value with
        | .error err => .error err
        | .ok (v, σ1) =>
          match Store.set? σ1 loc v with
          | none => .error .dangling
          | some σ2 => .ok (.unspecified, σ2)
termination_by fuel _ _ e => (fuel, sizeOf e)

def evalArgs : Nat → Store → Env → List Expr → Except Error (List Val × Store)
  | _, σ, _, [] => .ok ([], σ)
  | fuel, σ, ρ, e :: es =>
    match eval fuel σ ρ e with
    | .error err => .error err
    | .ok (v, σ1) =>
      match evalArgs fuel σ1 ρ es with
      | .error err => .error err
      | .ok (vs, σ2) => .ok (v :: vs, σ2)
termination_by fuel _ _ es => (fuel, sizeOf es)

def evalSeq : Nat → Store → Env → List Expr → Except Error (Val × Store)
  | _, σ, _, [] => .ok (.unspecified, σ)
  | fuel, σ, ρ, e :: es =>
    if es.isEmpty then
      eval fuel σ ρ e
    else
      match eval fuel σ ρ e with
      | .error err => .error err
      | .ok (_, σ1) => evalSeq fuel σ1 ρ es
termination_by fuel _ _ es => (fuel, sizeOf es)

def evalInits : Nat → Store → Env → List (Name × Expr) →
    Except Error (List (Name × Val) × Store)
  | _, σ, _, [] => .ok ([], σ)
  | fuel, σ, ρ, (x, e) :: rest =>
    match eval fuel σ ρ e with
    | .error err => .error err
    | .ok (v, σ1) =>
      match evalInits fuel σ1 ρ rest with
      | .error err => .error err
      | .ok (vs, σ2) => .ok ((x, v) :: vs, σ2)
termination_by fuel _ _ bs => (fuel, sizeOf bs)

end

theorem unspecified_not_false : Val.unspecified.isFalse = false := rfl

theorem eval_fuel_zero (σ : Store) (ρ : Env) (e : Expr) :
    eval 0 σ ρ e = .error .fuel := by
  simp [eval]

theorem eval_if_consequent
    {fuel : Nat} {σ σt σ' : Store} {ρ : Env}
    {test consequent alternate : Expr} {vt v : Val}
    (ht : eval fuel σ ρ test = .ok (vt, σt))
    (hnf : vt.isFalse = false)
    (hc : eval fuel σt ρ consequent = .ok (v, σ')) :
    eval (fuel + 1) σ ρ (.ife test consequent alternate) = .ok (v, σ') := by
  simp [eval, ht, hnf, hc]

theorem eval_if_alternate
    {fuel : Nat} {σ σt σ' : Store} {ρ : Env}
    {test consequent alternate : Expr} {v : Val}
    (ht : eval fuel σ ρ test = .ok (.bool false, σt))
    (ha : eval fuel σt ρ alternate = .ok (v, σ')) :
    eval (fuel + 1) σ ρ (.ife test consequent alternate) = .ok (v, σ') := by
  simp [eval, ht, ha, Val.isFalse]

theorem eval_begin_empty (fuel : Nat) (σ : Store) (ρ : Env) :
    eval (fuel + 1) σ ρ (.begin []) = .ok (.unspecified, σ) := by
  simp [eval, evalSeq]

theorem eval_let
    {fuel : Nat} {σ σ1 σ2 σ' : Store} {ρ ext : Env}
    {bs : List (Name × Expr)} {vs : List (Name × Val)} {body : Expr} {v : Val}
    (hinits : evalInits fuel σ ρ bs = .ok (vs, σ1))
    (halloc : allocBindings σ1 vs = (σ2, ext))
    (hbody : eval fuel σ2 (ext ++ ρ) body = .ok (v, σ')) :
    eval (fuel + 1) σ ρ (.letb bs body) = .ok (v, σ') := by
  simp [eval, hinits, halloc, hbody]

/-!
Closed checks. Each expected value is the reading of the evaluator rule,
so a swapped branch or a sequential `let` fails the build.

`Expr` nests lists, so it has no derived `DecidableEq`. Equality of these
results is the Boolean comparator below.
-/

mutual

def Expr.beq : Expr → Expr → Bool
  | .lit a, .lit b => decide (a = b)
  | .var a, .var b => decide (a = b)
  | .lam ps a, .lam qs b => decide (ps = qs) && Expr.beq a b
  | .app f args, .app g brgs => Expr.beq f g && exprsBeq args brgs
  | .ife a b c, .ife d e f => Expr.beq a d && Expr.beq b e && Expr.beq c f
  | .begin a, .begin b => exprsBeq a b
  | .letb a e, .letb b f => Expr.beq e f && bindingsBeq a b
  | .set x a, .set y b => decide (x = y) && Expr.beq a b
  | _, _ => false
termination_by a => sizeOf a

def exprsBeq : List Expr → List Expr → Bool
  | [], [] => true
  | a :: as, b :: bs => Expr.beq a b && exprsBeq as bs
  | _, _ => false
termination_by as => sizeOf as

def bindingsBeq : List (Name × Expr) → List (Name × Expr) → Bool
  | [], [] => true
  | (x, a) :: as, (y, b) :: bs => decide (x = y) && Expr.beq a b && bindingsBeq as bs
  | _, _ => false
termination_by as => sizeOf as

end

instance : BEq Expr := ⟨Expr.beq⟩

instance : BEq Error where
  beq
    | .fuel, .fuel => true
    | .unbound a, .unbound b => a == b
    | .arity a b, .arity c d => a == c && b == d
    | .notProcedure, .notProcedure => true
    | .dangling, .dangling => true
    | .values a, .values b => a == b
    | .type, .type => true
    | .definition, .definition => true
    | _, _ => false

def Val.beq : Val → Val → Bool
  | .bool a, .bool b => a == b
  | .unspecified, .unspecified => true
  | .int a, .int b => a == b
  | .clos ps a ρ, .clos qs b τ => ps == qs && a == b && ρ == τ
  | _, _ => false

instance : BEq Val := ⟨Val.beq⟩

instance : BEq (Except Error (Val × Store)) where
  beq
    | .ok a, .ok b => a == b
    | .error a, .error b => a == b
    | _, _ => false

def exFuel : Nat := 16

theorem if_false_skips_assignment :
    (eval exFuel [] []
      (.letb [("x", .lit (.int 1))]
        (.begin [
          .ife (.lit (.bool false))
            (.set "x" (.lit (.int 2)))
            (.lit .unspecified),
          .var "x"])) ==
      .ok (.int 1, [.int 1])) = true := by
  native_decide

theorem if_true_assigns :
    (eval exFuel [] []
      (.letb [("x", .lit (.int 1))]
        (.begin [
          .ife (.lit (.bool true))
            (.set "x" (.lit (.int 2)))
            (.lit .unspecified),
          .var "x"])) ==
      .ok (.int 2, [.int 2])) = true := by
  native_decide

theorem unspecified_selects_consequent :
    (eval exFuel [] []
      (.ife (.lit .unspecified) (.lit (.int 1)) (.lit (.int 2))) ==
      .ok (.int 1, [])) = true := by
  native_decide

theorem let_is_parallel :
    (eval exFuel [] []
      (.letb [("x", .lit (.int 0))]
        (.letb [("x", .lit (.int 1)), ("y", .var "x")]
          (.var "y"))) ==
      .ok (.int 0, [.int 0, .int 1, .int 0])) = true := by
  native_decide

theorem let_does_not_see_sibling :
    (eval exFuel [] []
      (.letb [("x", .lit (.int 1)), ("y", .var "x")] (.var "y")) ==
      .error (.unbound "x")) = true := by
  native_decide

theorem set_is_lexical :
    (eval exFuel [] []
      (.letb [("x", .lit (.int 1))]
        (.begin [
          .letb [("x", .lit (.int 2))] (.set "x" (.lit (.int 3))),
          .var "x"])) ==
      .ok (.int 1, [.int 1, .int 3])) = true := by
  native_decide

theorem set_yields_unspecified :
    (eval exFuel [] []
      (.letb [("x", .lit (.int 1))] (.set "x" (.lit (.int 4)))) ==
      .ok (.unspecified, [.int 4])) = true := by
  native_decide

theorem closure_sees_assignment :
    (eval exFuel [] []
      (.letb [("x", .lit (.int 1))]
        (.letb [("f", .lam [] (.var "x"))]
          (.begin [
            .set "x" (.lit (.int 5)),
            .app (.var "f") []]))) ==
      .ok (.int 5, [.int 5, .clos [] (.var "x") [("x", 0)]])) = true := by
  native_decide

theorem identity_application :
    (eval exFuel [] [] (.app (.lam ["x"] (.var "x")) [.lit (.int 7)]) ==
      .ok (.int 7, [.int 7])) = true := by
  native_decide

theorem arity_mismatch :
    (eval exFuel [] [] (.app (.lam ["x"] (.var "x")) []) ==
      .error (.arity 1 0)) = true := by
  native_decide

theorem integer_operator_is_not_procedure :
    (eval exFuel [] [] (.app (.lit (.int 1)) []) == .error .notProcedure) = true := by
  native_decide

theorem empty_begin_is_unspecified :
    (eval exFuel [] [] (.begin []) == .ok (.unspecified, [])) = true := by
  native_decide

end NplFormal.Core
