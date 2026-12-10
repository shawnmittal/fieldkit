#!/usr/bin/env bash
# Assemble the portable folder.
#
#   scripts/build.sh [profile]         profile: gemma-4-26b (default), test or tiny
#
# Result: dist/gemma-portable/ (or dist/gemma-portable-<profile>/), ready to copy to a USB drive.
# Needs internet access and Docker (only to unpack the llama.cpp images); everything it
# downloads is pinned in versions.env, models/models.tsv and python.lock and cached, so a
# second run works offline.
#
#   DOCKER=...        docker command to use (default: docker)
#   MODEL_CACHE=...   directory with already downloaded model files
set -euo pipefail
cd "$(dirname "$0")/.."
. ./versions.env
. scripts/python-platform.sh

PROFILE="${1:-gemma-4-26b}"
case $PROFILE in
  gemma-4-26b) OUT=dist/gemma-portable; MODEL_NAME="Gemma 4 26B-A4B (QAT Q4_0)" ;;
  test)        OUT=dist/gemma-portable-test; MODEL_NAME="Gemma 4 E2B (QAT Q4_0, test build)" ;;
  tiny)        OUT=dist/gemma-portable-tiny; MODEL_NAME="Qwen2.5 0.5B (plumbing test only, not Gemma)" ;;
  *) echo "unknown profile: $PROFILE" >&2; exit 1 ;;
esac
step() { printf '\n== %s\n' "$*"; }

step "llama.cpp $LLAMA_BUILD runtimes"
for rt in cpu cuda12 cuda13; do
  var=LLAMA_$(echo $rt | tr a-z A-Z)_IMAGE
  if grep -qsx "image=${!var}" "work/runtime/$rt/RUNTIME"; then echo "$rt: up to date"
  else scripts/extract-runtime.sh "${!var}" "work/runtime/$rt"; fi
done

step "tools"
TOOLS_STAMP="$OPENCODE_SHA256 $RIPGREP_SHA256 $PYTHON_SHA256 $LLAMA_LICENSE_SHA256 $OPENCODE_LICENSE_SHA256 $APACHE_LICENSE_SHA256"
if [ -x work/tools/opencode/opencode ] && [ -x work/tools/ripgrep/rg ] && [ -x work/tools/python/bin/python3 ] \
   && [ "$(cat work/tools/.stamp 2>/dev/null)" = "$TOOLS_STAMP" ]; then echo "up to date"
else scripts/fetch-tools.sh; echo "$TOOLS_STAMP" > work/tools/.stamp; fi

step "model ($PROFILE)"
scripts/fetch-models.sh "$PROFILE"

