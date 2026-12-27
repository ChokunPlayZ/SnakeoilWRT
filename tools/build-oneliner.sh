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
WEBUI_B64="$(gzip -9 -c "$WEBUI_HTML" | base64 | tr -d '\n')"
python3 - "$SRC" "$WEBUI_B64" <<'PYEOF'
import sys, re
src_path, payload = sys.argv[1], sys.argv[2]
with open(src_path, "r", encoding="utf-8") as f:
    text = f.read()
replacement = f'# BEGIN EMBEDDED WEBUI\nEMBEDDED_WEBUI_B64="{payload}"\n# END EMBEDDED WEBUI'
new_text, n = re.subn(
    r'# BEGIN EMBEDDED WEBUI\n.*?\n# END EMBEDDED WEBUI',
    lambda _: replacement,
    text,
    flags=re.S,
)
assert n == 1, f"Expected 1 EMBEDDED WEBUI block, found {n}"
with open(src_path, "w", encoding="utf-8") as f:
    f.write(new_text)
PYEOF
echo "[OK] Embedded Web UI payload ($(printf '%s' "$WEBUI_B64" | wc -c | tr -d ' ') b64 bytes)"

echo "==> Checking POSIX syntax of snakeoilwrt.sh..."
sh -n "$SRC"
if command -v dash >/dev/null 2>&1; then
    dash -n "$SRC"
    echo "[OK] Passed strict dash POSIX syntax check"
fi

echo "==> Compressing snakeoilwrt.sh with gzip -9..."
B64_PAYLOAD="$(gzip -9 -c "$SRC" | base64 | tr -d '\n')"
RAW_BYTES="$(wc -c < "$SRC" | tr -d ' ')"
B64_BYTES="$(printf '%s' "$B64_PAYLOAD" | wc -c | tr -d ' ')"
echo "[OK] Raw: ${RAW_BYTES} bytes -> gzip+base64: ${B64_BYTES} bytes"

# Pure-POSIX decoder: uses base64 -d if present, else pure BusyBox awk fallback (no base64 applet needed!)
DECODER='(command -v base64 >/dev/null 2>&1 && base64 -d || LC_ALL=C awk '\''BEGIN{b="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";for(i=0;i<64;i++)m[substr(b,i+1,1)]=i}{gsub(/[^A-Za-z0-9+\/=]/,"");for(i=1;i<=length($0);i+=4){c1=m[substr($0,i,1)];c2=m[substr($0,i+1,1)];s3=substr($0,i+2,1);s4=substr($0,i+3,1);printf "%c",c1*4+int(c2/16);if(s3!="="){c3=m[s3];printf "%c",(c2%16)*16+int(c3/4)}if(s4!="="){c4=m[s4];printf "%c",(c3%4)*64+c4}}}'\'')'

# Balanced (default safe) offline one-liner — installs /usr/bin/snakeoilwrt + runs it
printf "mkdir -p \"\${SNAKEOIL_ROOT:-}/usr/bin\" && printf '%%s' '%s' | %s | gzip -d > \"\${SNAKEOIL_ROOT:-}/usr/bin/snakeoilwrt\" && chmod +x \"\${SNAKEOIL_ROOT:-}/usr/bin/snakeoilwrt\" && \"\${SNAKEOIL_ROOT:-}/usr/bin/snakeoilwrt\"\n" "$B64_PAYLOAD" "$DECODER" > "$OUT_ONELINER"

# Purist (full boutique "audio router" software profile) offline one-liner
printf "mkdir -p \"\${SNAKEOIL_ROOT:-}/usr/bin\" && printf '%%s' '%s' | %s | gzip -d > \"\${SNAKEOIL_ROOT:-}/usr/bin/snakeoilwrt\" && chmod +x \"\${SNAKEOIL_ROOT:-}/usr/bin/snakeoilwrt\" && \"\${SNAKEOIL_ROOT:-}/usr/bin/snakeoilwrt\" --preset purist\n" "$B64_PAYLOAD" "$DECODER" > "$OUT_ONELINER_PURIST"

echo "[OK] Generated:"
echo "     ${OUT_ONELINER}"
echo "     ${OUT_ONELINER_PURIST}"

echo "==> Verifying round-trip decompression (both base64 and pure-awk fallback)..."
TMP_CHECK1="$(mktemp)"
TMP_CHECK2="$(mktemp)"
trap 'rm -f "$TMP_CHECK1" "$TMP_CHECK2"' EXIT

printf '%s' "$B64_PAYLOAD" | base64 -d | gzip -d > "$TMP_CHECK1"
printf '%s' "$B64_PAYLOAD" | LC_ALL=C awk 'BEGIN{b="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";for(i=0;i<64;i++)m[substr(b,i+1,1)]=i}{gsub(/[^A-Za-z0-9+\/=]/,"");for(i=1;i<=length($0);i+=4){c1=m[substr($0,i,1)];c2=m[substr($0,i+1,1)];s3=substr($0,i+2,1);s4=substr($0,i+3,1);printf "%c",c1*4+int(c2/16);if(s3!="="){c3=m[s3];printf "%c",(c2%16)*16+int(c3/4)}if(s4!="="){c4=m[s4];printf "%c",(c3%4)*64+c4}}}' | gzip -d > "$TMP_CHECK2"

cmp -s "$SRC" "$TMP_CHECK1" || { echo "[ERR] base64 round-trip mismatch!" >&2; exit 1; }
cmp -s "$SRC" "$TMP_CHECK2" || { echo "[ERR] awk fallback round-trip mismatch!" >&2; exit 1; }
echo "[OK] Byte-for-byte round-trip verified for BOTH base64 and pure-awk decoders!"
