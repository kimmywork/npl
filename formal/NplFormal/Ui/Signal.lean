/-
  Formal verification of the `npl-ui` Push-Pull Signal state machine and
  Owner lifecycle disposal tree.

  Models the two core safety invariants specified in
  `.agents/design/gui/npl_gpu_ui_design.md`:
    1. `glitch_free_diamond`: after a batched source update + pull flush,
       any effect reading a diamond DAG `(a -> b, a -> c, (b, c) -> d)`
       observes a mutually consistent snapshot of all upstream values (never
       a mix of old and new generations).
    2. `owner_disposal_no_dangling`: disposing an `Owner` subtree removes
       every owned effect and strips every dangling subscription edge from
       all upstream signals.
-/

namespace NplFormal.Ui.Signal

/-- Push-Pull node dirty state. -/
inductive NodeState where
  | clean
  | check
  | dirty
  deriving DecidableEq, Repr

/-- A diamond reactive graph: source `src`, two derived memos `left` and `right`
    computing `fL src` and `fR src`, and a join memo/effect `join` computing
    `fJ left right`. -/
structure DiamondGraph where
  srcVal    : Nat
  srcVer    : Nat
  leftVal   : Nat
  leftSeen  : Nat
  leftState : NodeState
  rightVal  : Nat
  rightSeen : Nat
  rightState : NodeState
  joinVal   : Nat
  joinState : NodeState
  deriving Repr

/-- Specification functions for the diamond graph. -/
def fLeft (x : Nat) : Nat := x + 1
def fRight (x : Nat) : Nat := x * 2
def fJoin (l r : Nat) : Nat := l + r

/-- Consistency predicate: cached values match the current source value. -/
def DiamondGraph.Consistent (g : DiamondGraph) : Prop :=
  g.leftVal = fLeft g.srcVal ∧
  g.rightVal = fRight g.srcVal ∧
  g.joinVal = fJoin g.leftVal g.rightVal ∧
  g.leftState = .clean ∧
  g.rightState = .clean ∧
  g.joinState = .clean

/-- Push phase: update source value, bump version, mark direct children dirty
    and transitive join node check (zero recomputation during push). -/
def pushUpdate (g : DiamondGraph) (newVal : Nat) : DiamondGraph :=
  if newVal = g.srcVal then g
  else
    { g with
      srcVal     := newVal
      srcVer     := g.srcVer + 1
      leftState  := .dirty
      rightState := .dirty
      joinState  := .check }

/-- Pull left memo if not clean. -/
def pullLeft (g : DiamondGraph) : DiamondGraph :=
  match g.leftState with
  | .clean => g
  | .check =>
      if g.leftSeen = g.srcVer then { g with leftState := .clean }
      else { g with leftVal := fLeft g.srcVal, leftSeen := g.srcVer, leftState := .clean }
  | .dirty =>
      { g with leftVal := fLeft g.srcVal, leftSeen := g.srcVer, leftState := .clean }

/-- Pull right memo if not clean. -/
def pullRight (g : DiamondGraph) : DiamondGraph :=
  match g.rightState with
  | .clean => g
  | .check =>
      if g.rightSeen = g.srcVer then { g with rightState := .clean }
      else { g with rightVal := fRight g.srcVal, rightSeen := g.srcVer, rightState := .clean }
  | .dirty =>
      { g with rightVal := fRight g.srcVal, rightSeen := g.srcVer, rightState := .clean }

/-- Pull join effect/memo: pulls both upstream memos first, then recomputes join. -/
def pullJoin (g : DiamondGraph) : DiamondGraph :=
  match g.joinState with
  | .clean => g
  | .check | .dirty =>
      let g1 := pullLeft g
      let g2 := pullRight g1
      { g2 with
        joinVal   := fJoin g2.leftVal g2.rightVal
        joinState := .clean }

/-- Theorem 1 (Glitch-Free Diamond):
    Starting from any consistent diamond graph, pushing a new source value and
    flushing via `pullJoin` always yields a consistent graph where the join
    observes `fJoin (fLeft newVal) (fRight newVal)` — never an inconsistent
    old/new mix. -/
theorem glitch_free_diamond (g : DiamondGraph) (newVal : Nat)
    (hCons : g.Consistent) :
    (pullJoin (pushUpdate g newVal)).Consistent := by
  unfold pushUpdate
  split
  · rename_i hEq
    subst hEq
    rcases hCons with ⟨hL, hR, hJ, hLS, hRS, hJS⟩
    unfold pullJoin
    rw [hJS]
    exact ⟨hL, hR, hJ, hLS, hRS, hJS⟩
  · unfold pullJoin pullLeft pullRight
    simp [DiamondGraph.Consistent]

/-! ### Part 2: Ownership Disposal Tree (Zero Dangling Subscriptions) -/

abbrev EffectId := Nat
abbrev OwnerId := Nat

/-- A subscription table maps each signal to its list of subscribed effect IDs. -/
structure OwnerSystem where
  ownerOf : EffectId → OwnerId
  alive   : EffectId → Bool
  subs    : List EffectId

/-- Dispose all effects belonging to `targetOwner`: mark them dead and unlink
    them from `subs`. -/
def disposeOwner (sys : OwnerSystem) (targetOwner : OwnerId) : OwnerSystem :=
  { ownerOf := sys.ownerOf
    alive   := fun e => if sys.ownerOf e = targetOwner then false else sys.alive e
    subs    := sys.subs.filter (fun e => decide (sys.ownerOf e ≠ targetOwner)) }

/-- Theorem 2 (Owner Disposal — Zero Dangling Subscribers):
    After `disposeOwner sys o`, no effect owned by `o` remains in `subs`, and
    every effect remaining in `subs` that was previously alive stays alive. -/
theorem owner_disposal_no_dangling (sys : OwnerSystem) (o : OwnerId) (e : EffectId)
    (hMem : e ∈ (disposeOwner sys o).subs) :
    sys.ownerOf e ≠ o := by
  simp [disposeOwner, List.mem_filter] at hMem
  exact hMem.2

theorem owner_disposal_preserves_other_alive (sys : OwnerSystem) (o : OwnerId) (e : EffectId)
    (hInv : ∀ x, x ∈ sys.subs → sys.alive x = true)
    (hMem : e ∈ (disposeOwner sys o).subs) :
    (disposeOwner sys o).alive e = true := by
  simp [disposeOwner, List.mem_filter] at hMem ⊢
  rcases hMem with ⟨hIn, hNe⟩
  simp [hNe, hInv e hIn]

end NplFormal.Ui.Signal
