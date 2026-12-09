import NplFormal.Runtime.GcStw
import NplFormal.Runtime.NetPoller
import NplFormal.Runtime.SchedWakeup

/-!
# `npl-trace-check`: C Runtime Trace Conformance Checker

Consumes JSONL trace files produced by C runtime stress tests compiled with
`-DNPL_MODEL_TRACE=1` (format:
`{"model":"...","tid":N,"event":"...","before":"...","after":"..."}`)
and validates every transition against the Lean 4 runtime state machine models
(`GcStw`, `NetPoller`, `SchedWakeup`).
-/

open NplFormal.Runtime.GcStw
open NplFormal.Runtime.NetPoller
open NplFormal.Runtime.SchedWakeup

namespace NplTraceCheck

/-- Extract a JSON string field value `"key":"value"` from a flat JSONL line. -/
def extractJsonStr (line key : String) : Option String :=
  let needle := "\"" ++ key ++ "\":\""
  match line.splitOn needle with
  | _ :: rest :: _ =>
    match rest.splitOn "\"" with
    | val :: _ => some val
    | [] => none
  | _ => none

def optOrErr {α : Type} (o : Option α) (msg : String) : Except String α :=
  match o with
  | some v => .ok v
  | none => .error msg

def validateLine (line : String) : Except String String := do
  let model ← optOrErr (extractJsonStr line "model") "missing model field"
  let event ← optOrErr (extractJsonStr line "event") "missing event field"
  let before ← optOrErr (extractJsonStr line "before") "missing before field"
  let after ← optOrErr (extractJsonStr line "after") "missing after field"
  let ok := match model with
    | "gc_stw" => gcTraceEventValid event before after
    | "net_poller" => netTraceEventValid event before after
    | "sched_wakeup" => schedTraceEventValid event before after
    | _ => false
  if ok then
    .ok model
  else
    .error s!"invalid transition for model={model}: event={event} {before} -> {after}"

def trimLine (s : String) : String :=
  let cs := s.toList.dropWhile (fun c => c == ' ' || c == '\t' || c == '\r' || c == '\n')
  let cs' := cs.reverse.dropWhile (fun c => c == ' ' || c == '\t' || c == '\r' || c == '\n')
  String.ofList cs'.reverse

end NplTraceCheck

def main (args : List String) : IO UInt32 := do
  let mut total : Nat := 0
  let mut gcCount : Nat := 0
  let mut netCount : Nat := 0
  let mut schedCount : Nat := 0
  let mut failures : Nat := 0

  let processText (src : String) (text : String) : IO (Nat × Nat × Nat × Nat × Nat) := do
    let mut t := 0
    let mut g := 0
    let mut n := 0
    let mut sc := 0
    let mut f := 0
    let mut lineNo : Nat := 0
    for raw in text.splitOn "\n" do
      lineNo := lineNo + 1
      let line := NplTraceCheck.trimLine raw
      if line.isEmpty then continue
      t := t + 1
      match NplTraceCheck.validateLine line with
      | .ok "gc_stw" => g := g + 1
      | .ok "net_poller" => n := n + 1
      | .ok "sched_wakeup" => sc := sc + 1
      | .ok _ => pure ()
      | .error err =>
        if f < 10 then
          IO.eprintln s!"TRACE FAIL {src}:{lineNo}: {err}"
        f := f + 1
    return (t, g, n, sc, f)

  if args.isEmpty then
    let stdin ← IO.getStdin
    let text ← stdin.readToEnd
    let (t, g, n, sc, f) ← processText "<stdin>" text
    total := t; gcCount := g; netCount := n; schedCount := sc; failures := f
  else
    for path in args do
      let text ← IO.FS.readFile path
      let (t, g, n, sc, f) ← processText path text
      total := total + t
      gcCount := gcCount + g
      netCount := netCount + n
      schedCount := schedCount + sc
      failures := failures + f

  if failures > 0 then
    IO.eprintln s!"npl-trace-check: FAIL ({failures}/{total} transitions violated Lean model)"
    return 1
  if total == 0 then
    IO.eprintln "npl-trace-check: FAIL (0 trace events read)"
    return 1
  IO.println s!"npl-trace-check: PASS ({total} transitions verified: gc_stw={gcCount}, net_poller={netCount}, sched_wakeup={schedCount})"
  return 0
