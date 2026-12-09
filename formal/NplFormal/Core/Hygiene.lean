import NplFormal.Core.Pipeline

/-!
# Syntax-rules hygiene

The fragment of `syntax.scm` / `expand.scm` / `transcription.scm` used by
`macros-basic.scm`. One clause list, no ellipsis.

* `clone-template` gives a non-pattern identifier the fresh transcription
  mark and keeps its old mark as the source mark. A pattern variable is
  substituted unchanged.
* Expression output is expanded in `alias-value-environment`: an
  identifier carrying the transcription mark looks up its source mark in
  the definition environment, after the use environment misses.
* A head bound as a value is a call. Otherwise the macro environment is
  consulted, so a user `if` does not capture an `if` introduced by the
  template.
-/

namespace NplFormal.Core

structure Ident where
  name : String
  mark : Nat
  source : Nat
  deriving DecidableEq, Repr

inductive Syn where
  | id (i : Ident)
  | int (n : Int)
  | bool (b : Bool)
  | str (s : String)
  | vec (items : List Syn)
  | nil
  | cons (hd tl : Syn)
  deriving Repr

structure Clause where
  literals : List Ident
  pat : Syn
  template : Syn
  deriving Repr

inductive VLayer where
  | bind (name : String) (mark : Nat) (emitted : String)
  | alias (mark : Nat) (env : List VLayer)
  deriving Repr

mutual

inductive Mac where
  | core (name : String)
  | rules (clauses : List Clause)
      (defVal : List VLayer) (defMac : List MLayer)
  deriving Repr

inductive MLayer where
  | bind (name : String) (mark : Nat) (mac : Mac)
  | alias (mark : Nat) (env : List MLayer)
  deriving Repr

end

structure Gen where
  nextMark : Nat
  nextVar : Nat
  deriving Repr

def freshMark (g : Gen) : Gen × Nat :=
  ({g with nextMark := g.nextMark + 1}, g.nextMark)

def freshVar (g : Gen) (name : String) : Gen × String :=
  ({g with nextVar := g.nextVar + 1},
    "_npl_h_" ++ toString g.nextVar ++ "_" ++ name)

def synList : Syn → Except String (List Syn)
  | .nil => .ok []
  | .cons a b =>
    match synList b with
    | .error e => .error e
    | .ok rest => .ok (a :: rest)
  | _ => .error "improper list"

def substOf : List (String × Syn) → String → Option Syn
  | [], _ => none
  | (n, s) :: rest, name => if n == name then some s else substOf rest name

mutual

def clone (pvars : List String) (binds : List (String × Syn)) (mark : Nat)
    (s : Syn) : Except String Syn :=
  match s with
  | .id i =>
    if pvars.contains i.name then
      match substOf binds i.name with
      | some captured => .ok captured
      | none => .error "missing pattern capture"
    else
      .ok (.id {name := i.name, mark := mark, source := i.mark})
  | .int n => .ok (.int n)
  | .bool b => .ok (.bool b)
  | .str text => .ok (.str text)
  | .vec xs =>
    match cloneAll pvars binds mark xs with
    | .error e => .error e
    | .ok ys => .ok (.vec ys)
  | .nil => .ok .nil
  | .cons a b =>
    match clone pvars binds mark a, clone pvars binds mark b with
    | .ok a', .ok b' => .ok (.cons a' b')
    | .error e, _ => .error e
    | _, .error e => .error e
termination_by sizeOf s

def cloneAll (pvars : List String) (binds : List (String × Syn)) (mark : Nat) :
    List Syn → Except String (List Syn)
  | [] => .ok []
  | s :: ss =>
    match clone pvars binds mark s, cloneAll pvars binds mark ss with
    | .ok s', .ok ss' => .ok (s' :: ss')
    | .error e, _ => .error e
    | _, .error e => .error e
termination_by xs => sizeOf xs

end

def isLiteral (i : Ident) (lits : List Ident) : Bool :=
  lits.any fun l => l.name == i.name && l.mark == i.mark

mutual

def patternVars (lits : List Ident) : Syn → List String
  | .id i =>
    if isLiteral i lits then []
    else if i.name == "_" then []
    else [i.name]
  | .cons a b => patternVars lits a ++ patternVars lits b
  | .vec xs => patternVarList lits xs
  | _ => []
