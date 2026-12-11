#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LSP_BIN="${LSP_BIN:-$ROOT/tools/npl-lsp}"

if [ ! -x "$LSP_BIN" ]; then
  echo "error: tools/npl-lsp must exist and be executable" >&2
  exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/review"
cat > "$WORK/review/sample.sld" <<'SCM'
(define-library (review sample)
  (export located)
  (import (scheme base))
  (include "body.scm"))
SCM
cat > "$WORK/review/body.scm" <<'SCM'
;; Definition in a separate source file.
(define (located x) x)
SCM
"${NPLC:-$ROOT/build/bin/nplc}" -c "$WORK/review/sample.sld" -o "$WORK/review/sample.o"
python3 - "$WORK" "$LSP_BIN" << 'PY'
import json
import subprocess
import sys
from pathlib import Path

root, lsp_bin = sys.argv[1], sys.argv[2]

proc = subprocess.Popen(
    [lsp_bin],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
)

def send(obj):
    data = json.dumps(obj).encode("utf-8")
    header = f"Content-Length: {len(data)}\r\n\r\n".encode("utf-8")
    proc.stdin.write(header + data)
    proc.stdin.flush()

def recv():
    headers = {}
    while True:
        line = proc.stdout.readline()
        if not line:
            raise RuntimeError("EOF from LSP server")
        s = line.decode("utf-8").strip()
        if s == "":
            break
        if ":" in s:
            k, v = s.split(":", 1)
            headers[k.strip().lower()] = v.strip()
    clen = int(headers["content-length"])
    body = proc.stdout.read(clen)
    return json.loads(body.decode("utf-8"))

def wait_for_id(req_id):
    msgs = []
    while True:
        m = recv()
        msgs.append(m)
        if m.get("id") == req_id:
            return m, msgs

# 1. initialize
send({
    "jsonrpc": "2.0",
    "id": 1,
    "method": "initialize",
    "params": {"rootUri": f"file://{root}"}
})
init_resp, _ = wait_for_id(1)
caps = init_resp["result"]["capabilities"]
assert caps["definitionProvider"] is True
assert caps["hoverProvider"] is True
assert caps["renameProvider"] is True
assert caps["documentFormattingProvider"] is True
send({"jsonrpc": "2.0", "method": "initialized", "params": {}})

doc_uri = f"file://{root}/sample_lsp_test.scm"

# 2. didOpen with syntax error -> publishDiagnostics
send({
    "jsonrpc": "2.0",
    "method": "textDocument/didOpen",
    "params": {
        "textDocument": {
            "uri": doc_uri,
            "languageId": "scheme",
            "version": 1,
            "text": "(define (broken x)\n  (+ x 1\n"
        }
    }
})
diag1 = recv()
assert diag1["method"] == "textDocument/publishDiagnostics"
assert len(diag1["params"]["diagnostics"]) >= 1

# 3. didChange with valid code -> diagnostics cleared
valid_src = (
    "(import (scheme base) (npl string))\n"
    "(define (add-ten x) (+ x 10))\n"
    "(define (main s)\n"
    "  (let ((t (string-trim s)))\n"
    "    (add-ten (string-length t))))\n"
)
send({
    "jsonrpc": "2.0",
    "method": "textDocument/didChange",
    "params": {
        "textDocument": {"uri": doc_uri, "version": 2},
        "contentChanges": [{"text": valid_src}]
    }
})
diag2 = recv()
assert diag2["method"] == "textDocument/publishDiagnostics"
assert diag2["params"]["diagnostics"] == []

# 4. documentSymbol
send({
    "jsonrpc": "2.0",
    "id": 2,
    "method": "textDocument/documentSymbol",
    "params": {"textDocument": {"uri": doc_uri}}
})
sym_resp, _ = wait_for_id(2)
sym_names = [s["name"] for s in sym_resp["result"]]
assert "add-ten" in sym_names and "main" in sym_names, sym_names

# 5. definition (local + cross-module .sld)
send({
    "jsonrpc": "2.0",
    "id": 3,
    "method": "textDocument/definition",
    "params": {"textDocument": {"uri": doc_uri}, "position": {"line": 4, "character": 6}}
})
def_local, _ = wait_for_id(3)
assert def_local["result"]["uri"] == doc_uri
assert def_local["result"]["range"]["start"]["line"] == 1

send({
    "jsonrpc": "2.0",
    "id": 4,
    "method": "textDocument/definition",
    "params": {"textDocument": {"uri": doc_uri}, "position": {"line": 3, "character": 14}}
})
def_ext, _ = wait_for_id(4)
assert def_ext["result"] is not None
assert "npl/string" in def_ext["result"]["uri"], def_ext["result"]

# 6. hover
send({
    "jsonrpc": "2.0",
    "id": 5,
    "method": "textDocument/hover",
    "params": {"textDocument": {"uri": doc_uri}, "position": {"line": 4, "character": 6}}
})
hov_resp, _ = wait_for_id(5)
assert "(add-ten x)" in hov_resp["result"]["contents"]["value"]

