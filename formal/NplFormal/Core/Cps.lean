import NplFormal.Core.Syntax

/-!
# CPS conversion

The fragment of `control.scm` that this core uses:

* a lambda gains a continuation parameter
* a user call receives the current continuation
* a call in tail position reuses that continuation (the evaluator's tag
  228 is the direct-style mark for the same fact)
* a call in a non-tail test receives a fresh continuation
* `+` is not passed a continuation
* an operand that is itself a call is rejected here; the real pass
  names that intermediate, and this slice does not invent that binding
* a generated continuation parameter is `"k"`, or `"k"` plus a suffix
  when that name already occurs in the source lambda. A non-tail test
  binds its result as `"t"` unless that name occurs in a branch
-/

namespace NplFormal.Core

inductive Src where
  | lit (n : Int)
  | bool (b : Bool)
  | var (x : Name)
  | ife (t c a : Src)
  | lam (param : Name) (body : Src)
  | app (fn arg : Src)
  | add (a b : Src)
  deriving DecidableEq, Repr, BEq

inductive Tm where
  | lit (n : Int)
  | bool (b : Bool)
  | var (x : Name)
  | ife (t c a : Tm)
  | add (a b : Tm)
  | lam (param cont : Name) (body : Tm)
  | call (fn arg cont : Tm)
  | ret (cont value : Tm)
  | halt
  deriving DecidableEq, Repr, BEq

def namesSrc : Src → List Name
  | .lit _ => []
  | .bool _ => []
  | .var x => [x]
  | .ife t c a => namesSrc t ++ namesSrc c ++ namesSrc a
  | .lam p body => p :: namesSrc body
  | .app f a => namesSrc f ++ namesSrc a
  | .add a b => namesSrc a ++ namesSrc b

def namesTm : Tm → List Name
  | .lit _ => []
  | .bool _ => []
  | .var x => [x]
  | .ife t c a => namesTm t ++ namesTm c ++ namesTm a
  | .add a b => namesTm a ++ namesTm b
  | .lam p k body => p :: k :: namesTm body
  | .call f a k => namesTm f ++ namesTm a ++ namesTm k
  | .ret k v => namesTm k ++ namesTm v
  | .halt => []

/-- `base`, or `base` plus a decimal suffix, whichever is not in `used`. -/
def freshName (base : String) (used : List String) : String :=
  let rec go : Nat → String
    | 0 => base ++ "_npl"
    | n + 1 =>
      let cand := if n == used.length then base else base ++ toString (used.length - n)
      if used.contains cand then go n else cand
  go (used.length + 1)

def contName (p : Name) (body : Src) : Name :=
  freshName "k" (p :: namesSrc body)

mutual

def atom : Src → Except String Tm
  | .lit n => .ok (.lit n)
  | .bool b => .ok (.bool b)
  | .var x => .ok (.var x)
  | .add a b =>
    match atom a, atom b with
    | .ok ta, .ok tb => .ok (.add ta tb)
    | .error e, _ => .error e
    | _, .error e => .error e
  | .lam p body =>
    let kname := contName p body
    match cps body (.var kname) with
    | .ok tb => .ok (.lam p kname tb)
    | .error e => .error e
  | .ife _ _ _ => .error "not simple"
  | .app _ _ => .error "not simple"
termination_by e => sizeOf e

def cps (e : Src) (k : Tm) : Except String Tm :=
  match e with
  | .lit n => .ok (.ret k (.lit n))
  | .bool b => .ok (.ret k (.bool b))
  | .var x => .ok (.ret k (.var x))
  | .add a b =>
    match atom a, atom b with
    | .ok ta, .ok tb => .ok (.ret k (.add ta tb))
    | .error e, _ => .error e
    | _, .error e => .error e
  | .lam p body =>
    let kname := contName p body
    match cps body (.var kname) with
    | .ok tb => .ok (.ret k (.lam p kname tb))
    | .error e => .error e
  | .app f a =>
    match atom f, atom a with
    | .ok tf, .ok ta => .ok (.call tf ta k)
    | .error e, _ => .error e
    | _, .error e => .error e
  | .ife (.app f a) c alt =>
    match atom f, atom a, cps c k, cps alt k with
    | .ok tf, .ok ta, .ok tc, .ok talt =>
      let result := freshName "t" (namesTm tc ++ namesTm talt ++ namesTm k)
      .ok (.call tf ta (.lam result "k" (.ife (.var result) tc talt)))
    | .error e, _, _, _ => .error e
    | _, .error e, _, _ => .error e
    | _, _, .error e, _ => .error e
    | _, _, _, .error e => .error e
  | .ife (.ife _ _ _) _ _ => .error "complex test"
  | .ife t c alt =>
    match atom t, cps c k, cps alt k with
    | .ok tt, .ok tc, .ok ta => .ok (.ife tt tc ta)
    | .error e, _, _ => .error e
    | _, .error e, _ => .error e
    | _, _, .error e => .error e
