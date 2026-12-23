#!/usr/bin/env bash
# Assemble the portable folder.
#
#   scripts/build.sh [profile]         profile: release (default), test or tiny
#
# Result: dist/fieldkit/ (or dist/fieldkit-<profile>/), ready to copy to a USB drive.
# A profile is a list of models from models/models.tsv; the first one is the default model.
# Which models go in is for whoever builds the folder to choose (MODELS); the launcher only
# says how each fits the machine it runs on and which one it recommends there.
# The folder runs on x86_64 Linux and on Macs with Apple silicon: it carries the programs
# for both (the macOS ones are only repacked here, never run).
# Needs internet access, Docker (only to unpack the llama.cpp images) and unzip; everything
# it downloads is pinned in versions.env, models/models.tsv and the python*.lock files and
# cached, so a second run works offline.
#
#   DOCKER=...        docker command to use (default: docker)
#   MODEL_CACHE=...   directory with already downloaded model files
#   MODELS="id ..."   build with these models instead of the profile's (first = default)
#   MACOS=0           leave the programs for macOS out (0.6 GB smaller, Linux only)
#   KNOWLEDGE="a.db ..."  knowledge bases to put in (default: work/knowledge/<profile>/*.db).
#                     They are made beforehand with "fieldkit kb build" (see kb/README.md); the
#                     test and tiny builds make a small sample one themselves.
set -euo pipefail
cd "$(dirname "$0")/.."
. ./versions.env
. scripts/python-platform.sh

PROFILE="${1:-release}"
case $PROFILE in
  release) OUT=dist/fieldkit;      PROFILE_MODELS="gemma-4-26b inkling-2-mini gemma-4-12b gemma-4-e4b" ;;
  test)    OUT=dist/fieldkit-test; PROFILE_MODELS="gemma-4-e2b" ;;
  tiny)    OUT=dist/fieldkit-tiny; PROFILE_MODELS="qwen2.5-0.5b smollm2-360m" ;;
  *) echo "unknown profile: $PROFILE" >&2; exit 1 ;;