termination_by s => sizeOf s

def patternVarList (lits : List Ident) : List Syn → List String
  | [] => []
  | s :: ss => patternVars lits s ++ patternVarList lits ss
termination_by xs => sizeOf xs

end

def synDatum : Syn → Option Datum
  | .int n => some (.int n)
  | .nil => some .nil
  | .cons a b =>
    match synDatum a, synDatum b with
    | some da, some db => some (.cons da db)
    | _, _ => none
  | _ => none

def needCore : Form → Except String Expr
  | .core e => .ok e
  | _ => .error "quoted datum in expression"

def needCores : List Form → Except String (List Expr)
  | [] => .ok []
  | f :: fs =>
    match needCore f, needCores fs with
    | .ok e, .ok es => .ok (e :: es)
    | .error e, _ => .error e
    | _, .error e => .error e

def assemble (fn : Form) (args : List Form) : Except String Form :=
  match fn, args with
  | .core (.var "car"), _ => .ok (.prim .car args)
  | .core fe, _ =>
    match needCores args with
    | .ok es => .ok (.core (.app fe es))
    | .error e => .error e
  | _, _ => .error "quoted datum in operator"

def lookupVal : List VLayer → Ident → Option String
  | [], _ => none
  | .bind n m emitted :: rest, i =>
    if i.name == n && i.mark == m then some emitted else lookupVal rest i
  | .alias m defEnv :: rest, i =>
    if i.mark == m then
      match lookupVal defEnv {i with mark := i.source, source := i.source} with
      | some emitted => some emitted
      | none => lookupVal rest i
    else
      lookupVal rest i

/-- `literal-binding-key`: both unbound, or the same emitted binding. -/
def literalMatch (pat use : Ident) (defEnv useEnv : List VLayer) : Bool :=
  pat.name == use.name && lookupVal defEnv pat == lookupVal useEnv use

mutual

def matchPat (lits : List Ident) (defEnv useEnv : List VLayer) (pat input : Syn) :
    Option (List (String × Syn)) :=
  match pat, input with
  | .id i, captured =>
    if i.name == "_" && !isLiteral i lits then some []
    else if isLiteral i lits then
      match captured with
      | .id u => if literalMatch i u defEnv useEnv then some [] else none
      | _ => none
    else some [(i.name, captured)]
  | .int n, .int m => if n == m then some [] else none
  | .str a, .str b => if a == b then some [] else none
  | .bool a, .bool b => if a == b then some [] else none
  | .nil, .nil => some []
  | .vec ps, .vec xs => matchPats lits defEnv useEnv ps xs
  | .cons ph pt, .cons ih it =>
    match matchPat lits defEnv useEnv ph ih, matchPat lits defEnv useEnv pt it with
    | some a, some b => some (a ++ b)
    | _, _ => none
  | _, _ => none
termination_by sizeOf pat

def matchPats (lits : List Ident) (defEnv useEnv : List VLayer) :
    List Syn → List Syn → Option (List (String × Syn))
  | [], [] => some []
  | p :: ps, i :: is =>
    match matchPat lits defEnv useEnv p i, matchPats lits defEnv useEnv ps is with
    | some a, some b => some (a ++ b)
    | _, _ => none
  | _, _ => none
termination_by ps => sizeOf ps

end

def lookupMac : List MLayer → Ident → Option Mac
  | [], _ => none
  | .bind n m mac :: rest, i =>
    if i.name == n && i.mark == m then some mac else lookupMac rest i
  | .alias m defEnv :: rest, i =>
    if i.mark == m then
      match lookupMac defEnv {i with mark := i.source, source := i.source} with
      | some mac => some mac
      | none => lookupMac rest i
    else
      lookupMac rest i

def withAlias (mark : Nat) (defEnv useEnv : List VLayer) : List VLayer :=
  if defEnv.isEmpty then useEnv else .alias mark defEnv :: useEnv

def withMacAlias (mark : Nat) (defEnv useEnv : List MLayer) : List MLayer :=
  if defEnv.isEmpty then useEnv else .alias mark defEnv :: useEnv