termination_by sizeOf e

end

inductive SV where
  | int (n : Int)
  | bool (b : Bool)
  | clos (param : Name) (body : Src) (env : List (Name × SV))
  deriving Repr

inductive CV where
  | int (n : Int)
  | bool (b : Bool)
  | clos (param cont : Name) (body : Tm) (env : List (Name × CV))
  | halt
  deriving Repr

def SV.false? : SV → Bool
  | .bool false => true
  | _ => false

def CV.false? : CV → Bool
  | .bool false => true
  | _ => false

def lookupSV : List (Name × SV) → Name → Option SV
  | [], _ => none
  | (y, v) :: ρ, x => if x == y then some v else lookupSV ρ x

def lookupCV : List (Name × CV) → Name → Option CV
  | [], _ => none
  | (y, v) :: ρ, x => if x == y then some v else lookupCV ρ x

mutual

def evalSrc : Nat → List (Name × SV) → Src → Except String SV
  | 0, _, _ => .error "fuel"
  | fuel + 1, ρ, e =>
    match e with
    | .lit n => .ok (.int n)
    | .bool b => .ok (.bool b)
    | .var x =>
      match lookupSV ρ x with
      | some v => .ok v
      | none => .error "unbound"
    | .lam p body => .ok (.clos p body ρ)
    | .add a b =>
      match evalSrc fuel ρ a, evalSrc fuel ρ b with
      | .ok (.int x), .ok (.int y) => .ok (.int (x + y))
      | .ok _, .ok _ => .error "type"
      | .error e, _ => .error e
      | _, .error e => .error e
    | .ife t c a =>
      match evalSrc fuel ρ t with
      | .error e => .error e
      | .ok v =>
        if v.false? then evalSrc fuel ρ a else evalSrc fuel ρ c
    | .app f a =>
      match evalSrc fuel ρ f, evalSrc fuel ρ a with
      | .ok (.clos p body ρ'), .ok v => evalSrc fuel ((p, v) :: ρ') body
      | .ok _, .ok _ => .error "notProcedure"
      | .error e, _ => .error e
      | _, .error e => .error e
termination_by n _ _ => n

