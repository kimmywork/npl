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

/-!
## Universal CPS semantic preservation and structural theorems
-/

/-- First-order expression fragment accepted by `atom` (no `lam`, `app`, or `ife`). -/
inductive FirstOrderAtom : Src → Prop where
  | lit (n : Int) : FirstOrderAtom (.lit n)
  | bool (b : Bool) : FirstOrderAtom (.bool b)
  | var (x : Name) : FirstOrderAtom (.var x)
  | add {a b : Src} : FirstOrderAtom a → FirstOrderAtom b → FirstOrderAtom (.add a b)

/-- First-order core expression fragment (arbitrary nesting of `lit`, `bool`, `var`,
    `add`, and `if` with atomic first-order tests). -/
inductive FirstOrderSrc : Src → Prop where
  | atom {e : Src} : FirstOrderAtom e → FirstOrderSrc e
  | ife {t c alt : Src} :
      FirstOrderAtom t → FirstOrderSrc c → FirstOrderSrc alt → FirstOrderSrc (.ife t c alt)

/-- Structural value relation on first-order values (integers and booleans). -/
inductive FirstOrderRel : SV → CV → Prop where
  | int (n : Int) : FirstOrderRel (.int n) (.int n)
  | bool (b : Bool) : FirstOrderRel (.bool b) (.bool b)

/-- Environment correspondence on first-order bindings. -/
def EnvRel (ρs : List (Name × SV)) (ρc : List (Name × CV)) : Prop :=
  ∀ x sv, lookupSV ρs x = some sv → ∃ cv, lookupCV ρc x = some cv ∧ FirstOrderRel sv cv

theorem firstOrderRel_false {sv : SV} {cv : CV} (h : FirstOrderRel sv cv) :
    sv.false? = cv.false? := by
  cases h with
  | int _ => rfl
  | bool b => cases b <;> rfl

/-- When a `FirstOrderAtom` translates under `atom e = .ok t`, evaluation is preserved universally. -/
theorem atom_preserves_first_order {e : Src} (hfo : FirstOrderAtom e) :
    ∀ (t : Tm) (fuel : Nat) (ρs : List (Name × SV)) (ρc : List (Name × CV)) (sv : SV),
      EnvRel ρs ρc →
      atom e = .ok t →
      evalSrc (fuel + 1) ρs e = .ok sv →
      ∃ cv, evalTm (fuel + 1) ρc t = .ok cv ∧ FirstOrderRel sv cv := by
  induction hfo with
  | lit n =>
    intro t fuel ρs ρc sv _ ha he
    simp only [atom, Except.ok.injEq] at ha
    subst ha
    simp only [evalSrc, Except.ok.injEq] at he
    subst he
    exact ⟨.int n, by simp [evalTm], .int n⟩
  | bool b =>
    intro t fuel ρs ρc sv _ ha he
    simp only [atom, Except.ok.injEq] at ha
    subst ha
    simp only [evalSrc, Except.ok.injEq] at he
    subst he
    exact ⟨.bool b, by simp [evalTm], .bool b⟩
  | var x =>
    intro t fuel ρs ρc sv hρ ha he
    simp only [atom, Except.ok.injEq] at ha
    subst ha
    simp only [evalSrc] at he
    cases hl : lookupSV ρs x with
    | none => simp [hl] at he
    | some v =>
      simp only [hl, Except.ok.injEq] at he
      subst he
      rcases hρ x v hl with ⟨cv, hcv, hrel⟩
      exact ⟨cv, by simp [evalTm, hcv], hrel⟩
  | @add a b ha_fo hb_fo iha ihb =>
    intro t fuel ρs ρc sv hρ ha he
    simp only [atom] at ha
    cases haa : atom a with
    | error e => simp [haa] at ha
    | ok ta =>
      simp only [haa] at ha
      cases hab : atom b with
      | error e => simp [hab] at ha
      | ok tb =>
        simp only [hab, Except.ok.injEq] at ha
        subst ha
        cases fuel with
        | zero => simp [evalSrc] at he
        | succ f =>
          simp only [evalSrc] at he
          cases hea : evalSrc (f + 1) ρs a with
          | error e => simp [hea] at he
          | ok va =>
            simp only [hea] at he
            cases heb : evalSrc (f + 1) ρs b with
            | error e => simp [heb] at he
            | ok vb =>
              simp only [heb] at he
              cases va with
              | int x =>
                cases vb with
                | int y =>
                  simp only [Except.ok.injEq] at he
                  subst he
                  rcases iha ta f ρs ρc (.int x) hρ haa hea with ⟨cva, hcva, hrela⟩
                  rcases ihb tb f ρs ρc (.int y) hρ hab heb with ⟨cvb, hcvb, hrelb⟩
                  cases hrela
                  cases hrelb
                  exact ⟨.int (x + y), by simp [evalTm, hcva, hcvb], .int (x + y)⟩
                | bool _ | clos _ _ _ => simp at he
              | bool _ | clos _ _ _ => simp at he