esac
MODELS="${MODELS:-$PROFILE_MODELS}"
set -f; _models=($MODELS); set +f
[ ${#_models[@]} -gt 0 ] || { echo "MODELS must name at least one model" >&2; exit 1; }
MODELS="${_models[*]}"
MACOS="${MACOS:-1}"
conf() { sed -n "s/^$2=//p" "models/$1.conf" | head -1; }   # conf ID KEY
EMBED=embeddinggemma-2     # the embedding model behind knowledge search
for id in $MODELS $EMBED; do
  [[ $id =~ ^[a-z0-9][a-z0-9.-]*$ ]] || { echo "bad model id: $id" >&2; exit 1; }
  [ -f "models/$id.conf" ] || { echo "models/$id.conf is missing" >&2; exit 1; }
  [ "$(conf "$id" license)" = Apache-2.0 ] || { echo "$id: only Apache-2.0 models are handled (licence text, licenses.txt.in)" >&2; exit 1; }
done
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

step "models ($MODELS)"
for id in $MODELS $EMBED; do scripts/fetch-models.sh "$id"; done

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

if [ "$MACOS" = 1 ]; then
  step "programs for macOS (llama.cpp $LLAMA_MACOS_BUILD, OpenCode, ripgrep, Python $PYTHON_VERSION)"
  MACOS_STAMP="$LLAMA_MACOS_SHA256 $OPENCODE_MACOS_SHA256 $RIPGREP_MACOS_SHA256 $PYTHON_MACOS_SHA256"
  if [ -f work/macos/llama/llama-server ] && [ "$(cat work/macos/.stamp 2>/dev/null)" = "$MACOS_STAMP" ]; then echo "up to date"
  else scripts/fetch-macos.sh; echo "$MACOS_STAMP" > work/macos/.stamp; fi

  stamp="$PYTHON_MACOS_SHA256 $(sha256sum python-macos.lock scripts/build.sh | sha256sum | cut -d' ' -f1)"
  if [ "$(cat work/python-macos/.stamp 2>/dev/null)" = "$stamp" ]; then echo "python: up to date"
  else
    # The same converter as on Linux, from the wheels for macOS. Nothing can be run here, so
    # the wheels are unpacked into place by the Linux pip and the result is only inspected.
    mkdir -p cache/wheels-macos
    pip() { work/tools/python/bin/python3 -I -m pip --disable-pip-version-check "$@"; }
    pip download -q --no-deps --require-hashes "${PIP_PLATFORM_MACOS[@]}" -d cache/wheels-macos -r python-macos.lock
    rm -rf work/python-macos work/python-macos.tmp
    cp -a work/macos/python work/python-macos.tmp
    lib=work/python-macos.tmp/lib/python${PYTHON_VERSION%.*}
    rm -rf "$lib"/site-packages/{pip,pip-*,setuptools,setuptools-*,wheel,wheel-*}
    pip install -q --no-index --find-links cache/wheels-macos --no-deps --require-hashes --no-compile \
      "${PIP_PLATFORM_MACOS[@]}" --target "$lib/site-packages" -r python-macos.lock
    rm -rf work/python-macos.tmp/include work/python-macos.tmp/share work/python-macos.tmp/lib/pkgconfig \
           work/python-macos.tmp/lib/tcl* work/python-macos.tmp/lib/tk* work/python-macos.tmp/lib/itcl* work/python-macos.tmp/lib/thread* \
           "$lib"/{test,idlelib,tkinter,turtledemo,ensurepip,pydoc_data,config-*} "$lib"/site-packages/bin \
           "$lib"/site-packages/pandas/tests "$lib"/site-packages/numpy/{tests,*/tests,_core/include,f2py}
    find work/python-macos.tmp -depth -type d -name __pycache__ -exec rm -rf {} +
    cp -rL work/python-macos.tmp work/python-macos && rm -rf work/python-macos.tmp
    real=work/python-macos/bin/python${PYTHON_VERSION%.*}
    mv "$real" work/python-macos/bin/.python3 && rm -f work/python-macos/bin/* && mv work/python-macos/bin/.python3 work/python-macos/bin/python3
    # Byte-code is the same for one Python version on any machine: the Linux interpreter of
    # that version writes it.
    work/tools/python/bin/python3 -I -m compileall -q -j 0 --invalidation-mode unchecked-hash work/python-macos/lib >/dev/null 2>&1 || true
    for m in markitdown pypdfium2 PIL pandas numpy openpyxl pptx xlrd mammoth olefile onnxruntime; do
      [ -d "work/python-macos/lib/python${PYTHON_VERSION%.*}/site-packages/$m" ] || { echo "macOS python: package $m is missing" >&2; exit 1; }
    done
    echo "$stamp" > work/python-macos/.stamp
  fi
fi

step "assemble $OUT"
rm -rf "$OUT"
mkdir -p "$OUT"/{runtime,models,opencode,bin,licenses,knowledge}
cp -r bundle/. "$OUT"/
for rt in cpu cuda12 cuda13; do
  cp -r work/runtime/$rt "$OUT/runtime/$rt"
  mv "$OUT/runtime/$rt/licenses" "$OUT/licenses/llama.cpp-runtime-$rt"
done
cp work/tools/opencode/opencode "$OUT/opencode/opencode"
cp work/tools/ripgrep/rg "$OUT/bin/rg"
cp -r work/python "$OUT/python" && rm -f "$OUT/python/.stamp"
if [ "$MACOS" = 1 ]; then
  # llama.cpp for macOS: the server and the libraries it loads, each under the name it is
  # asked for (the archive has them as chains of symlinks, which exFAT cannot hold).
  mkdir -p "$OUT/runtime/metal" "$OUT/macos/bin"
  cp work/macos/llama/llama-server "$OUT/runtime/metal/"
  for lib in libllama-server-impl libllama-common.1 libmtmd.1 libllama.1 libggml.1 libggml-cpu.1 \
             libggml-blas.1 libggml-metal.1 libggml-rpc.1 libggml-base.1; do
    cp -L "work/macos/llama/$lib.dylib" "$OUT/runtime/metal/$lib.dylib"
  done
  printf 'build=%s\nsource=%s\n' "$LLAMA_MACOS_BUILD" "$LLAMA_MACOS_URL" > "$OUT/runtime/metal/RUNTIME"
  cp work/macos/opencode/opencode "$OUT/macos/opencode"
  cp work/macos/ripgrep/rg "$OUT/macos/bin/rg"
  cp -r work/python-macos "$OUT/macos/python" && rm -f "$OUT/macos/python/.stamp"
fi
# Models are hard-linked when dist/ and the cache share a filesystem: no second copy.
for id in $MODELS; do
  mkdir "$OUT/models/$id"
  for f in work/models/"$id"/*.gguf; do ln "$f" "$OUT/models/$id/" 2>/dev/null || cp "$f" "$OUT/models/$id/"; done
  grep -v '^#' "models/$id.conf" > "$OUT/models/$id/model.conf"
done
ln work/models/$EMBED/model.gguf "$OUT/knowledge/embed.gguf" 2>/dev/null || cp work/models/$EMBED/model.gguf "$OUT/knowledge/embed.gguf"

cp work/tools/licenses/llama.cpp-LICENSE "$OUT/licenses/llama.cpp-LICENSE.txt"
cp work/tools/licenses/opencode-LICENSE "$OUT/licenses/opencode-LICENSE.txt"
cp work/tools/licenses/Apache-2.0.txt "$OUT/licenses/models-Apache-2.0.txt"
mkdir -p "$OUT/licenses/ripgrep" && cp work/tools/ripgrep/{COPYING,LICENSE-MIT,UNLICENSE} "$OUT/licenses/ripgrep/"
cp "$OUT/python/lib/python${PYTHON_VERSION%.*}/LICENSE.txt" "$OUT/licenses/python-LICENSE.txt"
sed -e "s|@LLAMA_BUILD@|$LLAMA_BUILD|g" -e "s|@LLAMA_MACOS_BUILD@|$LLAMA_MACOS_BUILD|g" -e "s|@OPENCODE_VERSION@|$OPENCODE_VERSION|g" -e "s|@RIPGREP_VERSION@|$RIPGREP_VERSION|g" \
    -e "s|@PYTHON_VERSION@|$PYTHON_VERSION|g" licenses.txt.in | while IFS= read -r line; do
  if [ "$line" != "@MODELS@" ]; then printf '%s\n' "$line"; continue; fi
  sep=
  for id in $MODELS; do
    printf '%sModel: %s, published by %s.\n' "$sep" "$(conf "$id" name)" "$(conf "$id" maker)"
    printf '  Source: Hugging Face, %s\n' "$(conf "$id" source)"
    printf '  Licence: Apache License 2.0  ->  models-Apache-2.0.txt\n'
    if [ -f "models/$id.notice" ]; then cat "models/$id.notice"; fi
    printf '  Files: models/%s/\n' "$id"
    sep=$'\n'
  done
  printf '\nModel: %s, published by %s (the embedding model of knowledge search).\n' "$(conf $EMBED name)" "$(conf $EMBED maker)"
  printf '  Source: Hugging Face, %s\n' "$(conf $EMBED source)"
  printf '  Licence: Apache License 2.0  ->  models-Apache-2.0.txt\n'
  printf '  File: knowledge/embed.gguf\n'
done > "$OUT/licenses/README.txt"

cat > "$OUT/VERSION" <<END
version=$BUNDLE_VERSION
default_model=${MODELS%% *}
models=$MODELS
$(for id in $MODELS; do echo "model.$id=$(conf "$id" name), sha256 $(grep "^$id	llm	" models/models.tsv | cut -f6)"; done)
embed=$(conf $EMBED name), sha256 $(grep "^$EMBED	llm	" models/models.tsv | cut -f6)
llama_cpp=$LLAMA_BUILD
$( [ "$MACOS" = 1 ] && echo "llama_cpp_macos=$LLAMA_MACOS_BUILD" )
platforms=linux-x86_64$( [ "$MACOS" = 1 ] && echo " macos-arm64" )
opencode=$OPENCODE_VERSION
python=$PYTHON_VERSION
built=$(date -u +%Y-%m-%d)
END

find "$OUT" -type d -exec chmod 755 {} +
find "$OUT" -type f -exec chmod 644 {} +
chmod 755 "$OUT/fieldkit" "$OUT/bin/fieldkit" "$OUT/bin/rg" "$OUT/opencode/opencode" "$OUT/python/bin/python3" \
          "$OUT"/runtime/*/ld-linux-x86-64.so.2 "$OUT"/runtime/*/llama-*
[ "$MACOS" = 1 ] && chmod 755 "$OUT/macos/opencode" "$OUT/macos/bin/rg" "$OUT/macos/python/bin/python3"

step "knowledge bases"
KB_DIR=work/knowledge/$PROFILE
if [ -z "${KNOWLEDGE:-}" ] && [ "$PROFILE" != release ]; then
  # A sample of a dozen passages, embedded here with the bundle just assembled (about 20 s
  # on two CPU threads), so that the tests have something to search.
  stamp=$(cat test/knowledge/* bundle/lib/knowledge.py work/models/$EMBED/model.gguf | sha256sum | cut -d' ' -f1)
  if [ "$(cat "$KB_DIR/.sample-stamp" 2>/dev/null)" = "$stamp" ] && [ -f "$KB_DIR/sample.db" ]; then echo "sample: up to date"
  else
    mkdir -p "$KB_DIR" && rm -f "$KB_DIR"/sample.db*
    tmp=$(mktemp -d)
    FIELDKIT_STATE=$tmp FIELDKIT_ACCEL=cpu FIELDKIT_THREADS=${FIELDKIT_THREADS:-2} "$OUT/fieldkit" kb build "$PWD/$KB_DIR/sample.db" \
      --source test/knowledge/source.json test/knowledge
    rm -rf "$tmp"
    echo "$stamp" > "$KB_DIR/.sample-stamp"
  fi
fi
n=0
for f in ${KNOWLEDGE:-"$KB_DIR"/*.db}; do
  [ -f "$f" ] || continue
  ln "$f" "$OUT/knowledge/" 2>/dev/null || cp "$f" "$OUT/knowledge/"
  chmod 644 "$OUT/knowledge/${f##*/}"; n=$((n + 1))
done
if [ $n = 0 ]; then echo "none: the bundle is built without a knowledge base (see kb/README.md for how to make one)"
else
  FIELDKIT_HOME=$PWD/$OUT FIELDKIT_STATE= "$OUT/python/bin/python3" -I -B "$OUT/lib/knowledge.py" list
  { echo; FIELDKIT_HOME=$PWD/$OUT FIELDKIT_STATE= "$OUT/python/bin/python3" -I -B "$OUT/lib/knowledge.py" list --notice; } >> "$OUT/licenses/README.txt"
fi

step "checks"
fail=0
check() { if [ -n "$2" ]; then echo "FAIL: $1"; echo "$2" | head -20; fail=1; else echo "ok: $1"; fi; }
check "only regular files and directories (exFAT has no symlinks)" "$(find "$OUT" ! -type f ! -type d)"
check "no two names that differ only in case" "$(find "$OUT" | tr '[:upper:]' '[:lower:]' | sort | uniq -d)"
check "no characters FAT/exFAT cannot store" "$(find "$OUT" -name '*[\"*:<>?\\|]*' -o -name '* ' -o -name '*.' | grep -v "^$OUT\$" || true)"
check "no name longer than 255 bytes" "$(find "$OUT" -printf '%f\n' | awk 'length($0) > 255')"
if [ "$MACOS" = 1 ]; then
  check "macOS: every library llama-server loads is beside it" "$(work/tools/python/bin/python3 -I scripts/macho.py closed "$OUT/runtime/metal" || true)"
  check "macOS: only arm64 Mach-O programs in the macOS parts" "$(for d in runtime/metal macos; do work/tools/python/bin/python3 -I scripts/macho.py arm64 "$OUT/$d" || true; done)"
fi
check "no reference to the build machine in the launcher" "$(grep -n "$PWD" "$OUT/fieldkit" "$OUT/lib/ingest.py" "$OUT/lib/knowledge.py" || true)"
[ $fail = 0 ] || exit 1

step "MANIFEST.sha256"
(cd "$OUT" && find . -type f ! -name MANIFEST.sha256 -print0 | sort -z | xargs -0 sha256sum > MANIFEST.sha256)
chmod 644 "$OUT/MANIFEST.sha256"

bytes=$(du -sb "$OUT" | cut -f1)
echo
echo "Built $OUT: $(find "$OUT" -type f | wc -l) files, $((bytes / 1000000000)).$(( (bytes % 1000000000) / 100000000 )) GB"
echo "Copy it to a drive formatted exFAT, NTFS or ext4 (not FAT32: the model is one file over 4 GB):"
echo "    cp -r $OUT /media/\$USER/<drive>/ && sync"
