#!/usr/bin/env bash
# Turn one official llama.cpp server image into a hermetic, relocatable runtime directory.
#
#   scripts/extract-runtime.sh <image-ref> <out-dir>
#
# The result is one flat directory with no symlinks: the llama.cpp programs and backends,
# every shared library they need (named the way the loader asks for them), the C library
# and the dynamic loader itself. Nothing in it refers to the host, so it starts on any
# x86_64 Linux regardless of the host's glibc:
#
#   <out-dir>/ld-linux-x86-64.so.2 --library-path <out-dir> <out-dir>/llama-server ...
#
# Not copied: the NVIDIA driver libraries (libcuda, libnvidia-*). Those must match the
# kernel module and always come from the host.
set -euo pipefail

IMAGE="${1:?usage: extract-runtime.sh <image-ref> <out-dir>}"
OUT="${2:?usage: extract-runtime.sh <image-ref> <out-dir>}"
DOCKER="${DOCKER:-docker}"

rm -rf "$OUT"
mkdir -p "$OUT"

$DOCKER run --rm --network none --entrypoint /bin/bash "$IMAGE" -c '
set -euo pipefail
out=$(mktemp -d)
declare -A want covered

is_elf() { [ "$(head -c 4 "$1" | od -An -c | tr -d " ")" = "177ELF" ]; }

for f in /app/*; do
  [ -f "$f" ] && [ ! -L "$f" ] && is_elf "$f" || continue
  while read -r name arrow path _; do
    [ "$arrow" = "=>" ] || continue
    case "$path" in /*) ;; *) continue ;; esac
    case "$name" in libcuda.so*|libnvidia*|libnvcuvid*) continue ;; esac
    want[$name]=$(readlink -f "$path")
  done < <(LD_LIBRARY_PATH="/app${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ldd "$f" 2>/dev/null || true)
done

# The loader, and the parts of glibc that host driver libraries ask for by name.
libc=${want[libc.so.6]}
libdir=$(dirname "$libc")
loader=$(readlink -f /lib64/ld-linux-x86-64.so.2)
cp "$loader" "$out/ld-linux-x86-64.so.2"
for extra in libdl.so.2 libpthread.so.0 librt.so.1 libresolv.so.2 libutil.so.1 libanl.so.1; do
  [ -e "$libdir/$extra" ] && want[$extra]=$(readlink -f "$libdir/$extra")
done

for name in "${!want[@]}"; do
  cp "${want[$name]}" "$out/$name"
  covered[${want[$name]}]=1
done
# Everything else in /app (programs, backends that are opened by file name).
for f in /app/*; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  [ -n "${covered[$f]:-}" ] && continue
  cp "$f" "$out/"
done

# Licences of what was copied, for redistribution.
mkdir -p "$out/licenses"
for d in /usr/share/doc/libc6 /usr/share/doc/libstdc++6 /usr/share/doc/libgcc-s1 \
         /usr/share/doc/libgomp1 /usr/share/doc/libssl3* /usr/share/doc/openssl \
         /usr/share/doc/zlib1g /usr/share/doc/libzstd1 /usr/share/doc/libcurl4*; do
  [ -f "$d/copyright" ] && cp -L "$d/copyright" "$out/licenses/$(basename "$d").txt"
done
for f in /NGC-DL-CONTAINER-LICENSE /usr/local/cuda*/EULA.txt /usr/local/cuda*/LICENSE \
         /usr/share/doc/cuda-cudart-*/copyright /usr/share/doc/libcublas-*/copyright; do
  [ -f "$f" ] && cp -L "$f" "$out/licenses/nvidia-$(echo "$f" | tr / _ | sed "s/^_//").txt"
done
( . /etc/os-release; echo "base=$PRETTY_NAME"; echo "glibc=$(ldd --version | head -1 | sed "s/.* //")" ) > "$out/RUNTIME"

chmod -R u+rwX,go+rX "$out"
tar -C "$out" -cf - .
' | tar -C "$OUT" -xf -

echo "image=$IMAGE" >> "$OUT/RUNTIME"
if find "$OUT" -type l | grep -q .; then echo "symlinks in $OUT" >&2; exit 1; fi
[ -x "$OUT/llama-server" ] && [ -f "$OUT/ld-linux-x86-64.so.2" ] || { echo "incomplete runtime in $OUT" >&2; exit 1; }
du -sh "$OUT" | sed 's/^/runtime: /'
