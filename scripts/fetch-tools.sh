#!/usr/bin/env bash
# Download and verify the pinned tools (OpenCode, ripgrep, CPython) and licence texts into
# cache/ and unpack them into work/tools/. Needs internet access.
set -euo pipefail
cd "$(dirname "$0")/.."
. ./versions.env

CACHE=cache/tools
OUT=work/tools
mkdir -p "$CACHE" "$OUT"

fetch() {  # name url sha256
  local f="$CACHE/$3-$(basename "$2")"
  if [ ! -f "$f" ]; then
    echo ">> $1" >&2
    curl -fL --retry 5 --retry-delay 5 -o "$f.part" "$2"
    local got; got=$(sha256sum "$f.part" | cut -d' ' -f1)
    [ "$got" = "$3" ] || { echo "checksum mismatch for $1: expected $3, got $got" >&2; rm -f "$f.part"; exit 1; }
    mv "$f.part" "$f"
  elif [ "$(sha256sum "$f" | cut -d' ' -f1)" != "$3" ]; then
    echo "checksum mismatch for cached $1; delete $f and run again" >&2
    exit 1
  fi
  echo "$f"
}

oc=$(fetch "opencode $OPENCODE_VERSION" "$OPENCODE_URL" "$OPENCODE_SHA256")
rg=$(fetch "ripgrep $RIPGREP_VERSION" "$RIPGREP_URL" "$RIPGREP_SHA256")
py=$(fetch "python $PYTHON_VERSION" "$PYTHON_URL" "$PYTHON_SHA256")

l1=$(fetch "llama.cpp licence" "$LLAMA_LICENSE_URL" "$LLAMA_LICENSE_SHA256")
l2=$(fetch "opencode licence" "$OPENCODE_LICENSE_URL" "$OPENCODE_LICENSE_SHA256")
l3=$(fetch "Apache 2.0 licence text" "$APACHE_LICENSE_URL" "$APACHE_LICENSE_SHA256")

rm -rf "$OUT/opencode" "$OUT/ripgrep" "$OUT/python" "$OUT/licenses"
mkdir -p "$OUT/opencode" "$OUT/ripgrep" "$OUT/python" "$OUT/licenses"
cp "$l1" "$OUT/licenses/llama.cpp-LICENSE"
cp "$l2" "$OUT/licenses/opencode-LICENSE"
cp "$l3" "$OUT/licenses/Apache-2.0.txt"
tar -xzf "$oc" -C "$OUT/opencode"
tar -xzf "$rg" -C "$OUT/ripgrep" --strip-components=1
tar -xzf "$py" -C "$OUT/python" --strip-components=1
ls "$OUT/opencode" "$OUT/ripgrep" | head -30
"$OUT/python/bin/python3" -I --version
