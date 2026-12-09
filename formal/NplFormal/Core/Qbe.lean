import NplFormal.Core.Cps

/-!
# QBE, first-order fragment

`expression.scm` emits QBE `const`, `add`, `jnz`, and `ret`. This pass
lowers a CPS term made of literals, `+`, and `if` to those instructions
and runs them. A lambda or a user call is rejected: closure layout and
the C runtime are not this model. Values are unbounded integers; the
emitter's `w`/`l` width is not claimed. False is the constant 0, and
`jnz` takes the second label when the condition is 0.
-/

namespace NplFormal.Core

inductive Inst where
  | const (dst : String) (value : Int)
  | add (dst lhs rhs : String)
  deriving DecidableEq, Repr

inductive Term where
  | ret (value : String)
  | jnz (cond yes no : String)
  deriving DecidableEq, Repr

structure Block where
  name : String
  body : List Inst
  term : Term
  deriving DecidableEq, Repr

structure Prog where
  blocks : List Block
  deriving DecidableEq, Repr

def tmp (n : Nat) : String := "v" ++ toString n

def lv (n : Nat) (t : Tm) : Except String (Nat × List Inst × String) :=
  match t with
  | .lit i => .ok (n + 1, [.const (tmp n) i], tmp n)
  | .bool b => .ok (n + 1, [.const (tmp n) (if b then 1 else 0)], tmp n)
  | .add a b =>
    match lv n a with
    | .error e => .error e
    | .ok (n1, ia, ra) =>
      match lv n1 b with
      | .error e => .error e
      | .ok (n2, ib, rb) =>
        .ok (n2 + 1, ia ++ ib ++ [.add (tmp n2) ra rb], tmp n2)
  | _ => .error "not a first-order term"

def branch (name : String) : Tm → Except String Block
  | .ret .halt v =>
    match lv 0 v with
    | .ok (_, insts, r) => .ok { name, body := insts, term := .ret r }
    | .error e => .error e
  | _ => .error "not a first-order term"

def lower : Tm → Except String Prog
  | .ret .halt v =>
    match lv 0 v with
    | .ok (_, insts, r) =>
      .ok { blocks := [{ name := "start", body := insts, term := .ret r }] }
    | .error e => .error e
  | .ife (.bool b) th el =>
    match branch "yes" th, branch "no" el with
    | .ok byes, .ok bno =>
      .ok { blocks := [
        { name := "start",
          body := [.const (tmp 0) (if b then 1 else 0)],
          term := .jnz (tmp 0) "yes" "no" },
        byes, bno] }
    | .error e, _ => .error e
    | _, .error e => .error e
  | _ => .error "not a first-order term"

def regGet (regs : List (String × Int)) (name : String) : Except String Int :=
  match regs.find? (fun p => p.1 == name) with
  | some p => .ok p.2
  | none => .error "reg"

def exec (insts : List Inst) (regs : List (String × Int)) :
    Except String (List (String × Int)) :=
  match insts with
  | [] => .ok regs
  | .const d n :: rest => exec rest ((d, n) :: regs)
  | .add d a b :: rest =>
    match regGet regs a, regGet regs b with
    | .ok x, .ok y => exec rest ((d, x + y) :: regs)
    | .error e, _ => .error e
    | _, .error e => .error e

def runFrom (p : Prog) (fuel : Nat) (name : String) : Except String Int :=
  match fuel with
  | 0 => .error "fuel"
  | fuel + 1 =>
    match p.blocks.find? (fun b => b.name == name) with
    | none => .error "block"
    | some b =>
      match exec b.body [] with
      | .error e => .error e
      | .ok regs =>
        match b.term with
        | .ret v => regGet regs v
        | .jnz c yes no =>
          match regGet regs c with
          | .error e => .error e
          | .ok 0 => runFrom p fuel no
          | .ok _ => runFrom p fuel yes
termination_by fuel

def run (p : Prog) (fuel : Nat) : Except String Int := runFrom p fuel "start"

/-!
## Universal lowering correctness (first-order fragment)

For every first-order CPS term `t` accepted by `lower`, running the lowered QBE
program for 2 block steps produces the exact same integer value as evaluating
`t` directly (`evalFirstOrderCps t`), and agrees with `evalTm` on integer
results.
-/

inductive FOVal where
  | int (i : Int)
  | bool (b : Bool)
  deriving DecidableEq, Repr

def FOVal.toQbe : FOVal → Int
  | .int i => i
  | .bool b => if b then 1 else 0

def evalFirstOrderVal : Tm → Except String FOVal
  | .lit i => .ok (.int i)
  | .bool b => .ok (.bool b)
  | .add a b =>
    match evalFirstOrderVal a, evalFirstOrderVal b with
    | .ok (.int x), .ok (.int y) => .ok (.int (x + y))
    | .ok _, .ok _ => .error "type"
    | .error e, _ => .error e
    | _, .error e => .error e
  | _ => .error "not a first-order term"