private theorem evalTm_mono :
    ∀ (fuel : Nat) (ρ : List (Name × CV)) (t : Tm) (v : CV),
      evalTm fuel ρ t = .ok v → evalTm (fuel + 1) ρ t = .ok v := by
  intro fuel
  induction fuel with
  | zero =>
    intro _ _ _ h
    simp [evalTm] at h
  | succ f ih =>
    intro ρ t v h
    cases t with
    | halt => simpa [evalTm] using h
    | lit n => simpa [evalTm] using h
    | bool b => simpa [evalTm] using h
    | var x => simpa [evalTm] using h
    | lam p k body => simpa [evalTm] using h
    | add a b =>
      simp only [evalTm] at h ⊢
      cases ha : evalTm f ρ a with
      | error e => simp [ha] at h
      | ok va =>
        simp only [ha] at h
        cases hb : evalTm f ρ b with
        | error e => simp [hb] at h
        | ok vb =>
          simp only [hb] at h
          rw [ih ρ a va ha, ih ρ b vb hb]
          exact h
    | ife cond c alt =>
      simp only [evalTm] at h ⊢
      cases hc : evalTm f ρ cond with
      | error e => simp [hc] at h
      | ok vc =>
        simp only [hc] at h
        rw [ih ρ cond vc hc]
        cases hvf : vc.false? with
        | true =>
          simp only [hvf, ite_true] at h ⊢
          exact ih ρ alt v h
        | false =>
          simp only [hvf, Bool.false_eq_true, ite_false] at h ⊢
          exact ih ρ c v h
    | ret k val =>
      simp only [evalTm] at h ⊢
      cases hk : evalTm f ρ k with
      | error e => simp [hk] at h
      | ok vk =>
        simp only [hk] at h
        rw [ih ρ k vk hk]
        cases vk with
        | halt => exact ih ρ val v h
        | clos p _ body ρ' =>
          cases hv : evalTm f ρ val with
          | error e => simp [hv] at h
          | ok vv =>
            simp only [hv] at h
            rw [ih ρ val vv hv]
            exact ih ((p, vv) :: ρ') body v h
        | _ => simp at h
    | call fn arg k =>
      simp only [evalTm] at h ⊢
      cases hf : evalTm f ρ fn with
      | error e => simp [hf] at h
      | ok vf =>
        simp only [hf] at h
        cases ha : evalTm f ρ arg with
        | error e => simp [ha] at h
        | ok va =>
          simp only [ha] at h
          cases hk : evalTm f ρ k with
          | error e => simp [hk] at h
          | ok vk =>
            simp only [hk] at h
            rw [ih ρ fn vf hf, ih ρ arg va ha, ih ρ k vk hk]
            cases vf with
            | clos p c body ρ' =>
              exact ih ((p, va) :: (c, vk) :: ρ') body v h
            | _ => simp at h

/-- Universal CPS semantic preservation theorem for all first-order core programs. -/
theorem cps_preserves_first_order_halt {e : Src} (hfo : FirstOrderSrc e) :
    ∀ (t : Tm) (fuel : Nat) (ρs : List (Name × SV)) (ρc : List (Name × CV)) (sv : SV),
      EnvRel ρs ρc →
      cps e .halt = .ok t →
      evalSrc (fuel + 1) ρs e = .ok sv →
      ∃ cv, evalTm (fuel + 2) ρc t = .ok cv ∧ FirstOrderRel sv cv := by
  induction hfo with
  | atom hatom =>
    intro t fuel ρs ρc sv hρ hc he
    cases hatom with
    | lit n =>
      simp only [cps, Except.ok.injEq] at hc; subst hc
      simp only [evalSrc, Except.ok.injEq] at he; subst he
      exact ⟨.int n, by simp [evalTm], .int n⟩
    | bool b =>
      simp only [cps, Except.ok.injEq] at hc; subst hc
      simp only [evalSrc, Except.ok.injEq] at he; subst he
      exact ⟨.bool b, by simp [evalTm], .bool b⟩
    | var x =>
      simp only [cps, Except.ok.injEq] at hc; subst hc
      simp only [evalSrc] at he
      cases hl : lookupSV ρs x with
      | none => simp [hl] at he
      | some v =>
        simp only [hl, Except.ok.injEq] at he; subst he
        rcases hρ x v hl with ⟨cv, hcv, hrel⟩
        exact ⟨cv, by simp [evalTm, hcv], hrel⟩
    | @add a b ha hb =>
      simp only [cps] at hc
      cases haa : atom a with
      | error e => simp [haa] at hc
      | ok ta =>
        simp only [haa] at hc
        cases hab : atom b with
        | error e => simp [hab] at hc
        | ok tb =>
          simp only [hab, Except.ok.injEq] at hc; subst hc
          have hwhole : atom (.add a b) = .ok (.add ta tb) := by simp [atom, haa, hab]
          rcases atom_preserves_first_order (.add ha hb) (.add ta tb) fuel ρs ρc sv hρ hwhole he with
            ⟨cv, hcv, hrel⟩
          exact ⟨cv, by simp [evalTm, hcv], hrel⟩
  | @ife cond c alt htest _ _ ihc iha =>
    intro t fuel ρs ρc sv hρ hc he
    have hcases : ∃ tt tc ta, atom cond = .ok tt ∧ cps c .halt = .ok tc ∧ cps alt .halt = .ok ta ∧
        t = .ife tt tc ta := by
      cases htest with
      | lit n =>
        simp only [cps, atom] at hc
        cases hcc : cps c .halt with
        | error e => simp [hcc] at hc
        | ok tc =>
          simp only [hcc] at hc
          cases hca : cps alt .halt with
          | error e => simp [hca] at hc
          | ok ta =>
            simp only [hca, Except.ok.injEq] at hc
            exact ⟨.lit n, tc, ta, by simp [atom], rfl, rfl, hc.symm⟩
      | bool b =>
        simp only [cps, atom] at hc
        cases hcc : cps c .halt with
        | error e => simp [hcc] at hc
        | ok tc =>
          simp only [hcc] at hc
          cases hca : cps alt .halt with
          | error e => simp [hca] at hc
          | ok ta =>
            simp only [hca, Except.ok.injEq] at hc
            exact ⟨.bool b, tc, ta, by simp [atom], rfl, rfl, hc.symm⟩
      | var x =>
        simp only [cps, atom] at hc
        cases hcc : cps c .halt with
        | error e => simp [hcc] at hc
        | ok tc =>
          simp only [hcc] at hc
          cases hca : cps alt .halt with
          | error e => simp [hca] at hc
          | ok ta =>
            simp only [hca, Except.ok.injEq] at hc
            exact ⟨.var x, tc, ta, by simp [atom], rfl, rfl, hc.symm⟩
      | @add a b ha hb =>
        simp only [cps] at hc
        cases hat : atom (.add a b) with
        | error e => simp [hat] at hc
        | ok tt =>
          simp only [hat] at hc
          cases hcc : cps c .halt with
          | error e => simp [hcc] at hc
          | ok tc =>
            simp only [hcc] at hc
            cases hca : cps alt .halt with
            | error e => simp [hca] at hc
            | ok ta =>
              simp only [hca, Except.ok.injEq] at hc
              exact ⟨tt, tc, ta, rfl, rfl, rfl, hc.symm⟩
    rcases hcases with ⟨tt, tc, ta, hat, hcc, hca, rfl⟩
    cases fuel with
    | zero => simp [evalSrc] at he
    | succ f =>
      simp only [evalSrc] at he
      cases het : evalSrc (f + 1) ρs cond with
      | error e => simp [het] at he
      | ok vt =>
        simp only [het] at he
        rcases atom_preserves_first_order htest tt f ρs ρc vt hρ hat het with ⟨cvt, hcvt, hrelt⟩
        have hcvt' : evalTm (f + 2) ρc tt = .ok cvt := evalTm_mono (f + 1) ρc tt cvt hcvt
        have hfalse : vt.false? = cvt.false? := firstOrderRel_false hrelt
        cases hvf : vt.false? with
        | true =>
          simp only [hvf, ite_true] at he
          rcases iha ta f ρs ρc sv hρ hca he with ⟨cv, hcv, hrel⟩
          have hcvf : cvt.false? = true := hfalse.symm.trans hvf
          exact ⟨cv, by simp [evalTm, hcvt', hcvf, hcv], hrel⟩
        | false =>
          simp only [hvf, Bool.false_eq_true, ite_false] at he
          rcases ihc tc f ρs ρc sv hρ hcc he with ⟨cv, hcv, hrel⟩
          have hcvf : cvt.false? = false := hfalse.symm.trans hvf
          exact ⟨cv, by simp [evalTm, hcvt', hcvf, hcv], hrel⟩

/-- Universal structural theorem: every tail application reuses the current continuation. -/
theorem cps_tail_app_reuses_cont (f a : Src) (tf ta k : Tm)
    (hf : atom f = .ok tf) (ha : atom a = .ok ta) :
    cps (.app f a) k = .ok (.call tf ta k) := by
  simp [cps, hf, ha]

/-- Universal structural theorem: `if` with a boolean test shares the continuation across branches. -/
theorem cps_if_shares_cont (b : Bool) (c alt : Src) (tc ta k : Tm)
    (hc : cps c k = .ok tc) (ha : cps alt k = .ok ta) :
    cps (.ife (.bool b) c alt) k = .ok (.ife (.bool b) tc ta) := by
  simp [cps, atom, hc, ha]

theorem lambda_gains_a_continuation :
    tmOk (cps (.lam "x" (.var "x")) .halt)
        (.ret .halt (.lam "x" "k" (.ret (.var "k") (.var "x")))) = true := by
  simp [cps, contName, freshName, freshName.go, namesSrc, tmOk]; decide

theorem primitive_is_not_passed_a_continuation :
    tmOk (cps (.add (.lit 2) (.lit 3)) .halt)
        (.ret .halt (.add (.lit 2) (.lit 3))) = true := by
  simp [cps, atom, tmOk]; decide

theorem if_shares_the_continuation :
    tmOk (cps (.ife (.bool false) (.lit 1) (.lit 2)) .halt)
        (.ife (.bool false) (.ret .halt (.lit 1)) (.ret .halt (.lit 2))) = true := by
  simp [cps, atom, tmOk]; decide

theorem tail_call_reuses_the_continuation :
    tmOk (cps (.app (.var "f") (.var "x")) .halt)
        (.call (.var "f") (.var "x") .halt) = true := by
  simp [cps, atom, tmOk]; decide

theorem nontail_call_gets_a_fresh_continuation :
    tmOk (cps (.ife (.app (.var "f") (.var "x")) (.lit 1) (.lit 2)) .halt)
        (.call (.var "f") (.var "x")
          (.lam "t" "k"
            (.ife (.var "t") (.ret .halt (.lit 1)) (.ret .halt (.lit 2))))) = true := by
  simp [cps, atom, freshName, freshName.go, namesTm, tmOk]; decide

theorem complex_operand_is_rejected :
    tmErr (cps (.add (.app (.var "f") (.var "x")) (.lit 1)) .halt)
        "not simple" = true := by
  simp [cps, atom, tmErr]

theorem cps_preserves_if_add :
    srcInt (evalSrc 12 [] sample) = some 5 ∧
      cpsInt (do let t ← cps sample .halt; evalTm 12 [] t) = some 5 := by
  simp [sample, cps, atom, evalSrc, evalTm, SV.false?, CV.false?, srcInt, cpsInt,
        bind, Except.bind]

theorem cps_preserves_identity :
    srcInt (evalSrc 12 [] idApp) = some 7 ∧
      cpsInt (do let t ← cps idApp .halt; evalTm 12 [] t) = some 7 := by
  simp [idApp, cps, atom, contName, freshName, freshName.go, namesSrc,
        evalSrc, evalTm, lookupSV, lookupCV, srcInt, cpsInt, bind, Except.bind]

theorem fresh_continuation_selects_the_alternate :
    srcInt (evalSrc 12 [] nontail) = some 2 ∧
      cpsInt (do let t ← cps nontail .halt; evalTm 16 [] t) = some 2 := by
  simp [nontail, cps, atom, contName, freshName, freshName.go, namesSrc, namesTm,
        evalSrc, evalTm, lookupCV, SV.false?, CV.false?, srcInt, cpsInt,
        bind, Except.bind]

theorem continuation_parameter_avoids_the_source_name :
    srcInt (evalSrc 12 [] kApp) = some 7 ∧
      cpsInt (do let t ← cps kApp .halt; evalTm 16 [] t) = some 7 := by
  have hk : contName "k" (.var "k") = "k1" := by decide
  simp [kApp, cps, atom, hk, evalSrc, evalTm, lookupSV, lookupCV, srcInt, cpsInt,
        bind, Except.bind]

theorem nontail_result_avoids_an_outer_binding :
    srcInt (evalSrc 24 [] outerT) = some 7 ∧
      cpsInt (do let t ← cps outerT .halt; evalTm 32 [] t) = some 7 := by
  have hk1 : contName "x" (.bool false) = "k" := by decide
  have hk2 : contName "t" (.ife (.app (.lam "x" (.bool false)) (.lit 0)) (.lit 1) (.var "t")) = "k" := by decide
  have ht : freshName "t" (namesTm (.ret (.var "k") (.lit 1)) ++
      (namesTm (.ret (.var "k") (.var "t")) ++ namesTm (.var "k"))) = "t1" := by decide
  simp [outerT, cps, atom, hk1, hk2, ht, evalSrc, evalTm, lookupSV, lookupCV,
        SV.false?, CV.false?, srcInt, cpsInt, bind, Except.bind, List.append_assoc]

end NplFormal.Core
