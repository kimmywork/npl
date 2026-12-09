import NplFormal.Kernel.Observed
import NplFormal.Core.Pipeline
import NplFormal.Core.Hygiene

namespace NplFormal.Kernel

open NplFormal.Core
open Observed

/-!
The trusted base is the Lean kernel. `Observed` is what `build/bin/npli`
printed (`formal/kernel/refresh.py`). The functions below are the model,
written independently of that file. `lake build` checks the two sides
against each other. It does not run `npli` again.

`beginValues` is not an equality. `eval-run-sequence` discards a non-final
result without counting values, so npli returns 0. The model treats that
continuation as single-valued and rejects the `values` call.
-/

def modelClass : Except Error (List V × List V × Marks) → String
  | .ok ([.base (.int n)], _, _) => "int:" ++ toString n
  | .ok ([.datum (.int n)], _, _) => "int:" ++ toString n
  | .ok ([.base .unspecified], _, _) => "unspecified"
  | .error (.values n) => "values:" ++ toString n
  | .error (.unbound n) => "unbound:" ++ n
  | .error .definition => "definition"
  | .ok _ => "other-value"
  | .error _ => "other-error"

def progClass : Except Error (List V × List V × Env) → String
  | .ok ([.base (.int n)], _, _) => "int:" ++ toString n
  | _ => "other"

def obsClass : Obs → String
  | .int n => "int:" ++ toString n
  | .unspecified => "unspecified"
  | .values2 => "values:2"
  | .unboundX => "unbound:x"
  | .definition => "definition"
  | .raw text => "raw:" ++ text

def run (σ : List V) (ρ : Env) (form : Form) : String :=
  modelClass (evalF pipeFuel σ ρ [] form)

def run0 (form : Form) : String := run [] [] form

def hyg (σ : List V) (ρ : Env) (e : Except String (Gen × Form)) : String :=
  match evalExpanded 48 σ ρ e with
  | some n => "int:" ++ toString n
  | none => "model-miss"

def ifAddForm : Form :=
  .core (.ife (.lit (.bool false)) (.lit (.int 1))
    (.app (.var "+") [.lit (.int 2), .lit (.int 3)]))

def letParallelForm : Form :=
  .core (.letb [("x", .lit (.int 0))]
    (.letb [("x", .lit (.int 1)), ("y", .var "x")] (.var "y")))

def setClosureForm : Form :=
  .core (.letb [("x", .lit (.int 1))]
    (.letb [("f", .lam [] (.var "x"))]
      (.begin [.set "x" (.lit (.int 5)), .app (.var "f") []])))

def identityForm : Form :=
  .core (.app (.lam ["x"] (.var "x")) [.lit (.int 7)])

def unboundForm : Form :=
  .letb [("x", .core (.lit (.int 1))), ("y", .core (.var "x"))]
    [.core (.var "y")]

def definitionForm : Form :=
  elabBody [.core (.lit (.int 1)), .defineVar "x" (.core (.lit (.int 2)))]

def valuesForm : Form :=
  .ite (.values [.core (.lit (.int 1)), .core (.lit (.int 2))])
    (.core (.lit (.int 0))) (.core (.lit (.int 0)))

def beginForm : Form :=
  .begin [.values [.core (.lit (.int 1)), .core (.lit (.int 2))],
    .core (.lit (.int 0))]

def carForm : Form :=
  .prim .car [.quote (.cons (.int 1) .nil)]

def addForm : Form :=
  .prim .add [.quote (.int 2), .core (.lit (.int 3))]

def callForm : Form :=
  .callWithValues
    (.values [.core (.lit (.int 1)), .core (.lit (.int 2))])
    (.core (.lam ["a", "b"] (.app (.var "+") [.var "a", .var "b"])))

theorem kernel_if_add :
    run plusEnv plusRho ifAddForm = obsClass ifAdd := by native_decide

theorem kernel_let_parallel :
    run0 letParallelForm = obsClass letParallel := by native_decide

theorem kernel_let_star :
    run0 (expandLetStar
        [("x", .core (.lit (.int 1))), ("y", .core (.var "x"))]
        [.core (.var "y")]) = obsClass letStar := by native_decide

