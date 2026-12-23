#!/usr/bin/env bash
# Download and verify the pinned programs for macOS on Apple silicon (llama.cpp with Metal,
# OpenCode, ripgrep, CPython) into cache/ and unpack them into work/macos/. Needs internet
# access and unzip. Nothing of this is run here: a Linux machine only repacks it.
set -euo pipefail
cd "$(dirname "$0")/.."
. ./versions.env

CACHE=cache/tools
OUT=work/macos
mkdir -p "$CACHE"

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

ll=$(fetch "llama.cpp $LLAMA_MACOS_BUILD for macOS" "$LLAMA_MACOS_URL" "$LLAMA_MACOS_SHA256")
oc=$(fetch "opencode $OPENCODE_VERSION for macOS" "$OPENCODE_MACOS_URL" "$OPENCODE_MACOS_SHA256")
rg=$(fetch "ripgrep $RIPGREP_VERSION for macOS" "$RIPGREP_MACOS_URL" "$RIPGREP_MACOS_SHA256")
py=$(fetch "python $PYTHON_VERSION for macOS" "$PYTHON_MACOS_URL" "$PYTHON_MACOS_SHA256")

rm -rf "$OUT"
mkdir -p "$OUT/llama" "$OUT/opencode" "$OUT/ripgrep" "$OUT/python"
tar -xzf "$ll" -C "$OUT/llama" --strip-components=1
unzip -q "$oc" -d "$OUT/opencode"
tar -xzf "$rg" -C "$OUT/ripgrep" --strip-components=1
tar -xzf "$py" -C "$OUT/python" --strip-components=1
ls "$OUT/opencode" "$OUT/ripgrep" | head -30
