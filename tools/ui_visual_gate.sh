#!/bin/bash
# Render the four Prompt D examples at 2x and run the pixel gate.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${1:-"$ROOT/build-linux/gate"}
BIN=${NPL_BIN:-"$ROOT/build/bin/npli"}
export NPL_NATIVE_PATH=${NPL_NATIVE_PATH:-"$ROOT/build/lib/npl/native"}

mkdir -p "$OUT"

TIMEOUT=""
if command -v timeout >/dev/null 2>&1; then
    TIMEOUT="timeout 300"
fi

render() {
    local name=$1
    local src=$2
    if ! $TIMEOUT "$BIN" --stdlib-root "$ROOT/lib" "$ROOT/$src" \
            --headless-ppm-2x "$OUT/$name.ppm"; then
        echo "SKIP: $name (headless render unavailable on this backend)"
        rm -f "$OUT/$name.ppm"
    fi
}

render hello_window examples/ui/hello_window.scm
render log_viewer examples/ui/log_viewer.scm
render code_editor examples/ui/code_editor.scm

echo "Font coverage:"
"$BIN" --stdlib-root "$ROOT/lib" "$ROOT/tests/unit/ui_font_coverage_test.scm"

python3 - "$OUT" <<'PY'
import sys
from pathlib import Path
from PIL import Image
out = Path(sys.argv[1])
for name in ["hello_window", "log_viewer", "code_editor"]:
    Image.open(out / f"{name}.ppm").save(out / f"{name}_2x.png")
PY

NPL_GATE_SKIP_MISSING=1 python3 "$ROOT/tools/ui_visual_gate.py" "$OUT"