step "document converter (Python $PYTHON_VERSION)"
stamp="$PYTHON_SHA256 $(sha256sum python.lock scripts/build.sh | sha256sum | cut -d' ' -f1)"
if [ "$(cat work/python/.stamp 2>/dev/null)" = "$stamp" ]; then echo "up to date"
else
  mkdir -p cache/wheels
  pip() { work/tools/python/bin/python3 -I -m pip --disable-pip-version-check "$@"; }
  pip download -q --no-deps --require-hashes "${PIP_PLATFORM[@]}" -d cache/wheels -r python.lock
  rm -rf work/python work/python.tmp
  cp -a work/tools/python work/python.tmp
  work/python.tmp/bin/python3 -I -m pip --disable-pip-version-check install -q --no-index --find-links cache/wheels \
    --no-deps --require-hashes --no-compile --no-warn-script-location -r python.lock
  # Slim: nothing the converter does not import.
  lib=work/python.tmp/lib/python${PYTHON_VERSION%.*}
  rm -rf work/python.tmp/include work/python.tmp/share work/python.tmp/lib/pkgconfig \
         work/python.tmp/lib/tcl* work/python.tmp/lib/tk* work/python.tmp/lib/itcl* work/python.tmp/lib/thread* \
         "$lib"/{test,idlelib,tkinter,turtledemo,ensurepip,pydoc_data,config-*} \
         "$lib"/site-packages/{pip,pip-*,setuptools,setuptools-*,wheel,wheel-*} \
         "$lib"/site-packages/pandas/tests "$lib"/site-packages/numpy/{tests,*/tests,_core/include,f2py}
  find work/python.tmp -depth -type d -name __pycache__ -exec rm -rf {} +
  # No symlinks (exFAT has none), a single interpreter binary.
  cp -rL work/python.tmp work/python && rm -rf work/python.tmp
  real=work/python/bin/python${PYTHON_VERSION%.*}
  mv "$real" work/python/bin/.python3 && rm -f work/python/bin/* && mv work/python/bin/.python3 work/python/bin/python3
  # Byte-code that is trusted without comparing timestamps: FAT timestamps are coarse and
  # shift with the time zone, and the folder may be read-only.
  # (compileall reports failure for the Python 2 leftovers some packages ship; the import
  # check below is what decides.)
  work/python/bin/python3 -I -m compileall -q -j 0 --invalidation-mode unchecked-hash work/python/lib >/dev/null 2>&1 || true
  work/python/bin/python3 -I -B -c 'import markitdown, pypdfium2, PIL, pandas, openpyxl, pptx, xlrd, mammoth, olefile; print("imports ok")'
  echo "$stamp" > work/python/.stamp
fi

step "assemble $OUT"
rm -rf "$OUT"
mkdir -p "$OUT"/{runtime,models,opencode,bin,licenses}
cp -r bundle/. "$OUT"/
for rt in cpu cuda12 cuda13; do
  cp -r work/runtime/$rt "$OUT/runtime/$rt"
  mv "$OUT/runtime/$rt/licenses" "$OUT/licenses/llama.cpp-runtime-$rt"
done
cp work/tools/opencode/opencode "$OUT/opencode/opencode"
cp work/tools/ripgrep/rg "$OUT/bin/rg"
cp -r work/python "$OUT/python" && rm -f "$OUT/python/.stamp"
# The model is hard-linked when dist/ and the cache share a filesystem: no second 15 GB copy.
for f in work/models/"$PROFILE"/*.gguf; do ln "$f" "$OUT/models/" 2>/dev/null || cp "$f" "$OUT/models/"; done

cp work/tools/licenses/llama.cpp-LICENSE "$OUT/licenses/llama.cpp-LICENSE.txt"
cp work/tools/licenses/opencode-LICENSE "$OUT/licenses/opencode-LICENSE.txt"
cp work/tools/licenses/Apache-2.0.txt "$OUT/licenses/gemma-Apache-2.0.txt"
mkdir -p "$OUT/licenses/ripgrep" && cp work/tools/ripgrep/{COPYING,LICENSE-MIT,UNLICENSE} "$OUT/licenses/ripgrep/"
cp "$OUT/python/lib/python${PYTHON_VERSION%.*}/LICENSE.txt" "$OUT/licenses/python-LICENSE.txt"
sed -e "s|@LLAMA_BUILD@|$LLAMA_BUILD|g" -e "s|@OPENCODE_VERSION@|$OPENCODE_VERSION|g" -e "s|@RIPGREP_VERSION@|$RIPGREP_VERSION|g" \
    -e "s|@PYTHON_VERSION@|$PYTHON_VERSION|g" -e "s|@MODEL_NAME@|$MODEL_NAME|g" licenses.txt.in > "$OUT/licenses/README.txt"

cat > "$OUT/VERSION" <<END
version=$BUNDLE_VERSION
model_name=$MODEL_NAME
model_sha256=$(grep "^$PROFILE	llm	" models/models.tsv | cut -f6)
llama_cpp=$LLAMA_BUILD
opencode=$OPENCODE_VERSION
python=$PYTHON_VERSION
built=$(date -u +%Y-%m-%d)
END

find "$OUT" -type d -exec chmod 755 {} +
find "$OUT" -type f -exec chmod 644 {} +
chmod 755 "$OUT/gemma" "$OUT/bin/gemma" "$OUT/bin/rg" "$OUT/opencode/opencode" "$OUT/python/bin/python3" \
          "$OUT"/runtime/*/ld-linux-x86-64.so.2 "$OUT"/runtime/*/llama-*

step "checks"
fail=0
check() { if [ -n "$2" ]; then echo "FAIL: $1"; echo "$2" | head -20; fail=1; else echo "ok: $1"; fi; }
check "only regular files and directories (exFAT has no symlinks)" "$(find "$OUT" ! -type f ! -type d)"
check "no two names that differ only in case" "$(find "$OUT" | tr '[:upper:]' '[:lower:]' | sort | uniq -d)"
check "no characters FAT/exFAT cannot store" "$(find "$OUT" -name '*[\"*:<>?\\|]*' -o -name '* ' -o -name '*.' | grep -v "^$OUT\$" || true)"
check "no name longer than 255 bytes" "$(find "$OUT" -printf '%f\n' | awk 'length($0) > 255')"
check "no reference to the build machine in the launcher" "$(grep -n "$PWD" "$OUT/gemma" "$OUT/lib/ingest.py" || true)"
[ $fail = 0 ] || exit 1

step "MANIFEST.sha256"
(cd "$OUT" && find . -type f ! -name MANIFEST.sha256 -print0 | sort -z | xargs -0 sha256sum > MANIFEST.sha256)
chmod 644 "$OUT/MANIFEST.sha256"

bytes=$(du -sb "$OUT" | cut -f1)
echo
echo "Built $OUT: $(find "$OUT" -type f | wc -l) files, $((bytes / 1000000000)).$(( (bytes % 1000000000) / 100000000 )) GB"
echo "Copy it to a drive formatted exFAT, NTFS or ext4 (not FAT32: the model is one file over 4 GB):"
echo "    cp -r $OUT /media/\$USER/<drive>/ && sync"