def evalTm : Nat → List (Name × CV) → Tm → Except String CV
  | 0, _, _ => .error "fuel"
  | fuel + 1, ρ, t =>
    match t with
    | .halt => .ok .halt
    | .lit n => .ok (.int n)
    | .bool b => .ok (.bool b)
    | .var x =>
      match lookupCV ρ x with
      | some v => .ok v
      | none => .error "unbound"
    | .lam p k body => .ok (.clos p k body ρ)
    | .add a b =>
      match evalTm fuel ρ a, evalTm fuel ρ b with
      | .ok (.int x), .ok (.int y) => .ok (.int (x + y))
      | .ok _, .ok _ => .error "type"
      | .error e, _ => .error e
      | _, .error e => .error e
    | .ife t c a =>
      match evalTm fuel ρ t with
      | .error e => .error e
      | .ok v =>
        if v.false? then evalTm fuel ρ a else evalTm fuel ρ c
    | .ret k v =>
      match evalTm fuel ρ k with
      | .error e => .error e
      | .ok .halt => evalTm fuel ρ v
      | .ok (.clos p _ body ρ') =>
        match evalTm fuel ρ v with
        | .error e => .error e
        | .ok vv => evalTm fuel ((p, vv) :: ρ') body
      | .ok _ => .error "notContinuation"
    | .call f a k =>
      match evalTm fuel ρ f, evalTm fuel ρ a, evalTm fuel ρ k with
      | .ok (.clos p c body ρ'), .ok av, .ok kv =>
        evalTm fuel ((p, av) :: (c, kv) :: ρ') body
      | .ok _, .ok _, .ok _ => .error "notProcedure"
      | .error e, _, _ => .error e
      | _, .error e, _ => .error e
      | _, _, .error e => .error e
termination_by n _ _ => n

end

def sample : Src := .ife (.bool false) (.lit 1) (.add (.lit 2) (.lit 3))

def idApp : Src := .app (.lam "x" (.var "x")) (.lit 7)

def nontail : Src :=
  .ife (.app (.lam "x" (.bool false)) (.lit 0)) (.lit 1) (.lit 2)

def kApp : Src := .app (.lam "k" (.var "k")) (.lit 7)

def outerT : Src :=
  .app (.lam "t"
      (.ife (.app (.lam "x" (.bool false)) (.lit 0)) (.lit 1) (.var "t")))
    (.lit 7)

def srcInt : Except String SV → Option Int
  | .ok (.int n) => some n
  | _ => none

def cpsInt : Except String CV → Option Int
  | .ok (.int n) => some n
  | _ => none

def tmOk : Except String Tm → Tm → Bool
  | .ok t, u => t == u
  | .error _, _ => false

def tmErr : Except String Tm → String → Bool
  | .error s, t => s == t
  | .ok _, _ => false

theorem lambda_gains_a_continuation :
    tmOk (cps (.lam "x" (.var "x")) .halt)
        (.ret .halt (.lam "x" "k" (.ret (.var "k") (.var "x")))) = true := by
  native_decide

theorem primitive_is_not_passed_a_continuation :
    tmOk (cps (.add (.lit 2) (.lit 3)) .halt)
        (.ret .halt (.add (.lit 2) (.lit 3))) = true := by
  native_decide

theorem if_shares_the_continuation :
    tmOk (cps (.ife (.bool false) (.lit 1) (.lit 2)) .halt)
        (.ife (.bool false) (.ret .halt (.lit 1)) (.ret .halt (.lit 2))) = true := by
  native_decide

theorem tail_call_reuses_the_continuation :
    tmOk (cps (.app (.var "f") (.var "x")) .halt)
        (.call (.var "f") (.var "x") .halt) = true := by
  native_decide

theorem nontail_call_gets_a_fresh_continuation :
    tmOk (cps (.ife (.app (.var "f") (.var "x")) (.lit 1) (.lit 2)) .halt)
        (.call (.var "f") (.var "x")
          (.lam "t" "k"
            (.ife (.var "t") (.ret .halt (.lit 1)) (.ret .halt (.lit 2))))) = true := by
  native_decide

theorem complex_operand_is_rejected :
    tmErr (cps (.add (.app (.var "f") (.var "x")) (.lit 1)) .halt)
        "not simple" = true := by
  native_decide

theorem cps_preserves_if_add :
    srcInt (evalSrc 12 [] sample) = some 5 ∧
      cpsInt (do let t ← cps sample .halt; evalTm 12 [] t) = some 5 := by
  native_decide

theorem cps_preserves_identity :
    srcInt (evalSrc 12 [] idApp) = some 7 ∧
      cpsInt (do let t ← cps idApp .halt; evalTm 12 [] t) = some 7 := by
  native_decide

theorem fresh_continuation_selects_the_alternate :
    srcInt (evalSrc 12 [] nontail) = some 2 ∧
      cpsInt (do let t ← cps nontail .halt; evalTm 16 [] t) = some 2 := by
  native_decide

theorem continuation_parameter_avoids_the_source_name :
    srcInt (evalSrc 12 [] kApp) = some 7 ∧
      cpsInt (do let t ← cps kApp .halt; evalTm 16 [] t) = some 7 := by
  native_decide

theorem nontail_result_avoids_an_outer_binding :
    srcInt (evalSrc 24 [] outerT) = some 7 ∧
      cpsInt (do let t ← cps outerT .halt; evalTm 32 [] t) = some 7 := by
  native_decide

end NplFormal.Core
