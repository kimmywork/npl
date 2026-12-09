import Lean.Data.Json
import NplFormal.Runtime.GcStw
import NplFormal.Runtime.NetPoller
import NplFormal.Runtime.SchedWakeup

/-!
# `npl-trace-check`: C Runtime Trace Conformance Checker

Consumes JSONL trace files produced by C runtime stress tests compiled with
`-DNPL_MODEL_TRACE=1` (format:
`{"model":"...","tid":N,"event":"...","before":"...","after":"..."}`)
and replays every transition against retained abstract state for the Lean 4
runtime state machine models (`GcStw`, `NetPoller`, `SchedWakeup`).
-/

open Lean
open NplFormal.Runtime.GcStw
open NplFormal.Runtime.NetPoller
open NplFormal.Runtime.SchedWakeup

namespace NplTraceCheck

structure TraceRecord where
  model : String
  tid : Nat
  event : String
  before : String
  after : String

def getStrField (j : Json) (k : String) : Except String String :=
  match j.getObjVal? k with
  | .ok (.str s) => .ok s
  | .ok _ => .error s!"field '{k}' must be a JSON string"
  | .error e => .error s!"missing field '{k}': {e}"

def getNatField (j : Json) (k : String) : Except String Nat :=
  match j.getObjVal? k with
  | .ok (.num n) =>
    if n.exponent == 0 && n.mantissa >= 0 then
      .ok n.mantissa.toNat
    else
      .error s!"field '{k}' must be a non-negative integer"
  | .ok _ => .error s!"field '{k}' must be a JSON number"
  | .error e => .error s!"missing field '{k}': {e}"

def parseLine (line : String) : Except String TraceRecord := do
  let j ← Json.parse line
  let model ← getStrField j "model"
  let tid ← getNatField j "tid"
  let event ← getStrField j "event"
  let before ← getStrField j "before"
  let after ← getStrField j "after"
  .ok { model, tid, event, before, after }

structure ReplayState where
  gcWorld : String := "running"
  pollerReady : Bool := false
  schedQueueLen : Nat := 0
  schedCarriers : List (Nat × String) := []

def carrierGet (cs : List (Nat × String)) (tid : Nat) : String :=
  match cs.find? (fun p => p.1 == tid) with
  | some (_, st) => st
  | none => "running"

def carrierSet (cs : List (Nat × String)) (tid : Nat) (st : String) : List (Nat × String) :=
  (tid, st) :: cs.filter (fun p => p.1 != tid)

def stepGc (st : ReplayState) (r : TraceRecord) : Except String ReplayState := do
  if !gcTraceEventValid r.event r.before r.after then
    throw s!"invalid gc_stw transition: event={r.event} {r.before} -> {r.after}"
  match r.event with
  | "request_stop" =>
    if st.gcWorld != "running" then
      throw s!"gc_stw request_stop invalid in world phase '{st.gcWorld}'"
    .ok { st with gcWorld := "stopping" }
  | "stw_achieved" =>
    if st.gcWorld != "stopping" then
      throw s!"gc_stw stw_achieved invalid in world phase '{st.gcWorld}'"
    .ok { st with gcWorld := "stw" }
  | "resume_world" =>
    if st.gcWorld != "stw" then
      throw s!"gc_stw resume_world invalid in world phase '{st.gcWorld}'"
    .ok { st with gcWorld := "running" }
  | _ => .ok st

def stepNet (st : ReplayState) (r : TraceRecord) : Except String ReplayState := do
  if !netTraceEventValid r.event r.before r.after then
    throw s!"invalid net_poller transition: event={r.event} {r.before} -> {r.after}"
  match r.event with
  | "poller_init" => .ok { st with pollerReady := true }
  | "poller_shutdown" => .ok { st with pollerReady := false }
  | _ => .ok st

def stepSched (st : ReplayState) (r : TraceRecord) : Except String ReplayState := do
  let cur := carrierGet st.schedCarriers r.tid
  match r.event with
  | "push_local" =>
    if !schedTraceEventValid r.event r.before r.after then
      throw s!"invalid sched_wakeup push_local: {r.before} -> {r.after}"
    .ok { st with schedQueueLen := st.schedQueueLen + 1 }
  | "pop_local" =>
    if st.schedQueueLen == 0 then
      throw s!"sched_wakeup pop_local underflow (queueLen=0)"
    .ok { st with schedQueueLen := st.schedQueueLen - 1 }
  | "announce_park" =>
    if !schedTraceEventValid r.event r.before r.after then
      throw s!"invalid sched_wakeup announce_park: {r.before} -> {r.after}"
    if cur != "running" then
      throw s!"sched_wakeup announce_park for carrier {r.tid} in state '{cur}'"
    .ok { st with schedCarriers := carrierSet st.schedCarriers r.tid "announced_park" }
  | "commit_park" =>
    if !schedTraceEventValid r.event r.before r.after then
      throw s!"invalid sched_wakeup commit_park: {r.before} -> {r.after}"
    if cur != "announced_park" then
      throw s!"sched_wakeup commit_park for carrier {r.tid} in state '{cur}'"
    if st.schedQueueLen != 0 then
      throw s!"sched_wakeup commit_park violated SchedStep.commitPark guard (queueLen={st.schedQueueLen} != 0)"
    .ok { st with schedCarriers := carrierSet st.schedCarriers r.tid "parked" }
  | "recheck_abort" =>
    if !schedTraceEventValid r.event r.before r.after then
      throw s!"invalid sched_wakeup recheck_abort: {r.before} -> {r.after}"
    if cur != "announced_park" then
      throw s!"sched_wakeup recheck_abort for carrier {r.tid} in state '{cur}'"
    .ok { st with schedCarriers := carrierSet st.schedCarriers r.tid "running" }
  | "wake_carrier" =>
    if !schedTraceEventValid r.event r.before r.after then
      throw s!"invalid sched_wakeup wake_carrier: {r.before} -> {r.after}"
    if cur != "parked" then
      throw s!"sched_wakeup wake_carrier for carrier {r.tid} in state '{cur}'"
    .ok { st with schedCarriers := carrierSet st.schedCarriers r.tid "running" }
  | _ =>
    throw s!"invalid sched_wakeup event '{r.event}'"

def replayLine (st : ReplayState) (line : String) : Except String (String × ReplayState) := do
  let r ← parseLine line
  match r.model with
  | "gc_stw" => return ("gc_stw", ← stepGc st r)
  | "net_poller" => return ("net_poller", ← stepNet st r)
  | "sched_wakeup" => return ("sched_wakeup", ← stepSched st r)
  | m => throw s!"unknown model '{m}'"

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
    let mut st : NplTraceCheck.ReplayState := {}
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
      match NplTraceCheck.replayLine st line with
      | .ok ("gc_stw", st') => st := st'; g := g + 1
      | .ok ("net_poller", st') => st := st'; n := n + 1
      | .ok ("sched_wakeup", st') => st := st'; sc := sc + 1
      | .ok (_, st') => st := st'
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
