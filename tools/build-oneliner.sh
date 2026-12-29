#!/bin/sh
# ==============================================================================
# Sync embedded LuCI crayon Web UI into snakeoilwrt.sh and build offline
# one-liners (dist/oneliner.txt, dist/oneliner-purist.txt).
# Works on ANY OpenWrt router — even offline and without BusyBox 'base64'!
# ==============================================================================
set -eu

REPO_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="${REPO_DIR}/snakeoilwrt.sh"
WEBUI_HTML="${REPO_DIR}/webui/index.html"
DIST_DIR="${REPO_DIR}/dist"
OUT_ONELINER="${DIST_DIR}/oneliner.txt"
OUT_ONELINER_PURIST="${DIST_DIR}/oneliner-purist.txt"

mkdir -p "$DIST_DIR"

echo "==> Embedding webui/index.html into snakeoilwrt.sh..."
WEBUI_B64="$(gzip -9 -n -c "$WEBUI_HTML" | base64 | fold -w 76)"
printf '%s\n' "$WEBUI_B64" | python3 -c '
import re
import sys

src_path = sys.argv[1]
payload = sys.stdin.read().rstrip("\n")
with open(src_path, "r", encoding="utf-8") as f:
    text = f.read()
replacement = f"# BEGIN EMBEDDED WEBUI\nEMBEDDED_WEBUI_B64=\"{payload}\"\n# END EMBEDDED WEBUI"
new_text, n = re.subn(
    r"# BEGIN EMBEDDED WEBUI\n.*?\n# END EMBEDDED WEBUI",
    lambda _: replacement,
    text,
    flags=re.S,
)
assert n == 1, f"Expected 1 EMBEDDED WEBUI block, found {n}"
with open(src_path, "w", encoding="utf-8") as f:
    f.write(new_text)
' "$SRC"
echo "[OK] Embedded Web UI payload ($(printf '%s' "$WEBUI_B64" | wc -c | tr -d ' ') b64 bytes)"

echo "==> Checking POSIX syntax of snakeoilwrt.sh..."
sh -n "$SRC"
if command -v dash >/dev/null 2>&1; then
    dash -n "$SRC"
    echo "[OK] Passed strict dash POSIX syntax check"
fi

echo "==> Compressing snakeoilwrt.sh with gzip -9..."
B64_PAYLOAD="$(gzip -9 -n -c "$SRC" | base64 | fold -w 76)"
RAW_BYTES="$(wc -c < "$SRC" | tr -d ' ')"
B64_BYTES="$(printf '%s' "$B64_PAYLOAD" | wc -c | tr -d ' ')"
echo "[OK] Raw: ${RAW_BYTES} bytes -> gzip+base64: ${B64_BYTES} bytes"

# Reuse the installer decoder. Keep base64 input in short lines on the router.
DECODER="$(sed -n '/^decode_base64() {$/,/^}$/p' "$SRC" | tr '\n' ' ')"
PAYLOAD_ARGS="$(printf '%s\n' "$B64_PAYLOAD" | sed "s/.*/'&'/" | paste -sd ' ' -)"

# Balanced (default safe) offline one-liner — installs /usr/bin/snakeoilwrt + runs it
printf "%s; mkdir -p \"\${SNAKEOIL_ROOT:-}/usr/bin\" && printf '%%s\\\\n' %s | decode_base64 | gzip -d > \"\${SNAKEOIL_ROOT:-}/usr/bin/snakeoilwrt\" && chmod +x \"\${SNAKEOIL_ROOT:-}/usr/bin/snakeoilwrt\" && \"\${SNAKEOIL_ROOT:-}/usr/bin/snakeoilwrt\"\n" "$DECODER" "$PAYLOAD_ARGS" > "$OUT_ONELINER"

# Purist (full boutique "audio router" software profile) offline one-liner
printf "%s --preset purist\n" "$(cat "$OUT_ONELINER")" > "$OUT_ONELINER_PURIST"

echo "[OK] Generated:"
echo "     ${OUT_ONELINER}"
echo "     ${OUT_ONELINER_PURIST}"

echo "==> Verifying round-trip decompression (both base64 and pure-awk fallback)..."
TMP_CHECK="$(mktemp -d)"
trap 'rm -rf "$TMP_CHECK"' EXIT
ln -s "$(command -v awk)" "$TMP_CHECK/awk"
SH="$(command -v sh)"

printf '%s\n' "$B64_PAYLOAD" | "$SH" -c "$DECODER; decode_base64" | gzip -d > "$TMP_CHECK/primary"
printf '%s\n' "$B64_PAYLOAD" | PATH="$TMP_CHECK" "$SH" -c "$DECODER; decode_base64" | gzip -d > "$TMP_CHECK/fallback"

cmp -s "$SRC" "$TMP_CHECK/primary" || { echo "[ERR] base64 round-trip mismatch!" >&2; exit 1; }
cmp -s "$SRC" "$TMP_CHECK/fallback" || { echo "[ERR] awk fallback round-trip mismatch!" >&2; exit 1; }
echo "[OK] Byte-for-byte round-trip verified for BOTH base64 and pure-awk decoders!"