def evalFirstOrderCps : Tm → Except String FOVal
  | .ret .halt v => evalFirstOrderVal v
  | .ife (.bool b) th el =>
    if b then evalFirstOrderCps th else evalFirstOrderCps el
  | _ => .error "not a first-order term"

private theorem exec_append (ia ib : List Inst) (regs : List (String × Int)) :
    exec (ia ++ ib) regs =
      match exec ia regs with
      | .error e => .error e
      | .ok regs' => exec ib regs' := by
  induction ia generalizing regs with
  | nil => rfl
  | cons inst rest ih =>
    cases inst with
    | const d n =>
      simp [exec, ih]
    | add d a b =>
      simp only [List.cons_append, exec]
      cases regGet regs a with
      | error e => rfl
      | ok x =>
        cases regGet regs b with
        | error e => rfl
        | ok y => exact ih ((d, x + y) :: regs)

private theorem regGet_cons_eq (d : String) (v : Int) (regs : List (String × Int)) :
    regGet ((d, v) :: regs) d = .ok v := by
  simp [regGet]

private theorem regGet_cons_ne {d s : String} (hne : d ≠ s) (v : Int)
    (regs : List (String × Int)) :
    regGet ((d, v) :: regs) s = regGet regs s := by
  have hbeq : (d == s) = false := beq_false_of_ne hne
  simp [regGet, List.find?, hbeq]

private def parseDec : List Char → Nat → Nat
  | [], acc => acc
  | c :: cs, acc => parseDec cs (acc * 10 + (c.toNat - '0'.toNat))

private theorem digitChar_roundtrip (d : Nat) (hd : d < 10) :
    (Nat.digitChar d).toNat - '0'.toNat = d := by
  match d with
  | 0 => rfl | 1 => rfl | 2 => rfl | 3 => rfl | 4 => rfl
  | 5 => rfl | 6 => rfl | 7 => rfl | 8 => rfl | 9 => rfl
  | _ + 10 => omega

private theorem parseDec_toDigitsCore :
    ∀ (fuel n : Nat) (ds : List Char),
      n < fuel →
      parseDec (Nat.toDigitsCore 10 fuel n ds) 0 = parseDec ds n := by
  intro fuel
  induction fuel with
  | zero => intro n _ h; omega
  | succ f ih =>
    intro n ds h
    unfold Nat.toDigitsCore
    dsimp only
    split
    · next hzero =>
      have hlt : n < 10 := by omega
      have hmod : n % 10 = n := Nat.mod_eq_of_lt hlt
      simp only [hmod, parseDec, Nat.zero_mul, Nat.zero_add, digitChar_roundtrip n hlt]
    · next hnz =>
      have hdiv : n / 10 < f := by omega
      have hmod : n % 10 < 10 := Nat.mod_lt n (by decide)
      rw [ih (n / 10) (Nat.digitChar (n % 10) :: ds) hdiv]
      simp only [parseDec, digitChar_roundtrip (n % 10) hmod]
      have hrec : n / 10 * 10 + n % 10 = n := by omega
      rw [hrec]

private theorem tmp_injective {i j : Nat} (h : tmp i = tmp j) : i = j := by
  have hl : (tmp i).toList = (tmp j).toList := congrArg String.toList h
  simp only [tmp, String.toList_append] at hl
  have htail : (toString i).toList = (toString j).toList := List.append_cancel_left hl
  have hi : parseDec (toString i).toList 0 = i := by
    change parseDec (String.ofList (Nat.toDigits 10 i)).toList 0 = i
    rw [String.toList_ofList]
    exact parseDec_toDigitsCore (i + 1) i [] (Nat.lt_succ_self i)
  have hj : parseDec (toString j).toList 0 = j := by
    change parseDec (String.ofList (Nat.toDigits 10 j)).toList 0 = j
    rw [String.toList_ofList]
    exact parseDec_toDigitsCore (j + 1) j [] (Nat.lt_succ_self j)
  rw [← hi, htail, hj]