def resolveName (val : List VLayer) (i : Ident) : String :=
  match lookupVal val i with
  | some emitted => emitted
  | none => i.name

def formalsOf : List Syn → Except String (List Ident)
  | [] => .ok []
  | .id i :: rest =>
    match formalsOf rest with
    | .error e => .error e
    | .ok is => .ok (i :: is)
  | _ => .error "formal name must be an identifier"

def bindFresh (g : Gen) (ids : List Ident) (_val : List VLayer) :
    Except String (Gen × List VLayer × List String) :=
  match ids with
  | [] => .ok (g, [], [])
  | i :: rest =>
    let (g1, emitted) := freshVar g i.name
    match bindFresh g1 rest _val with
    | .error e => .error e
    | .ok (g2, ext, names) =>
      .ok (g2, .bind i.name i.mark emitted :: ext, emitted :: names)

def splitBindings : List Syn → Except String (List Ident × List Syn)
  | [] => .ok ([], [])
  | binding :: rest =>
    match synList binding with
    | .ok [.id i, init] =>
      match splitBindings rest with
      | .error e => .error e
      | .ok (is, inits) => .ok (i :: is, init :: inits)
    | .ok _ => .error "malformed binding"
    | .error e => .error e

def lst : List Syn → Syn
  | [] => .nil
  | s :: ss => .cons s (lst ss)

def mentionsEllipsis : Syn → Bool
  | .id i => i.name == "..."
  | .cons a b => mentionsEllipsis a || mentionsEllipsis b
  | .vec xs => xs.any mentionsEllipsis
  | _ => false

def transcribe (g : Gen) (clauses : List Clause) (useTail : Syn)
    (defEnv useEnv : List VLayer) : Except String (Gen × Nat × Syn) :=
  match clauses with
  | [] => .error "macro use does not match any syntax rule"
  | c :: rest =>
    if mentionsEllipsis c.pat then
      .error "ellipsis is not supported"
    else
      match matchPat c.literals defEnv useEnv c.pat useTail with
      | none => transcribe g rest useTail defEnv useEnv
      | some binds =>
        let (g1, mark) := freshMark g
        match clone (patternVars c.literals c.pat) binds mark c.template with
        | .error e => .error e
        | .ok body => .ok (g1, mark, body)

mutual

def expand (fuel : Nat) (g : Gen) (val : List VLayer) (mac : List MLayer)
    (s : Syn) : Except String (Gen × Form) :=
  match fuel with
  | 0 => .error "fuel"
  | fuel + 1 =>
    match s with
    | .int n => .ok (g, .core (.lit (.int n)))
    | .bool b => .ok (g, .core (.lit (.bool b)))
    | .str _ => .error "string is not an expression"
    | .vec _ => .error "vector is not an expression"
    | .nil => .error "empty expression"
    | .id i => .ok (g, .core (.var (resolveName val i)))
    | .cons _ _ =>
      match synList s with
      | .error e => .error e
      | .ok [] => .error "empty expression"
      | .ok (.id head :: args) =>
        match lookupVal val head with
        | some _ => expandApp fuel g val mac s
        | none =>
          match lookupMac mac head with
          | some (.core name) => expandCore fuel g val mac name args
          | some (.rules clauses defVal defMac) =>
            match transcribe g clauses (lst args) defVal val with
            | .error e => .error e
            | .ok (g1, mark, body) =>
              expand fuel g1 (withAlias mark defVal val)
                (withMacAlias mark defMac mac) body
          | none => expandApp fuel g val mac s
      | .ok _ => expandApp fuel g val mac s
termination_by fuel

def expandApp (fuel : Nat) (g : Gen) (val : List VLayer) (mac : List MLayer)
    (s : Syn) : Except String (Gen × Form) :=
  match fuel with
  | 0 => .error "fuel"
  | fuel + 1 =>
    match synList s with
    | .error e => .error e
    | .ok [] => .error "empty application"
    | .ok (fn :: args) =>
      match expand fuel g val mac fn with
      | .error e => .error e
      | .ok (g1, f) =>
        match expandAll fuel g1 val mac args with
        | .error e => .error e
        | .ok (g2, es) =>
          match assemble f es with
          | .error e => .error e
          | .ok form => .ok (g2, form)
