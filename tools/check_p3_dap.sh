#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NPLC="${NPLC:-$ROOT/build/bin/nplc}"

if [ ! -x "$NPLC" ]; then
  echo "error: build/bin/nplc must exist" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/dap_target.scm" << 'EOF'
(import (scheme base) (scheme write) (npl thread virtual))

(define (inner x)
  (+ x 10))

(define (outer n)
  (let loop ((i 0) (acc 0))
    (if (= i n)
        acc
        (loop (+ i 1) (+ acc (inner i))))))

(define vt
  (virtual-thread-start!
    (make-virtual-thread
      (lambda ()
        (virtual-thread-sleep! 0.05)
        42)
      "worker-vt")))

(define (finish value) (display value))

(display (outer 5))
(display ":")
(finish (virtual-thread-join! vt))
(newline)
EOF

"$NPLC" -o "$WORK/dap_target" "$WORK/dap_target.scm"

cat > "$WORK/raise.scm" <<'EOF'
(import (scheme base))
(raise 42)
EOF
"$NPLC" -o "$WORK/raise" "$WORK/raise.scm"
"${CC:-cc}" -std=c99 -I"$ROOT/runtime" "$ROOT/tests/runtime/dap_transport_test.c" \
  "$ROOT/runtime/standalone-slots.c" "$(dirname "$NPLC")/../runtime/libnpl_runtime.a" \
  -lpthread -ldl -lm -o "$WORK/transport"
"$WORK/transport" frames

python3 - "$WORK/dap_target" "$WORK/dap_target.scm" << 'PYEOF'
import json, os, socket, subprocess, sys

exe, src = sys.argv[1], sys.argv[2]
env = os.environ.copy()
env["NPL_DAP_PORT"] = "0"
env["NPL_DAP_WAIT"] = "1"

def start_tcp(path):
    proc = subprocess.Popen([path], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True)
    line = proc.stderr.readline().strip()
    assert line.startswith("NPL_DAP_LISTENING="), line
    port = int(line.split("=")[1])
    sock = socket.create_connection(("127.0.0.1", port), timeout=10.0)
    return proc, sock, sock.makefile("rb")

proc, sock, sock_f = start_tcp(exe)
seq = 1

def send_req(cmd, args=None):
    global seq
    msg = {"seq": seq, "type": "request", "command": cmd}
    if args is not None:
        msg["arguments"] = args
    seq += 1
    raw = json.dumps(msg).encode("utf-8")
    hdr = f"Content-Length: {len(raw)}\r\n\r\n".encode("ascii")
    sock.sendall(hdr + raw)
    return msg["seq"]

def recv_msg():
    cl = None
    while True:
        line = sock_f.readline()
        if not line:
            raise RuntimeError("EOF from DAP server")
        s = line.decode("ascii").strip()
        if s == "":
            break
        if s.lower().startswith("content-length:"):
            cl = int(s.split(":", 1)[1].strip())
    assert cl is not None
    body = sock_f.read(cl)
    return json.loads(body.decode("utf-8"))

def wait_for(kind, name):
    while True:
        m = recv_msg()
        if m.get("type") == kind and (m.get("command") == name or m.get("event") == name):
            return m

send_req("initialize", {"adapterID": "npl-test"})
init_resp = wait_for("response", "initialize")
assert init_resp["success"], init_resp
wait_for("event", "initialized")

# Unsupported commands are echoed in their response, including escaped UTF-16.
command = "查询🌱"
send_req(command)
assert not wait_for("response", command)["success"]

send_req("launch", {"stopOnEntry": False})
assert wait_for("response", "launch")["success"]

# Line 3 is (define (inner x) ...)
send_req("setBreakpoints", {
    "source": {"path": src, "name": "dap_target.scm"},
    "breakpoints": [{"line": 3}],
})
bp_resp = wait_for("response", "setBreakpoints")
assert bp_resp["success"]
assert bp_resp["body"]["breakpoints"][0]["verified"] is True, bp_resp

send_req("configurationDone")
assert wait_for("response", "configurationDone")["success"]

stopped = wait_for("event", "stopped")
assert stopped["body"]["reason"] == "breakpoint", stopped
tid = stopped["body"]["threadId"]