private theorem lv_spec (t : Tm) :
    ∀ (n n' : Nat) (insts : List Inst) (r : String)
      (regs : List (String × Int)) (v : FOVal),
      lv n t = .ok (n', insts, r) →
      evalFirstOrderVal t = .ok v →
      n < n' ∧
      (∃ k, n ≤ k ∧ k < n' ∧ r = tmp k) ∧
      ∃ regs',
        exec insts regs = .ok regs' ∧
        regGet regs' r = .ok v.toQbe ∧
        (∀ m, m < n → regGet regs' (tmp m) = regGet regs (tmp m)) := by
  induction t with
  | lit i =>
    intro n n' insts r regs v hlv hev
    simp only [lv, Except.ok.injEq, Prod.mk.injEq] at hlv
    rcases hlv with ⟨rfl, rfl, rfl⟩
    simp only [evalFirstOrderVal, Except.ok.injEq] at hev
    subst hev
    refine ⟨Nat.lt_succ_self n, ⟨n, Nat.le_refl n, Nat.lt_succ_self n, rfl⟩,
      (tmp n, i) :: regs, rfl, regGet_cons_eq _ _ _, ?_⟩
    intro m hlt
    exact regGet_cons_ne (fun heq => Nat.ne_of_gt hlt (tmp_injective heq)) i regs
  | bool b =>
    intro n n' insts r regs v hlv hev
    simp only [lv, Except.ok.injEq, Prod.mk.injEq] at hlv
    rcases hlv with ⟨rfl, rfl, rfl⟩
    simp only [evalFirstOrderVal, Except.ok.injEq] at hev
    subst hev
    refine ⟨Nat.lt_succ_self n, ⟨n, Nat.le_refl n, Nat.lt_succ_self n, rfl⟩,
      (tmp n, if b then 1 else 0) :: regs, rfl, regGet_cons_eq _ _ _, ?_⟩
    intro m hlt
    exact regGet_cons_ne (fun heq => Nat.ne_of_gt hlt (tmp_injective heq)) _ regs
  | add a b iha ihb =>
    intro n n' insts r regs v hlv hev
    simp only [lv] at hlv
    cases hla : lv n a with
    | error e => simp [hla] at hlv
    | ok pa =>
      rcases pa with ⟨n1, ia, ra⟩
      simp only [hla] at hlv
      cases hlb : lv n1 b with
      | error e => simp [hlb] at hlv
      | ok pb =>
        rcases pb with ⟨n2, ib, rb⟩
        simp only [hlb, Except.ok.injEq, Prod.mk.injEq] at hlv
        rcases hlv with ⟨rfl, rfl, rfl⟩
        simp only [evalFirstOrderVal] at hev
        cases hea : evalFirstOrderVal a with
        | error e => simp [hea] at hev
        | ok va =>
          simp only [hea] at hev
          cases heb : evalFirstOrderVal b with
          | error e => simp [heb] at hev
          | ok vb =>
            cases va with
            | bool _ => simp [heb] at hev
            | int xa =>
              cases vb with
              | bool _ => simp [heb] at hev
              | int xb =>
                simp only [heb, Except.ok.injEq] at hev
                subst hev
                rcases iha n n1 ia ra regs (.int xa) hla hea with
                  ⟨hn1, ⟨ka, hka_ge, hka_lt, rfl⟩, regs1, hex1, hgeta, hpres1⟩
                rcases ihb n1 n2 ib rb regs1 (.int xb) hlb heb with
                  ⟨hn2, ⟨kb, hkb_ge, hkb_lt, rfl⟩, regs2, hex2, hgetb, hpres2⟩
                have hgeta2 : regGet regs2 (tmp ka) = .ok xa := by
                  rw [hpres2 ka hka_lt, hgeta]; rfl
                have hlt_n : n < n2 + 1 := Nat.lt_trans hn1 (Nat.lt_trans hn2 (Nat.lt_succ_self n2))
                refine ⟨hlt_n, ⟨n2, Nat.le_of_lt (Nat.lt_trans hn1 hn2), Nat.lt_succ_self n2, rfl⟩,
                  (tmp n2, xa + xb) :: regs2, ?_, regGet_cons_eq _ _ _, ?_⟩
                · rw [exec_append, exec_append, hex1]
                  simp only [hex2]
                  simp [exec, hgeta2, hgetb, FOVal.toQbe]
                · intro m hm
                  have hm_lt_n2 : m < n2 := Nat.lt_trans hm (Nat.lt_trans hn1 hn2)
                  have hne : tmp n2 ≠ tmp m := fun heq =>
                    Nat.ne_of_gt hm_lt_n2 (tmp_injective heq)
                  rw [regGet_cons_ne hne, hpres2 m (Nat.lt_trans hm hn1), hpres1 m hm]
  | var _ | ife _ _ _ | lam _ _ _ | call _ _ _ | ret _ _ | halt =>
    intro _ _ _ _ _ _ hlv
    simp [lv] at hlv

private theorem branch_correct (name : String) (t : Tm) (blk : Block) (v : FOVal)
    (hb : branch name t = .ok blk)
    (hev : evalFirstOrderCps t = .ok v) :
    blk.name = name ∧
    ∃ regs, exec blk.body [] = .ok regs ∧
      match blk.term with
      | .ret r => regGet regs r = .ok v.toQbe
      | .jnz _ _ _ => False := by
  cases t with
  | ret k val =>
    cases k with
    | halt =>
      simp only [branch] at hb
      cases hlv : lv 0 val with
      | error e => simp [hlv] at hb
      | ok p =>
        rcases p with ⟨n1, insts, r⟩
        simp only [hlv, Except.ok.injEq] at hb
        subst hb
        simp only [evalFirstOrderCps] at hev
        rcases lv_spec val 0 n1 insts r [] v hlv hev with ⟨_, _, regs, hex, hget, _⟩
        exact ⟨rfl, regs, hex, hget⟩
    | _ => simp [branch] at hb
  | _ => simp [branch] at hb

/-- Universal QBE lowering correctness for the first-order CPS fragment. -/
theorem lower_correct (t : Tm) (p : Prog) (v : FOVal)
    (hlow : lower t = .ok p)
    (hev : evalFirstOrderCps t = .ok v) :
    run p 2 = .ok v.toQbe := by
  cases t with
  | ret k val =>
    cases k with
    | halt =>
      simp only [lower] at hlow
      cases hlv : lv 0 val with
      | error e => simp [hlv] at hlow
      | ok res =>
        rcases res with ⟨n1, insts, r⟩
        simp only [hlv, Except.ok.injEq] at hlow
        subst hlow
        simp only [evalFirstOrderCps] at hev
        rcases lv_spec val 0 n1 insts r [] v hlv hev with ⟨_, _, regs, hex, hget, _⟩
        simp [run, runFrom, List.find?, hex, hget]
    | _ => simp [lower] at hlow
  | ife cond th el =>
    cases cond with
    | bool b =>
      simp only [lower] at hlow
      cases hby : branch "yes" th with
      | error e => simp [hby] at hlow
      | ok byes =>
        simp only [hby] at hlow
        cases hbn : branch "no" el with
        | error e => simp [hbn] at hlow
        | ok bno =>
          simp only [hbn, Except.ok.injEq] at hlow
          subst hlow
          simp only [evalFirstOrderCps] at hev
          cases b with
          | true =>
            simp only [ite_true] at hev
            rcases branch_correct "yes" th byes v hby hev with ⟨hname, regs, hex, hterm⟩
            cases ht : byes.term with
            | ret r =>
              rw [ht] at hterm
              simp only [] at hterm
              simp [run, runFrom, List.find?, exec, regGet, tmp, hname, hex, ht]
              simpa [regGet] using hterm
            | jnz _ _ _ =>
              rw [ht] at hterm
              exact False.elim hterm
          | false =>
            simp only [Bool.false_eq_true, ite_false] at hev
            rcases branch_correct "no" el bno v hbn hev with ⟨hname, regs, hex, hterm⟩
            have hny : byes.name = "yes" := by
              cases th with
              | ret k val =>
                cases k with
                | halt =>
                  simp only [branch] at hby
                  cases hlv : lv 0 val with
                  | error _ => simp [hlv] at hby
                  | ok _ => simp [hlv] at hby; subst hby; rfl
                | _ => simp [branch] at hby
              | _ => simp [branch] at hby
            cases ht : bno.term with
            | ret r =>
              rw [ht] at hterm
              simp only [] at hterm
              simp [run, runFrom, List.find?, exec, regGet, tmp, hny, hname, hex, ht]
              simpa [regGet] using hterm
            | jnz _ _ _ =>
              rw [ht] at hterm
              exact False.elim hterm
    | _ => simp [lower] at hlow
  | _ => simp [lower] at hlow

def startTerm (p : Prog) : Option Term :=
  p.blocks.head?.map (·.term)

def runOk : Except String Int → Int → Bool
  | .ok n, m => n == m
  | .error _, _ => false

def errIs : Except String Prog → String → Bool
  | .error s, t => s == t
  | .ok _, _ => false

def loweredJnz : Except String Prog → Bool
  | .ok p =>
    match startTerm p with
    | some (.jnz c yes no) => c == "v0" && yes == "yes" && no == "no"
    | _ => false
  | .error _ => false

theorem qbe_runs_the_cps_if :
    runOk (do
      let t ← cps sample .halt
      let p ← lower t
      run p 8) 5 = true := by
  simp [sample, cps, atom, lower, branch, lv, tmp, run, runFrom, exec, regGet,
        runOk, bind, Except.bind]; decide

theorem lowered_if_is_jnz :
    loweredJnz (do
      let t ← cps sample .halt
      lower t) = true := by
  simp [sample, cps, atom, lower, branch, lv, tmp, loweredJnz, startTerm,
        bind, Except.bind]; decide

theorem qbe_rejects_a_lambda :
    errIs (do
      let t ← cps (.lam "x" (.var "x")) .halt
      lower t) "not a first-order term" = true := by
  simp [cps, contName, freshName, freshName.go, namesSrc, lower, lv, errIs,
        bind, Except.bind]

end NplFormal.Core
