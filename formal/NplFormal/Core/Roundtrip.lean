import NplFormal.Core.Syntax

set_option linter.unusedSimpArgs false

namespace NplFormal.Core

@[simp] theorem Code.ofInt_100 : Code.ofInt? 100 = some .symbol := by rfl
@[simp] theorem Code.ofInt_108 : Code.ofInt? 108 = some .boolTrue := by rfl
@[simp] theorem Code.ofInt_109 : Code.ofInt? 109 = some .boolFalse := by rfl
@[simp] theorem Code.ofInt_110 : Code.ofInt? 110 = some .unspecified := by rfl
@[simp] theorem Code.ofInt_212 : Code.ofInt? 212 = some .lambda := by rfl
@[simp] theorem Code.ofInt_213 : Code.ofInt? 213 = some .ite := by rfl
@[simp] theorem Code.ofInt_214 : Code.ofInt? 214 = some .letb := by rfl
@[simp] theorem Code.ofInt_216 : Code.ofInt? 216 = some .begin := by rfl
@[simp] theorem Code.ofInt_217 : Code.ofInt? 217 = some .setb := by rfl

theorem encode_numeric_operator (n : Int) (args : List Expr) :
    encode (.app (.lit (.int n)) args) = .error .numericOperator := by
  simp [encode, encodeLit, Node.isNum]

theorem decode_letrec_unsupported :
    decode (tag (Code.value .letrec) .nil) =
      .error (.unsupportedTag (Code.value .letrec)) := by
  simp [decode, decodeCons, decodeTagged, tag, Code.ofInt_value]

theorem decode_encodeNames (ps : List Name) :
    decodeNames (encodeNames ps) = .ok ps := by
  induction ps with
  | nil => simp [encodeNames, decodeNames]
  | cons x xs ih =>
    simp [encodeNames, encodeVar, tag, decodeNames, Code.ofInt_value, ih]

theorem decode_application {f spine : Node} {fn : Expr} {args : List Expr}
    (hnum : f.isNum = false) (hf : decode f = .ok fn)
    (hs : decodeList spine = .ok args) :
    decode (.cons f spine) = .ok (.app fn args) := by
  cases f with
  | num _ => simp [Node.isNum] at hnum
  | nil => simp [decode] at hf
  | str _ => simp [decode] at hf
  | cons _ _ => simp [decode, decodeCons, hf, hs]

mutual