# 7. completion
send({
    "jsonrpc": "2.0",
    "id": 6,
    "method": "textDocument/completion",
    "params": {"textDocument": {"uri": doc_uri}, "position": {"line": 4, "character": 5}}
})
comp_resp, _ = wait_for_id(6)
comp_labels = [c["label"] for c in comp_resp["result"]]
assert "add-ten" in comp_labels and "string-trim" in comp_labels and "define" in comp_labels

# 8. references
send({
    "jsonrpc": "2.0",
    "id": 7,
    "method": "textDocument/references",
    "params": {"textDocument": {"uri": doc_uri}, "position": {"line": 1, "character": 10}}
})
ref_resp, _ = wait_for_id(7)
assert len(ref_resp["result"]) == 2

# 9. workspace/symbol
send({
    "jsonrpc": "2.0",
    "id": 8,
    "method": "workspace/symbol",
    "params": {"query": "add-"}
})
ws_resp, _ = wait_for_id(8)
assert any(s["name"] == "add-ten" for s in ws_resp["result"])

# 10. rename
send({
    "jsonrpc": "2.0",
    "id": 9,
    "method": "textDocument/rename",
    "params": {
        "textDocument": {"uri": doc_uri},
        "position": {"line": 1, "character": 10},
        "newName": "plus-ten"
    }
})
ren_resp, _ = wait_for_id(9)
edits = ren_resp["result"]["changes"][doc_uri]
assert len(edits) == 2 and all(e["newText"] == "plus-ten" for e in edits)

# 11. formatting
send({
    "jsonrpc": "2.0",
    "id": 10,
    "method": "textDocument/formatting",
    "params": {"textDocument": {"uri": doc_uri}}
})
fmt_resp, _ = wait_for_id(10)
assert len(fmt_resp["result"]) == 1
assert "  (let ((t (string-trim s)))" in fmt_resp["result"][0]["newText"]

# A rename follows the resolved binding even when the spelling differs.
scoped = "(define (f x) (list 'x |x| (let ((x 2)) x) (let ((y 3)) (+ x y))))\n(define (g x) x)\n"
send({"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {
    "textDocument": {"uri": doc_uri, "version": 3}, "contentChanges": [{"text": scoped}]}})
assert recv()["params"]["diagnostics"] == []

def scoped_rename(request, name):
    send({"jsonrpc": "2.0", "id": request, "method": "textDocument/rename", "params": {
        "textDocument": {"uri": doc_uri}, "position": {"line": 0, "character": 11}, "newName": name}})
    return wait_for_id(request)[0]["result"]

expected = [(11, 12), (scoped.index("|x|"), scoped.index("|x|") + 3),
            (scoped.index("(+ x") + 3, scoped.index("(+ x") + 4)]
scoped_edits = scoped_rename(12, "arg")["changes"][doc_uri]
assert scoped_edits == [{"range": {"start": {"line": 0, "character": a},
                                  "end": {"line": 0, "character": b}}, "newText": "arg"}
                        for a, b in expected], scoped_edits
assert scoped_rename(13, "y") is None

def update(text, version):
    send({"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {
        "textDocument": {"uri": doc_uri, "version": version}, "contentChanges": [{"text": text}]}})
    assert recv()["params"]["diagnostics"] == []

def request(method, req_id, **args):
    send({"jsonrpc": "2.0", "id": req_id, "method": "textDocument/" + method,
          "params": {"textDocument": {"uri": doc_uri}, **args}})
    return wait_for_id(req_id)[0]["result"]

update("(import (review sample))\n(located 7)\n", 4)
position = {"line": 1, "character": 2}
lib_dir = Path(root) / "review"
assert (lib_dir / "sample.nplm").is_file()
assert request("definition", 14, position=position) == {
    "uri": (lib_dir / "body.scm").as_uri(), "range": {
        "start": {"line": 1, "character": 9}, "end": {"line": 1, "character": 16}}}
(lib_dir / "sample.sld").unlink()
assert any(x["label"] == "located" for x in request("completion", 15, position=position))
assert "sample.nplm" in request("hover", 16, position=position)["contents"]["value"]

source = ('(begin\n(display "line 1   \n     ) ( line 2")\n'
          '#| ( #| ) |#\n  ) |#\n' + r'(list #\( #\) #\" #\;)' + '\n(display 7)\n)\n')
expected = ('(begin\n  (display "line 1   \n     ) ( line 2")\n'
            '  #| ( #| ) |#\n  ) |#\n  ' + r'(list #\( #\) #\" #\;)' + '\n  (display 7)\n)\n')
update(source, 5)
assert request("formatting", 17)[0]["newText"] == expected
update(expected, 6)
assert request("formatting", 18)[0]["newText"] == expected

# 12. shutdown + exit
send({"jsonrpc": "2.0", "id": 11, "method": "shutdown", "params": None})
shut_resp, _ = wait_for_id(11)
assert shut_resp["result"] is None
send({"jsonrpc": "2.0", "method": "exit"})

rc = proc.wait(timeout=5)
stderr_out = proc.stderr.read().decode("utf-8", errors="replace")
assert rc == 0, f"LSP exit code {rc}, stderr={stderr_out}"
print("check_p3_lsp: PASS (diagnostics, symbols, cross-module definition, hover, completion, references, rename, formatting)")
PY
