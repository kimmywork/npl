#!/usr/bin/env sh
set -eu

VERSION="${WGPU_NATIVE_VERSION:-v29.0.1.1}"
FORCE=0
TARGET_OVERRIDE=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --version) VERSION="$2"; shift 2 ;;
        --target) TARGET_OVERRIDE="$2"; shift 2 ;;
        --force) FORCE=1; shift ;;
        *) echo "Usage: $0 [--version v29.0.1.1] [--target linux-x86_64|macos-aarch64|...] [--force]" >&2; exit 2 ;;
    esac
done

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)

if [ -n "$TARGET_OVERRIDE" ]; then
    TARGET="$TARGET_OVERRIDE"
else
    OS=$(uname -s)
    ARCH=$(uname -m)
    case "$OS" in
        Linux) OS_KEY="linux" ;;
        Darwin) OS_KEY="macos" ;;
        *) echo "Unsupported OS: $OS" >&2; exit 1 ;;
    esac
    case "$ARCH" in
        x86_64|amd64) ARCH_KEY="x86_64" ;;
        aarch64|arm64) ARCH_KEY="aarch64" ;;
        *) echo "Unsupported arch: $ARCH" >&2; exit 1 ;;
    esac
    TARGET="${OS_KEY}-${ARCH_KEY}"
fi

DEST_DIR="$REPO_ROOT/.cache/wgpu-native/$VERSION/$TARGET"
STAMP="$DEST_DIR/.fetched"

if [ -f "$STAMP" ] && [ "$FORCE" -eq 0 ]; then
    echo "wgpu-native $VERSION ($TARGET) already cached at $DEST_DIR"
    exit 0
fi

ASSET="wgpu-${TARGET}-release.zip"
URL="https://github.com/gfx-rs/wgpu-native/releases/download/${VERSION}/${ASSET}"
TMP_ZIP="/tmp/${ASSET}.$$"

mkdir -p "$DEST_DIR"
echo "Fetching $URL ..."
curl -fL --retry 3 --retry-delay 2 -o "$TMP_ZIP" "$URL"

echo "Extracting to $DEST_DIR ..."
if command -v unzip >/dev/null 2>&1; then
    unzip -qo "$TMP_ZIP" -d "$DEST_DIR"
elif command -v python3 >/dev/null 2>&1; then
    python3 -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$TMP_ZIP" "$DEST_DIR"
else
    echo "Neither unzip nor python3 found to extract $TMP_ZIP" >&2
    rm -f "$TMP_ZIP"
    exit 1
fi

rm -f "$TMP_ZIP"
printf '%s %s\n' "$VERSION" "$TARGET" > "$STAMP"
echo "Done: $DEST_DIR"
