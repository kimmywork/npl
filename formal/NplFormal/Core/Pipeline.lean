import NplFormal.Core.Eval
import NplFormal.Core.Form

/-!
# Evaluation of the forms above `Expr`

Rules taken from `evaluator-compile.scm` and `forms.scm`:

* `quote` is `eval-literal`: a frozen datum, not a store cell
* `let` evaluates every initializer in the outer environment
* `let*` is not interpreted; `expandLetStar` is `core-expand-letstar`
* `letrec` runs every initializer before assigning any;
  `letrec*` assigns each before the next initializer.
  One binding agrees, including when the initializer reads its own cell
* `define` in expression position is an error. A leading run of
  definitions is `elabBody` / `core-body-expression` (`letrec*`)
* primitive arguments and `if` tests are single-value contexts; non-final
  `begin` expressions accept and discard any number of values (R7RS §4.2.3).
  `with-continuation-mark` passes the body's values through (`call-with-values`
  around tag 225)
* tag 225 pushes a fresh mark frame; tag 227 adds to the current frame
* a top-level `define` extends one global environment. A closure keeps
  its lexical bindings and resolves other names in that environment
  when it is called, so a later definition is visible
-/

namespace NplFormal.Core

inductive V where
  | base (v : Val)
  | datum (d : Datum)
  | prim (op : Prim)
  deriving Repr

abbrev Marks := List (List (V × V))

def V.eq : V → V → Bool
  | .base (.int a), .datum (.int b) => a == b
  | .datum (.int a), .base (.int b) => a == b
  | .base a, .base b => a == b
  | .datum a, .datum b => Datum.eq a b
  | .prim a, .prim b => a == b
  | _, _ => false

def V.isFalse : V → Bool
  | .base v => v.isFalse
  | _ => false

def asInt : V → Option Int
  | .base (.int n) => some n
  | .datum (.int n) => some n
  | _ => none

def one : List V → Except Error V
  | [v] => .ok v
  | vs => .error (.values vs.length)

def setV? : List V → Nat → V → Option (List V)
  | [], _, _ => none
  | _ :: xs, 0, v => some (v :: xs)
  | x :: xs, i + 1, v =>
    match setV? xs i v with
    | none => none
    | some ys => some (x :: ys)