termination_by fuel

def expandAll (fuel : Nat) (g : Gen) (val : List VLayer) (mac : List MLayer)
    (ss : List Syn) : Except String (Gen × List Form) :=
  match fuel with
  | 0 => .error "fuel"
  | fuel + 1 =>
    match ss with
    | [] => .ok (g, [])
    | s :: rest =>
      match expand fuel g val mac s with
      | .error e => .error e
      | .ok (g1, e) =>
        match expandAll fuel g1 val mac rest with
        | .error e => .error e
        | .ok (g2, es) => .ok (g2, e :: es)
termination_by fuel

def expandSeq (fuel : Nat) (g : Gen) (val : List VLayer) (mac : List MLayer)
    (body : List Syn) : Except String (Gen × Form) :=
  match fuel with
  | 0 => .error "fuel"
  | fuel + 1 =>
    match body with
    | [] => .error "binding form needs a body"
    | [s] => expand fuel g val mac s
    | ss =>
      match expandAll fuel g val mac ss with
      | .error e => .error e
      | .ok (g1, fs) =>
        match needCores fs with
        | .error e => .error e
        | .ok es => .ok (g1, .core (.begin es))
termination_by fuel

def expandCore (fuel : Nat) (g : Gen) (val : List VLayer) (mac : List MLayer)
    (name : String) (args : List Syn) : Except String (Gen × Form) :=
  match fuel with
  | 0 => .error "fuel"
  | fuel + 1 =>
    match name, args with
    | "if", [t, c, a] =>
      match expand fuel g val mac t with
      | .error e => .error e
      | .ok (g1, te) =>
        match expand fuel g1 val mac c with
        | .error e => .error e
        | .ok (g2, ce) =>
          match expand fuel g2 val mac a with
          | .error e => .error e
          | .ok (g3, ae) =>
            match needCore te, needCore ce, needCore ae with
            | .ok te, .ok ce, .ok ae => .ok (g3, .core (.ife te ce ae))
            | .error e, _, _ => .error e
            | _, .error e, _ => .error e
            | _, _, .error e => .error e
    | "if", _ => .error "if needs a test and two branches"
    | "begin", body => expandSeq fuel g val mac body
    | "set!", [.id i, value] =>
      match expand fuel g val mac value with
      | .error e => .error e
      | .ok (g1, ve) =>
        match needCore ve with
        | .error e => .error e
        | .ok ve => .ok (g1, .core (.set (resolveName val i) ve))
    | "set!", _ => .error "set! needs an identifier"
    | "lambda", formal :: bodies =>
      match synList formal with
      | .error e => .error e
      | .ok ids =>
        match formalsOf ids with
        | .error e => .error e
        | .ok names =>
          match bindFresh g names val with
          | .error e => .error e
          | .ok (g1, ext, emitted) =>
            match expandSeq fuel g1 (ext ++ val) mac bodies with
            | .error e => .error e
            | .ok (g2, be) =>
              match needCore be with
              | .error e => .error e
              | .ok be => .ok (g2, .core (.lam emitted be))
    | "lambda", _ => .error "lambda needs formals"
    | "let", [] => .error "binding form needs bindings"
    | "let", bindings :: body =>
      match synList bindings with
      | .error e => .error e
      | .ok pairs =>
        match splitBindings pairs with
        | .error e => .error e
        | .ok (ids, inits) =>
          match expandAll fuel g val mac inits with
          | .error e => .error e
          | .ok (g1, ies) =>
            match bindFresh g1 ids val with
            | .error e => .error e
            | .ok (g2, ext, emitted) =>
              match expandSeq fuel g2 (ext ++ val) mac body with
              | .error e => .error e
              | .ok (g3, be) =>
                match needCores ies, needCore be with
                | .ok ies, .ok be =>
                  .ok (g3, .core (.letb (List.zip emitted ies) be))
                | .error e, _ => .error e
                | _, .error e => .error e
    | "quote", [d] =>
      match d with
      | .int n => .ok (g, .core (.lit (.int n)))
      | .bool b => .ok (g, .core (.lit (.bool b)))
      | _ =>
        match synDatum d with
        | some datum => .ok (g, .quote datum)
        | none => .error "unsupported quote"
    | "quote", _ => .error "quote needs one datum"
    | _, _ => .error "unsupported core form"