theorem kernel_letrec_star :
    run0 (xy true) = obsClass letrecStar := by native_decide

theorem kernel_letrec_one :
    run0 (oneBind false) = obsClass letrecOne := by native_decide

theorem kernel_letrec_star_one :
    run0 (oneBind true) = obsClass letrecStarOne := by native_decide

theorem kernel_letrec_closure :
    run0 (recLam false) = obsClass letrecClosure := by native_decide

theorem kernel_letrec_star_closure :
    run0 (recLam true) = obsClass letrecStarClosure := by native_decide

theorem kernel_internal_define :
    run0 twoDefs = obsClass internalDefine := by native_decide

theorem kernel_set_closure :
    run0 setClosureForm = obsClass setClosure := by native_decide

theorem kernel_car_quote :
    run0 carForm = obsClass carQuote := by native_decide

theorem kernel_add_quote :
    run0 addForm = obsClass addQuote := by native_decide

theorem kernel_call_with_values :
    run plusEnv plusRho callForm = obsClass callWithValues := by native_decide

theorem kernel_identity :
    run0 identityForm = obsClass identity := by native_decide

theorem kernel_toplevel_value :
    progClass (evalProg pipeFuel [] []
        [.defineVar "x" (.core (.lit (.int 4))), .core (.var "x")]) =
      obsClass toplevelValue := by native_decide

theorem kernel_toplevel_function :
    progClass (evalProg pipeFuel [] []
        [.defineFun "f" [] (.lit (.int 5)), .core (.app (.var "f") [])]) =
      obsClass toplevelFunction := by native_decide

theorem kernel_letrec_sibling :
    run0 (xy false) = obsClass letrecSibling := by native_decide

theorem kernel_letrec_self :
    run0 (selfBind false) = obsClass letrecSelf := by native_decide

theorem kernel_letrec_star_self :
    run0 (selfBind true) = obsClass letrecStarSelf := by native_decide

theorem kernel_values_if :
    run0 valuesForm = obsClass valuesIf := by native_decide

theorem kernel_unbound_let :
    run0 unboundForm = obsClass unboundLet := by native_decide

theorem kernel_definition_after_expression :
    run0 definitionForm = obsClass definitionAfter := by native_decide

theorem kernel_swap :
    hyg plusEnv plusRho (expand 40 startGen [] basicMacros swapUse) =
      obsClass swapFixed := by native_decide

theorem kernel_add_helper :
    hyg helperEnv helperRho (expand 40 startGen [] basicMacros addUse) =
      obsClass addHelper := by native_decide

theorem kernel_choose :
    hyg plusEnv plusRho (expand 40 startGen [] basicMacros chooseUse) =
      obsClass chooseIf := by native_decide

theorem kernel_literal_else :
    hyg [] [] (expand 40 startGen [] basicMacros literalUse) =
      obsClass literalElse := by native_decide

theorem kernel_literal_shadow :
    hyg [] [] (expand 40 startGen [] basicMacros Core.literalShadow) =
      obsClass literalShadow := by native_decide

theorem kernel_ordered :
    hyg plusEnv plusRho (expand 40 startGen [] basicMacros orderedUse) =
      obsClass orderedSum := by native_decide

theorem kernel_wildcard :
    hyg [] [] (expand 40 startGen [] basicMacros ignoreUse) =
      obsClass ignoreFirst := by native_decide

theorem kernel_improper_tail :
    hyg [] [] (expand 40 startGen [] basicMacros improperUse) =
      obsClass improperTail := by native_decide

theorem kernel_vector :
    hyg plusEnv plusRho (expand 40 startGen [] basicMacros vectorUse) =
      obsClass vectorSum := by native_decide

theorem kernel_string :
    hyg [] [] (expand 40 startGen [] basicMacros stringUse) =
      obsClass stringOk := by native_decide

/-- npli returns the last `begin` expression. The model rejects the extra values. -/
theorem begin_discards_extra_values :
    run0 beginForm = "values:2" ∧ obsClass beginValues = "int:0" := by
  native_decide

end NplFormal.Kernel