send_req("threads")
t_resp = wait_for("response", "threads")
assert t_resp["success"]
tnames = [t["name"] for t in t_resp["body"]["threads"]]
assert any("os-thread-" in n for n in tnames), tnames
assert any("worker-vt" in n for n in tnames), tnames

send_req("stackTrace", {"threadId": tid})
st_resp = wait_for("response", "stackTrace")
assert st_resp["success"]
frames = st_resp["body"]["stackFrames"]
assert len(frames) >= 2, frames
assert frames[0]["name"] == "inner", frames
assert frames[0]["source"]["name"] == "dap_target.scm", frames
assert frames[0]["line"] == 3, frames
fid = frames[0]["id"]

send_req("scopes", {"frameId": fid})
sc_resp = wait_for("response", "scopes")
assert sc_resp["success"] and len(sc_resp["body"]["scopes"]) == 2
vref = sc_resp["body"]["scopes"][0]["variablesReference"]

send_req("variables", {"variablesReference": vref})
va_resp = wait_for("response", "variables")
assert va_resp["success"]
vnames = {v["name"] for v in va_resp["body"]["variables"]}
assert {"thread_id", "fp", "pc", "gc_roots"}.issubset(vnames), vnames

send_req("evaluate", {"expression": "gc"})
ev_resp = wait_for("response", "evaluate")
assert ev_resp["success"] and "allocated=" in ev_resp["body"]["result"], ev_resp

send_req("evaluate", {"expression": "unknown-inspection"})
assert not wait_for("response", "evaluate")["success"]

send_req("stepOut", {"threadId": tid})
assert wait_for("response", "stepOut")["success"]
stepped = wait_for("event", "stopped")
assert stepped["body"]["reason"] == "step", stepped

# Stop once more after continue so the target is alive for disconnect.
send_req("setBreakpoints", {
    "source": {"path": src, "name": "dap_target.scm"},
    "breakpoints": [],
})
assert wait_for("response", "setBreakpoints")["success"]
send_req("setFunctionBreakpoints", {"breakpoints": [{"name": "finish"}]})
bp = wait_for("response", "setFunctionBreakpoints")
assert bp["success"] and bp["body"]["breakpoints"][0]["verified"], bp

send_req("continue", {"threadId": tid})
assert wait_for("response", "continue")["success"]
stop = wait_for("event", "stopped")
assert stop["body"]["reason"] == "breakpoint", stop

send_req("disconnect")
assert wait_for("response", "disconnect")["success"]
sock.close()

out, err = proc.communicate(timeout=10.0)
assert proc.returncode == 0, f"rc={proc.returncode} err={err}"
assert out.strip() == "60:42", f"unexpected stdout: {out!r}"
sock_f.close()
proc, sock, sock_f = start_tcp(os.path.join(os.path.dirname(exe), "raise"))
send_req("setExceptionBreakpoints", {"filters": ["uncaught"]})
assert wait_for("response", "setExceptionBreakpoints")["success"]
send_req("configurationDone")
assert wait_for("response", "configurationDone")["success"]
exception = wait_for("event", "stopped")["body"]
assert exception["reason"] == "exception" and exception["description"] == "uncaught", exception
send_req("continue", {"threadId": exception["threadId"]})
assert wait_for("response", "continue")["success"]
out, err = proc.communicate(timeout=10)
assert proc.returncode == 1 and "uncaught exception" in err, err
sock_f.close()
sock.close()

# Keep the client connected with a partial header while the host shuts down.
transport = os.path.join(os.path.dirname(exe), "transport")
proc, sock, sock_f = start_tcp(transport)
send_req("initialize")
assert wait_for("response", "initialize")["success"]
wait_for("event", "initialized")
sock.sendall(b"Content-Len")
out, err = proc.communicate(input="x", timeout=5)
assert proc.returncode == 0 and out == "shutdown complete\n", (out, err)
sock_f.close()
sock.close()

# The stdio transport borrows stdout. A late DAP response must not go there.
stdio = subprocess.run([transport, "stdio"], input=b"Content-Length:", capture_output=True,
                       env={**env, "NPL_DAP_STDIO": "1"}, timeout=5)
assert stdio.returncode == 0 and stdio.stdout == b"shutdown complete\n", stdio
print("PASS: P3 DAP server (breakpoints, threads/vthreads, stackTrace, scopes/vars, stepOut, continue)")
PYEOF