def allocV (σ : List V) : List (Name × V) → List V × Env
  | [] => (σ, [])
  | (x, v) :: rest =>
    let loc := σ.length
    let (σ', ext) := allocV (σ ++ [v]) rest
    (σ', (x, loc) :: ext)

def allocUnspec (σ : List V) : List Name → List V × List Loc × Env
  | [] => (σ, [], [])
  | x :: xs =>
    let loc := σ.length
    let (σ', locs, ρ') := allocUnspec (σ ++ [.base .unspecified]) xs
    (σ', loc :: locs, (x, loc) :: ρ')

def writeAll : List V → List Loc → List V → Except Error (List V)
  | σ, [], [] => .ok σ
  | σ, loc :: locs, v :: vs =>
    match setV? σ loc v with
    | none => .error .dangling
    | some σ' => writeAll σ' locs vs
  | _, _, _ => .error .dangling

def bindV : List Name → List V → List V → Except Error (List V × Env)
  | [], [], σ => .ok (σ, [])
  | p :: ps, v :: vs, σ =>
    match bindV ps vs (σ ++ [v]) with
    | .error err => .error err
    | .ok (σ', rest) => .ok (σ', (p, σ.length) :: rest)
  | ps, vs, _ => .error (.arity ps.length vs.length)

def asDatum : V → Option Datum
  | .datum d => some d
  | .base (.int n) => some (.int n)
  | _ => none

def applyPrim : Prim → List V → Except Error V
  | .add, [a, b] =>
    match asInt a, asInt b with
    | some x, some y => .ok (.base (.int (x + y)))
    | _, _ => .error .type
  | .add, vs => .error (.arity 2 vs.length)
  | .sub, [a, b] =>
    match asInt a, asInt b with
    | some x, some y => .ok (.base (.int (x - y)))
    | _, _ => .error .type
  | .sub, vs => .error (.arity 2 vs.length)
  | .car, [.datum (.cons a _)] => .ok (.datum a)
  | .car, [_] => .error .type
  | .car, vs => .error (.arity 1 vs.length)
  | .cdr, [.datum (.cons _ d)] => .ok (.datum d)
  | .cdr, [_] => .error .type
  | .cdr, vs => .error (.arity 1 vs.length)
  | .cons, [a, b] =>
    match asDatum a, asDatum b with
    | some da, some db => .ok (.datum (.cons da db))
    | _, _ => .error .type
  | .cons, vs => .error (.arity 2 vs.length)
  | .null, [.datum .nil] => .ok (.base (.bool true))
  | .null, [.datum _] => .ok (.base (.bool false))
  | .null, [_] => .error .type
  | .null, vs => .error (.arity 1 vs.length)

def findIn (k : V) : List (V × V) → Option V
  | [] => none
  | (k', v) :: rest => if V.eq k' k then some v else findIn k rest

def findMark : Marks → V → Option V
  | [], _ => none
  | frame :: rest, k =>
    match findIn k frame with
    | some v => some v
    | none => findMark rest k

/-- Tag 227. An empty stack still has the frame the runtime reuses. -/
def addMark (μ : Marks) (k v : V) : Marks :=
  match μ with
  | [] => [[(k, v)]]
  | frame :: rest => ((k, v) :: frame) :: rest

def resolve (lexical global : Env) (x : Name) : Option Loc :=
  match lookup lexical x with
  | some loc => some loc
  | none => lookup global x

mutual

def evalF : Nat → List V → Env → Env → Marks → Form →
    Except Error (List V × List V × Marks)
  | 0, _, _, _, _, _ => .error .fuel
  | fuel + 1, σ, ρ, γ, μ, form =>
    match form with
    | .core e =>
      match evalCore fuel σ ρ γ e with
      | .error err => .error err
      | .ok (v, σ') => .ok ([v], σ', μ)
    | .quote d => .ok ([.datum d], σ, μ)
    | .letb bs body =>
      match evalFormInits fuel σ ρ γ μ bs with
      | .error err => .error err
      | .ok (bound, σ1) =>
        let (σ2, ext) := allocV σ1 bound
        evalFormSeq fuel σ2 (ext ++ ρ) γ μ body
    | .letrec bs body =>
      let (σ1, locs, ext) := allocUnspec σ (bs.map (·.1))
      match evalRec fuel false σ1 (ext ++ ρ) γ μ bs locs with
      | .error err => .error err
      | .ok (vals, σ2) =>
        match writeAll σ2 locs vals with
        | .error err => .error err
        | .ok σ3 => evalFormSeq fuel σ3 (ext ++ ρ) γ μ body
    | .letrecStar bs body =>
      let (σ1, locs, ext) := allocUnspec σ (bs.map (·.1))
      match evalRec fuel true σ1 (ext ++ ρ) γ μ bs locs with
      | .error err => .error err
      | .ok (_, σ2) => evalFormSeq fuel σ2 (ext ++ ρ) γ μ body
    | .defineVar _ _ => .error .definition
    | .defineFun _ _ _ => .error .definition
    | .prim op args =>
      match evalOnes fuel σ ρ γ μ args with
      | .error err => .error err
      | .ok (vs, σ1) =>
        match applyPrim op vs with
        | .error err => .error err
        | .ok v => .ok ([v], σ1, μ)
    | .values args =>
      match evalOnes fuel σ ρ γ μ args with
      | .error err => .error err
      | .ok (vs, σ1) => .ok (vs, σ1, μ)
    | .callWithValues producer consumer =>
      match evalF fuel σ ρ γ μ producer with
      | .error err => .error err
      | .ok (vs, σ1, _) =>
        match evalF fuel σ1 ρ γ μ consumer with
        | .error err => .error err
        | .ok (cs, σ2, _) =>
          match one cs with
          | .error err => .error err
          | .ok (.prim op) =>
            match applyPrim op vs with
            | .error err => .error err
            | .ok v => .ok ([v], σ2, μ)
          | .ok (.base (.clos params body env)) =>
            match bindV params vs σ2 with
            | .error err => .error err
            | .ok (σ3, ext) =>
              match evalCore fuel σ3 (ext ++ env) γ body with
              | .error err => .error err
              | .ok (v, σ4) => .ok ([v], σ4, μ)
          | .ok _ => .error .notProcedure
    | .ite test consequent alternate =>
      match evalF fuel σ ρ γ μ test with
      | .error err => .error err
      | .ok (vs, σ1, _) =>
        match one vs with
        | .error err => .error err
        | .ok v =>
          if v.isFalse then evalF fuel σ1 ρ γ μ alternate
          else evalF fuel σ1 ρ γ μ consequent
    | .begin body => evalFormSeq fuel σ ρ γ μ body
    | .wcm key value body tail =>
      match evalF fuel σ ρ γ μ key with
      | .error err => .error err
      | .ok (ks, σ1, _) =>
        match one ks with
        | .error err => .error err
        | .ok k =>
          match evalF fuel σ1 ρ γ μ value with
          | .error err => .error err
          | .ok (vs, σ2, _) =>
            match one vs with
            | .error err => .error err
            | .ok v =>
              let μ' := if tail then addMark μ k v else [(k, v)] :: μ
              match evalF fuel σ2 ρ γ μ' body with
              | .error err => .error err
              | .ok (rs, σ3, μ3) =>
                .ok (rs, σ3, if tail then μ3 else μ)
    | .cwim key missing proc =>
      match evalF fuel σ ρ γ μ key with
      | .error err => .error err
      | .ok (ks, σ1, _) =>
        match one ks with
        | .error err => .error err
        | .ok k =>
          match findMark μ k with
          | none => evalF fuel σ1 ρ γ μ missing
          | some v =>
            match evalF fuel σ1 ρ γ μ proc with
            | .error err => .error err
            | .ok (ps, σ2, _) =>
              match one ps with
              | .error err => .error err
              | .ok (.base (.clos params body env)) =>
                match bindV params [v] σ2 with
                | .error err => .error err
                | .ok (σ3, ext) =>
                  match evalCore fuel σ3 (ext ++ env) γ body with
                  | .error err => .error err
                  | .ok (r, σ4) => .ok ([r], σ4, μ)
              | .ok _ => .error .notProcedure
    | .markFrames => .ok ([.base (.int μ.length)], σ, μ)
termination_by n _ _ _ _ _ => n

def evalCore : Nat → List V → Env → Env → Expr → Except Error (V × List V)
  | 0, _, _, _, _ => .error .fuel
  | fuel + 1, σ, ρ, γ, e =>
    match e with
    | .lit l => .ok (.base (.ofLit l), σ)
    | .var x =>
      match resolve ρ γ x with
      | none => .error (.unbound x)
      | some loc =>
        match σ[loc]? with
        | none => .error .dangling
        | some v => .ok (v, σ)
    | .lam params body => .ok (.base (.clos params body ρ), σ)
    | .app fn args =>
      match evalCore fuel σ ρ γ fn with
      | .error err => .error err
      | .ok (fv, σ1) =>
        match evalCoreArgs fuel σ1 ρ γ args with
        | .error err => .error err
        | .ok (vs, σ2) =>
          match fv with
          | .prim op =>
            match applyPrim op vs with
            | .error err => .error err
            | .ok v => .ok (v, σ2)
          | .base (.clos params body ρ') =>
            match bindV params vs σ2 with
            | .error err => .error err
            | .ok (σ3, ext) => evalCore fuel σ3 (ext ++ ρ') γ body
          | _ => .error .notProcedure
    | .ife test consequent alternate =>
      match evalCore fuel σ ρ γ test with
      | .error err => .error err
      | .ok (vt, σt) =>
        if vt.isFalse then evalCore fuel σt ρ γ alternate
        else evalCore fuel σt ρ γ consequent
    | .begin es => evalCoreSeq fuel σ ρ γ es
    | .letb bs body =>
      match evalCoreInits fuel σ ρ γ bs with
      | .error err => .error err
      | .ok (vs, σ1) =>
        let (σ2, ext) := allocV σ1 vs
        evalCore fuel σ2 (ext ++ ρ) γ body
    | .set x value =>
      match resolve ρ γ x with
      | none => .error (.unbound x)
      | some loc =>
        match evalCore fuel σ ρ γ value with
        | .error err => .error err
        | .ok (v, σ1) =>
          match setV? σ1 loc v with
          | none => .error .dangling
          | some σ2 => .ok (.base .unspecified, σ2)
termination_by n _ _ _ _ => n

def evalCoreArgs : Nat → List V → Env → Env → List Expr →
    Except Error (List V × List V)
  | _, σ, _, _, [] => .ok ([], σ)
  | 0, _, _, _, _ :: _ => .error .fuel
  | fuel + 1, σ, ρ, γ, e :: es =>
    match evalCore fuel σ ρ γ e with
    | .error err => .error err
    | .ok (v, σ1) =>
      match evalCoreArgs fuel σ1 ρ γ es with
      | .error err => .error err
      | .ok (vs, σ2) => .ok (v :: vs, σ2)
termination_by n _ _ _ _ => n

def evalCoreSeq : Nat → List V → Env → Env → List Expr → Except Error (V × List V)
  | _, σ, _, _, [] => .ok (.base .unspecified, σ)
  | 0, _, _, _, _ :: _ => .error .fuel
  | fuel + 1, σ, ρ, γ, e :: es =>
    if es.isEmpty then evalCore fuel σ ρ γ e
    else
      match evalCore fuel σ ρ γ e with
      | .error err => .error err
      | .ok (_, σ1) => evalCoreSeq fuel σ1 ρ γ es
termination_by n _ _ _ _ => n

def evalCoreInits : Nat → List V → Env → Env → List (Name × Expr) →
    Except Error (List (Name × V) × List V)
  | _, σ, _, _, [] => .ok ([], σ)
  | 0, _, _, _, _ :: _ => .error .fuel
  | fuel + 1, σ, ρ, γ, (x, e) :: rest =>
    match evalCore fuel σ ρ γ e with
    | .error err => .error err
    | .ok (v, σ1) =>
      match evalCoreInits fuel σ1 ρ γ rest with
      | .error err => .error err
      | .ok (vs, σ2) => .ok ((x, v) :: vs, σ2)
termination_by n _ _ _ _ => n

def evalFormInits : Nat → List V → Env → Env → Marks → List (Name × Form) →
    Except Error (List (Name × V) × List V)
  | _, σ, _, _, _, [] => .ok ([], σ)
  | 0, _, _, _, _, _ :: _ => .error .fuel
  | fuel + 1, σ, ρ, γ, μ, (x, e) :: rest =>
    match evalF fuel σ ρ γ μ e with
    | .error err => .error err
    | .ok (vs, σ1, _) =>
      match one vs with
      | .error err => .error err
      | .ok v =>
        match evalFormInits fuel σ1 ρ γ μ rest with
        | .error err => .error err
        | .ok (bound, σ2) => .ok ((x, v) :: bound, σ2)
termination_by n _ _ _ _ _ => n

def evalFormSeq : Nat → List V → Env → Env → Marks → List Form →
    Except Error (List V × List V × Marks)
  | _, σ, _, _, μ, [] => .ok ([.base .unspecified], σ, μ)
  | 0, _, _, _, _, _ :: _ => .error .fuel
  | fuel + 1, σ, ρ, γ, μ, e :: es =>
    match evalF fuel σ ρ γ μ e with
    | .error err => .error err
    | .ok (vs, σ1, _) =>
      if es.isEmpty then .ok (vs, σ1, μ)
      else evalFormSeq fuel σ1 ρ γ μ es
termination_by n _ _ _ _ _ => n

def evalOnes : Nat → List V → Env → Env → Marks → List Form →
    Except Error (List V × List V)
  | _, σ, _, _, _, [] => .ok ([], σ)
  | 0, _, _, _, _, _ :: _ => .error .fuel
  | fuel + 1, σ, ρ, γ, μ, e :: es =>
    match evalF fuel σ ρ γ μ e with
    | .error err => .error err
    | .ok (vs, σ1, _) =>
      match one vs with
      | .error err => .error err
      | .ok v =>
        match evalOnes fuel σ1 ρ γ μ es with
        | .error err => .error err
        | .ok (rest, σ2) => .ok (v :: rest, σ2)
termination_by n _ _ _ _ _ => n

def evalRec : Nat → Bool → List V → Env → Env → Marks →
    List (Name × Form) → List Loc → Except Error (List V × List V)
  | _, _, σ, _, _, _, [], [] => .ok ([], σ)
  | 0, _, _, _, _, _, _, _ => .error .fuel
  | fuel + 1, seq, σ, ρ, γ, μ, (_, e) :: rest, loc :: locs =>
    match evalF fuel σ ρ γ μ e with
    | .error err => .error err
    | .ok (vs, σ1, _) =>
      match one vs with
      | .error err => .error err
      | .ok v =>
        match (if seq then
            match setV? σ1 loc v with
            | none => Except.error .dangling
            | some σ' => Except.ok σ'
          else
            Except.ok σ1 : Except Error (List V)) with
        | .error err => .error err
        | .ok σ2 =>
          match evalRec fuel seq σ2 ρ γ μ rest locs with
          | .error err => .error err
          | .ok (vs', σ3) => .ok (v :: vs', σ3)
  | _, _, _, _, _, _, _, _ => .error .dangling
termination_by n _ _ _ _ _ _ _ => n

end

def evalProg : Nat → List V → Env → List Form →
    Except Error (List V × List V × Env)
  | 0, _, _, _ => .error .fuel
  | _ + 1, σ, ρ, [] => .ok ([.base .unspecified], σ, ρ)
  | fuel + 1, σ, ρ, .defineVar x e :: rest =>
    match evalF fuel σ [] ρ [] e with
    | .error err => .error err
    | .ok (vs, σ1, _) =>
      match one vs with
      | .error err => .error err
      | .ok v =>
        match lookup ρ x with
        | some loc =>
          match setV? σ1 loc v with
          | none => .error .dangling
          | some σ2 => evalProg fuel σ2 ρ rest
        | none =>
          let loc := σ1.length
          evalProg fuel (σ1 ++ [v]) ((x, loc) :: ρ) rest
  | fuel + 1, σ, ρ, .defineFun x params body :: rest =>
    match lookup ρ x with
    | some loc =>
      let v : V := .base (.clos params body [])
      match setV? σ loc v with
      | none => .error .dangling
      | some σ2 => evalProg fuel σ2 ρ rest
    | none =>
      let loc := σ.length
      let ρ' := (x, loc) :: ρ
      let v : V := .base (.clos params body [])
      evalProg fuel (σ ++ [v]) ρ' rest
  | fuel + 1, σ, ρ, e :: rest =>
    match evalF fuel σ [] ρ [] e with
    | .error err => .error err
    | .ok (vs, σ1, _) =>
      if rest.isEmpty then .ok (vs, σ1, ρ)
      else
        match one vs with
        | .error err => .error err
        | .ok _ => evalProg fuel σ1 ρ rest
termination_by n _ _ fs => (n, fs.length)

def pipeFuel : Nat := 24

def headInt : Except Error (List V × List V × Marks) → Option Int
  | .ok ([.base (.int n)], _, _) => some n
  | _ => none

def isUnspec : Except Error (List V × List V × Marks) → Bool
  | .ok ([.base .unspecified], _, _) => true
  | _ => false

def isDatumInt (n : Int) : Except Error (List V × List V × Marks) → Bool
  | .ok ([.datum (.int m)], [], _) => m == n
  | _ => false

def errKind {α : Type} : Except Error α → Option String
  | .ok _ => none
  | .error .fuel => some "fuel"
  | .error (.unbound n) => some ("unbound:" ++ n)
  | .error (.arity e g) => some ("arity:" ++ toString e ++ ":" ++ toString g)
  | .error .notProcedure => some "notProcedure"
  | .error .dangling => some "dangling"
  | .error (.values n) => some ("values:" ++ toString n)
  | .error .type => some "type"
  | .error .definition => some "definition"

def progInt : Except Error (List V × List V × Env) → Option Int
  | .ok ([.base (.int n)], _, _) => some n
  | _ => none

def xy (star : Bool) : Form :=
  let bs := [("x", .core (.lit (.int 1))), ("y", .core (.var "x"))]
  if star then .letrecStar bs [.core (.var "y")] else .letrec bs [.core (.var "y")]

def oneBind (star : Bool) : Form :=
  let bs := [("x", .core (.lit (.int 1)))]
  if star then .letrecStar bs [.core (.var "x")] else .letrec bs [.core (.var "x")]

def selfBind (star : Bool) : Form :=
  let bs := [("x", .core (.var "x"))]
  if star then .letrecStar bs [.core (.var "x")] else .letrec bs [.core (.var "x")]

def recLam (star : Bool) : Form :=
  let bs := [("f", .core (.lam [] (.var "x"))), ("x", .core (.lit (.int 1)))]
  let body := [.core (.app (.var "f") [])]
  if star then .letrecStar bs body else .letrec bs body

def twoDefs : Form :=
  elabBody [
    .defineVar "x" (.core (.lit (.int 1))),
    .defineVar "y" (.core (.var "x")),
    .core (.var "y")]

def nestedMarks (tail : Bool) : Form :=
  .wcm (.quote (.sym "k")) (.core (.lit (.int 1)))
    (.wcm (.quote (.sym "k")) (.core (.lit (.int 2))) .markFrames tail)
    false

theorem letstar_sees_previous_binding :
    (eval exFuel [] []
        (expandLetStarExpr
          [("x", .lit (.int 1)), ("y", .var "x")]
          (.var "y")) ==
      .ok (.int 1, [.int 1, .int 1])) = true := by
  native_decide

theorem letstar_form_sees_previous :
    headInt (evalF pipeFuel [] [] [] []
        (expandLetStar
          [("x", .core (.lit (.int 1))), ("y", .core (.var "x"))]
          [.core (.var "y")])) = some 1 := by
  native_decide

theorem let_form_does_not_see_sibling :
    errKind (evalF pipeFuel [] [] [] []
        (.letb [("x", .core (.lit (.int 1))), ("y", .core (.var "x"))]
          [.core (.var "y")])) = some "unbound:x" := by
  native_decide

theorem core_let_is_still_parallel :
    headInt (evalF pipeFuel [] [] [] []
        (.core (.letb [("x", .lit (.int 0))]
          (.letb [("x", .lit (.int 1)), ("y", .var "x")] (.var "y"))))) =
      some 0 := by
  native_decide

theorem letrec_does_not_see_sibling :
    isUnspec (evalF pipeFuel [] [] [] [] (xy false)) = true := by
  native_decide

theorem letrec_star_sees_previous :
    headInt (evalF pipeFuel [] [] [] [] (xy true)) = some 1 := by
  native_decide

theorem one_binding_agrees :
    headInt (evalF pipeFuel [] [] [] [] (oneBind false)) = some 1 ∧
      headInt (evalF pipeFuel [] [] [] [] (oneBind true)) = some 1 := by
  native_decide

theorem one_binding_self_read_agrees :
    isUnspec (evalF pipeFuel [] [] [] [] (selfBind false)) = true ∧
      isUnspec (evalF pipeFuel [] [] [] [] (selfBind true)) = true := by
  native_decide

theorem letrec_closure_sees_assignment :
    headInt (evalF pipeFuel [] [] [] [] (recLam false)) = some 1 ∧
      headInt (evalF pipeFuel [] [] [] [] (recLam true)) = some 1 := by
  native_decide

theorem internal_defines_are_sequential :
    headInt (evalF pipeFuel [] [] [] [] twoDefs) = some 1 := by
  native_decide

theorem define_in_expression_context :
    errKind (evalF pipeFuel [] [] [] []
        (.defineVar "x" (.core (.lit (.int 1))))) = some "definition" := by
  native_decide

theorem define_after_expression_errors :
    errKind (evalF pipeFuel [] [] [] []
        (elabBody
          [.core (.lit (.int 1)), .defineVar "x" (.core (.lit (.int 2)))])) =
      some "definition" := by
  native_decide

theorem toplevel_define :
    progInt (evalProg pipeFuel [] []
        [.defineVar "x" (.core (.lit (.int 4))), .core (.var "x")]) = some 4 := by
  native_decide

theorem toplevel_function :
    progInt (evalProg pipeFuel [] []
        [.defineFun "f" [] (.lit (.int 5)),
          .core (.app (.var "f") [])]) = some 5 := by
  native_decide

theorem quote_is_a_datum :
    isDatumInt 1 (evalF pipeFuel [] [] [] [] (.quote (.int 1))) = true := by
  native_decide

theorem car_of_quote :
    isDatumInt 1 (evalF pipeFuel [] [] [] []
        (.prim .car [.quote (.cons (.int 1) .nil)])) = true := by
  native_decide

theorem add_accepts_a_quoted_int :
    headInt (evalF pipeFuel [] [] [] []
        (.prim .add [.quote (.int 2), .core (.lit (.int 3))])) = some 5 := by
  native_decide

theorem values_need_a_single_value_context :
    errKind (evalF pipeFuel [] [] [] []
        (.ite (.values [.core (.lit (.int 1)), .core (.lit (.int 2))])
          (.core (.lit (.int 0))) (.core (.lit (.int 0))))) = some "values:2" := by
  native_decide

theorem begin_discards_extra_values :
    headInt (evalF pipeFuel [] [] [] []
        (.begin
          [.values [.core (.lit (.int 1)), .core (.lit (.int 2))],
            .core (.lit (.int 0))])) = some 0 := by
  simp [pipeFuel, evalF, evalFormSeq, evalOnes, evalCore, one, headInt, Val.ofLit]

theorem call_with_values_adds :
    headInt (evalF pipeFuel [.prim .add] [("+", 0)] [] []
        (.callWithValues
          (.values [.core (.lit (.int 1)), .core (.lit (.int 2))])
          (.core (.lam ["a", "b"]
            (.app (.var "+") [.var "a", .var "b"]))))) = some 3 := by
  native_decide

theorem nontail_mark_pushes_a_frame :
    headInt (evalF pipeFuel [] [] [] [] (nestedMarks false)) = some 2 := by
  native_decide

theorem tail_mark_reuses_the_frame :
    headInt (evalF pipeFuel [] [] [] [] (nestedMarks true)) = some 1 := by
  native_decide

theorem call_with_values_accepts_a_primitive :
    headInt (evalF pipeFuel [.prim .add] [("+", 0)] [] []
        (.callWithValues
          (.values [.core (.lit (.int 1)), .core (.lit (.int 2))])
          (.core (.var "+")))) = some 3 := by
  native_decide

theorem later_global_is_visible_to_an_earlier_closure :
    progInt (evalProg pipeFuel [] []
        [.defineFun "f" [] (.var "x"),
         .defineVar "x" (.core (.lit (.int 1))),
         .core (.app (.var "f") [])]) = some 1 := by
  native_decide

theorem lexical_binding_shadows_a_global :
    progInt (evalProg pipeFuel [] []
        [.defineVar "x" (.core (.lit (.int 1))),
         .core (.letb [("x", .lit (.int 2))] (.var "x"))]) = some 2 := by
  native_decide

theorem global_assignment_is_visible_to_a_closure :
    progInt (evalProg pipeFuel [] []
        [.defineVar "x" (.core (.lit (.int 1))),
         .defineFun "f" [] (.var "x"),
         .core (.set "x" (.lit (.int 3))),
         .core (.app (.var "f") [])]) = some 3 := by
  native_decide

theorem immediate_mark_reads_the_inner_value :
    headInt (evalF pipeFuel [] [] [] []
        (.wcm (.quote (.sym "k")) (.core (.lit (.int 2)))
          (.cwim (.quote (.sym "k")) (.core (.lit (.int 0)))
            (.core (.lam ["v"] (.var "v"))))
          false)) = some 2 := by
  native_decide

end NplFormal.Core