termination_by fuel

end

def id0 (name : String) : Syn :=
  .id {name := name, mark := 0, source := 0}

def coreMac : List MLayer :=
  [.bind "if" 0 (.core "if"),
   .bind "let" 0 (.core "let"),
   .bind "begin" 0 (.core "begin"),
   .bind "set!" 0 (.core "set!"),
   .bind "lambda" 0 (.core "lambda"),
   .bind "quote" 0 (.core "quote")]

def swapTemplate : Syn :=
  lst [id0 "let",
    lst [lst [id0 "temporary", id0 "left"]],
    lst [id0 "set!", id0 "left", id0 "right"],
    lst [id0 "set!", id0 "right", id0 "temporary"]]

def addTemplate : Syn :=
  lst [id0 "+", id0 "helper", id0 "value"]

def chooseTemplate : Syn :=
  lst [id0 "if", id0 "test", id0 "consequent", id0 "alternate"]

def rule (pat template : Syn) : Clause :=
  {literals := [], pat, template}

def elseLit : Ident := {name := "else", mark := 0, source := 0}

def basicMacros : List MLayer :=
  [.bind "swap-fixed!" 0
      (.rules [rule (lst [id0 "left", id0 "right"]) swapTemplate] [] coreMac),
   .bind "add-helper" 0
      (.rules [rule (lst [id0 "value"]) addTemplate]
        [.bind "helper" 0 "helper"] coreMac),
   .bind "choose" 0
      (.rules [rule (lst [id0 "test", id0 "consequent", id0 "alternate"])
          chooseTemplate] [] coreMac),
   .bind "literal-choice" 0
      (.rules
        [{literals := [elseLit], pat := lst [id0 "else", id0 "value"],
          template := id0 "value"},
         {literals := [elseLit], pat := lst [id0 "other", id0 "value"],
          template := .int 0}] [] coreMac),
   .bind "ordered" 0
      (.rules [rule (lst [.int 1]) (.int 11),
          rule (lst [id0 "value"]) (.int 22)] [] coreMac),
   .bind "ignore-first" 0
      (.rules [rule (lst [id0 "_", id0 "value"]) (id0 "value")] [] coreMac),
   .bind "improper-tail" 0
      (.rules [rule (.cons (id0 "first") (id0 "rest"))
          (lst [id0 "quote", id0 "rest"])] [] coreMac),
   .bind "vector-sum" 0
      (.rules [rule (lst [.vec [id0 "left", id0 "right"]])
          (lst [id0 "+", id0 "left", id0 "right"])] [] coreMac),
   .bind "string-pattern" 0
      (.rules [rule (lst [.str "ok"]) (.int 42),
          rule (lst [id0 "value"]) (.int 0)] [] coreMac)]
    ++ coreMac

def startGen : Gen := {nextMark := 1, nextVar := 0}

def swapUse : Syn :=
  lst [id0 "let",
    lst [lst [id0 "temporary", .int 100],
      lst [id0 "left", .int 20],
      lst [id0 "right", .int 22]],
    lst [id0 "swap-fixed!", id0 "left", id0 "right"],
    lst [id0 "+",
      lst [id0 "+", id0 "left", id0 "right"],
      id0 "temporary"]]

def addUse : Syn :=
  lst [id0 "let",
    lst [lst [id0 "helper", .int 1]],
    lst [id0 "add-helper", .int 2]]

def chooseUse : Syn :=
  lst [id0 "let",
    lst [lst [id0 "if",
      lst [id0 "lambda", lst [id0 "value"],
        lst [id0 "+", id0 "value", .int 1]]]],
    lst [id0 "+",
      lst [id0 "if", .int 40],
      lst [id0 "choose", .bool true, .int 1, .int 0]]]

def chooseOnly : Syn :=
  lst [id0 "choose", .bool true, .int 1, .int 0]

def literalUse : Syn :=
  lst [id0 "literal-choice", id0 "else", .int 9]