theorem expr_round (e : Expr) (n : Node) (h : encode e = .ok n) :
    decode n = .ok e := by
  cases e with
  | lit l =>
    cases l with
    | bool b =>
      cases b <;> simp [encode, encodeLit, decode, decodeCons, decodeTagged, tag,
        Code.value, Code.ofInt_value] at h ⊢ <;> (subst h; simp [decode, decodeCons,
        decodeTagged, Code.value, Code.ofInt_value])
    | unspecified =>
      simp [encode, encodeLit, decode, decodeCons, decodeTagged, tag,
        Code.value, Code.ofInt_value] at h ⊢
      subst h
      simp [decode, decodeCons, decodeTagged, Code.value, Code.ofInt_value]
    | int k =>
      simp [encode, encodeLit] at h
      subst h
      simp [decode]
  | var x =>
    simp [encode, decode, decodeCons, decodeTagged, encodeVar, tag,
      Code.value, Code.ofInt_value] at h ⊢
    subst h
    simp [decode, decodeCons, decodeTagged, Code.value, Code.ofInt_value]
  | lam ps body =>
    cases hb : encode body with
    | error err =>
      simp [encode, hb] at h
    | ok b =>
      simp [encode, hb] at h
      subst h
      simp [decode, decodeCons, decodeTagged, tag, Code.ofInt_value, decode_encodeNames,
        expr_round body b hb]
  | app fn args =>
    cases hf : encode fn with
    | error err =>
      simp [encode, hf] at h
    | ok f =>
      cases hnum : f.isNum with
      | true =>
        simp [encode, hf, hnum] at h
      | false =>
        cases hs : encodeExprs args with
        | error err =>
          simp [encode, hf, hnum, hs] at h
        | ok spine =>
          simp [encode, hf, hnum, hs] at h
          subst h
          exact decode_application hnum (expr_round fn f hf) (exprs_round args spine hs)
  | ife t c a =>
    cases ht : encode t with
    | error err =>
      simp [encode, ht] at h
    | ok tn =>
      cases hc : encode c with
      | error err =>
        simp [encode, ht, hc] at h
      | ok cn =>
        cases ha : encode a with
        | error err =>
          simp [encode, ht, hc, ha] at h
        | ok an =>
          simp [encode, ht, hc, ha] at h
          subst h
          simp [decode, decodeCons, decodeTagged, tag, Code.ofInt_value,
            expr_round t tn ht, expr_round c cn hc, expr_round a an ha]
  | begin es =>
    cases hs : encodeExprs es with
    | error err =>
      simp [encode, hs] at h
    | ok spine =>
      simp [encode, hs] at h
      subst h
      simp [decode, decodeCons, tag, Code.value]
      unfold decodeTagged
      simp [Code.ofInt_216, exprs_round es spine hs]
  | letb bs body =>
    cases hbs : encodeBindings bs with
    | error err =>
      simp [encode, hbs] at h
    | ok bnode =>
      cases hb : encode body with
      | error err =>
        simp [encode, hbs, hb] at h
      | ok bn =>
        simp [encode, hbs, hb] at h
        subst h
        simp [decode, decodeCons, decodeTagged, tag, Code.ofInt_value,
          bindings_round bs bnode hbs, expr_round body bn hb]
  | set x value =>
    cases he : encode value with
    | error err =>
      simp [encode, he] at h
    | ok en =>
      simp [encode, he] at h
      subst h
      simp [decode, decodeCons, tag, Code.value, encodeVar]
      unfold decodeTagged
      simp [Code.ofInt_217, Code.ofInt_100, expr_round value en he]
termination_by exprSize e
decreasing_by
  all_goals (subst_vars; simp [exprSize, exprsSize, bindingsSize] at *)
  all_goals (try omega)

theorem exprs_round (es : List Expr) (n : Node) (h : encodeExprs es = .ok n) :
    decodeList n = .ok es := by
  cases es with
  | nil =>
    simp [encodeExprs] at h
    subst h
    simp [decodeList]
  | cons e es =>
    cases he : encode e with
    | error err =>
      simp [encodeExprs, he] at h
    | ok ne =>
      cases hes : encodeExprs es with
      | error err =>
        simp [encodeExprs, he, hes] at h
      | ok ns =>
        simp [encodeExprs, he, hes] at h
        subst h
        simp [decodeList, expr_round e ne he, exprs_round es ns hes]
termination_by exprsSize es
decreasing_by
  all_goals (subst_vars; simp [exprSize, exprsSize, bindingsSize] at *)
  all_goals (try omega)

theorem bindings_round (bs : List (Name × Expr)) (n : Node)
    (h : encodeBindings bs = .ok n) : decodeBindings n = .ok bs := by
  cases bs with
  | nil =>
    simp [encodeBindings] at h
    subst h
    simp [decodeBindings]
  | cons b rest =>
    cases b with
    | mk x e =>
      cases he : encode e with
      | error err =>
        simp [encodeBindings, he] at h
      | ok en =>
        cases hr : encodeBindings rest with
        | error err =>
          simp [encodeBindings, he, hr] at h
        | ok rn =>
          simp [encodeBindings, he, hr] at h
          subst h
          simp [decodeBindings, encodeVar, tag, Code.value,
            expr_round e en he, bindings_round rest rn hr]
termination_by bindingsSize bs
decreasing_by
  all_goals (subst_vars; simp [exprSize, exprsSize, bindingsSize] at *)
  all_goals (try omega)

end

theorem decode_encode {e : Expr} {n : Node} (h : encode e = .ok n) :
    decode n = .ok e :=
  expr_round e n h

end NplFormal.Core
