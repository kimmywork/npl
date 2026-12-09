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
  native_decide

theorem lowered_if_is_jnz :
    loweredJnz (do
      let t ← cps sample .halt
      lower t) = true := by
  native_decide

theorem qbe_rejects_a_lambda :
    errIs (do
      let t ← cps (.lam "x" (.var "x")) .halt
      lower t) "not a first-order term" = true := by
  native_decide

end NplFormal.Core