def literalShadow : Syn :=
  lst [id0 "let",
    lst [lst [id0 "else", .bool true]],
    lst [id0 "literal-choice", id0 "else", .int 9]]

def orderedUse : Syn :=
  lst [id0 "+",
    lst [id0 "ordered", .int 1],
    lst [id0 "ordered", .int 7]]

def ignoreUse : Syn :=
  lst [id0 "ignore-first", .int 9, .int 42]

def improperUse : Syn :=
  lst [id0 "car",
    lst [id0 "improper-tail", .int 1, .int 42, .int 3]]

def vectorUse : Syn :=
  lst [id0 "vector-sum", .vec [.int 20, .int 22]]

def stringUse : Syn :=
  lst [id0 "string-pattern", .str "ok"]

def dotsMacros : List MLayer :=
  [.bind "dots" 0
      (.rules [rule (lst [id0 "x", id0 "..."]) (id0 "x")] [] coreMac)]
    ++ coreMac

def dotsUse : Syn :=
  lst [id0 "dots", .int 1, .int 2]

def plusEnv : List V := [.prim .add]
def plusRho : Env := [("+", 0)]
def helperEnv : List V := [.prim .add, .base (.int 40)]
def helperRho : Env := [("+", 0), ("helper", 1)]

def evalExpanded (fuel : Nat) (σ : List V) (ρ : Env)
    (e : Except String (Gen × Form)) : Option Int :=
  match e with
  | .ok (_, form) =>
    match evalF fuel σ ρ [] [] form with
    | .ok ([.base (.int n)], _, _) => some n
    | .ok ([.datum (.int n)], _, _) => some n
    | _ => none
  | .error _ => none

def isCoreIf : Except String (Gen × Form) → Bool
  | .ok (_, .core (.ife (.lit (.bool true)) (.lit (.int 1)) (.lit (.int 0)))) =>
    true
  | _ => false

theorem introduced_temporary_is_not_captured :
    evalExpanded 48 plusEnv plusRho
        (expand 40 startGen [] basicMacros swapUse) = some 142 := by
  native_decide

theorem free_identifier_uses_the_definition_site :
    evalExpanded 48 helperEnv helperRho
        (expand 40 startGen [] basicMacros addUse) = some 42 := by
  native_decide

theorem introduced_if_is_not_captured :
    evalExpanded 48 plusEnv plusRho
        (expand 40 startGen [] basicMacros chooseUse) = some 42 := by
  native_decide

theorem choose_transcribes_to_core_if :
    isCoreIf (expand 20 startGen [] basicMacros chooseOnly) = true := by
  native_decide

theorem literal_else_matches_when_unbound :
    evalExpanded 48 [] []
        (expand 40 startGen [] basicMacros literalUse) = some 9 := by
  native_decide

theorem bound_else_misses_the_literal :
    evalExpanded 48 [] []
        (expand 40 startGen [] basicMacros literalShadow) = some 0 := by
  native_decide

theorem first_matching_clause_wins :
    evalExpanded 48 plusEnv plusRho
        (expand 40 startGen [] basicMacros orderedUse) = some 33 := by
  native_decide

theorem wildcard_does_not_bind :
    evalExpanded 48 [] []
        (expand 40 startGen [] basicMacros ignoreUse) = some 42 := by
  native_decide

theorem improper_tail_is_the_rest_of_the_list :
    evalExpanded 48 [] []
        (expand 40 startGen [] basicMacros improperUse) = some 42 := by
  native_decide

theorem vector_pattern_matches_elementwise :
    evalExpanded 48 plusEnv plusRho
        (expand 40 startGen [] basicMacros vectorUse) = some 42 := by
  native_decide

theorem string_constant_matches_only_itself :
    evalExpanded 48 [] []
        (expand 40 startGen [] basicMacros stringUse) = some 42 := by
  native_decide

def expandErr (e : Except String (Gen × Form)) : String :=
  match e with
  | .error m => m
  | .ok _ => ""

theorem ellipsis_is_rejected :
    expandErr (expand 20 startGen [] dotsMacros dotsUse) =
      "ellipsis is not supported" := by
  native_decide

end NplFormal.Core
