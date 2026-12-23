#!/usr/bin/env bash
# The launcher's macOS paths, as far as a Linux machine can walk them. A Mac's programs
# cannot run here, so this is NOT a test of the macOS build: it only proves that the
# launcher's own logic for macOS holds together (which programs it picks, how it reads the
# machine, starting servers without setsid, bash 3.2). The real check is test/host-check.sh
# on a Mac.
#
#   test/macos-sim.sh [bundle-dir] [image]      (default: the tiny bundle on debian:12)
#
# How: a copy of the bundle (hard links) in which the four macOS programs are replaced by
# stand-ins that start the Linux ones; uname, sysctl, vm_stat, sw_vers and "stat -f" answer
# as a Mac would; setsid is hidden; bash is 3.2. Then the usual in-container.sh.
set -euo pipefail
unset CDPATH
cd "$(dirname "$0")/.."
SRC=$(cd "${1:-dist/fieldkit-tiny}" && pwd)
IMAGE=${2:-debian:12}
SIM=$PWD/work/macos-sim
[ -f "$SRC/runtime/metal/llama-server" ] || { echo "$SRC has no programs for macOS (built with MACOS=0?)" >&2; exit 1; }
rm -rf "$SIM" && mkdir -p "$SIM/stubs"
trap 'rm -rf "$SIM"' EXIT
cp -al "$SRC" "$SIM/bundle" && rm -rf "$SIM/bundle/state"

stand_in() {  # stand_in FILE SHELL-TEXT: replace a macOS program of the copy
  rm -f "$SIM/bundle/$1"
  printf '#!/bin/sh\n%s\n' "$2" > "$SIM/bundle/$1"
  chmod 755 "$SIM/bundle/$1"
}
L=/opt/fieldkit
stand_in runtime/metal/llama-server 'case " $* " in *" --list-devices "*)
  echo "Available devices:"; echo "  MTL0: Apple M2 (simulated) (${SIM_GPU_MIB:-10922} MiB, ${SIM_GPU_MIB:-10922} MiB free)"; exit 0 ;;
esac
exec '$L'/runtime/cpu/ld-linux-x86-64.so.2 --inhibit-cache --library-path '$L'/runtime/cpu --argv0 llama-server '$L'/runtime/cpu/llama-server "$@"'
stand_in macos/opencode "exec $L/opencode/opencode \"\$@\""
stand_in macos/bin/rg "exec $L/bin/rg \"\$@\""
stand_in macos/python/bin/python3 "exec $L/python/bin/python3 \"\$@\""

stub() { printf '#!/bin/sh\n%s\n' "$2" > "$SIM/stubs/$1"; chmod 755 "$SIM/stubs/$1"; }
stub uname 'case "$1" in -s) echo Darwin ;; -m) echo arm64 ;; -r) echo 24.1.0 ;; *) exec /usr/bin/uname "$@" ;; esac'
stub sysctl '[ "$1" = -n ] && shift
case "$1" in
  hw.optional.arm64) echo 1 ;;
  hw.ncpu) nproc ;;
  hw.memsize) awk "/MemTotal/ { printf \"%.0f\\n\", \$2 * 1024 }" /proc/meminfo ;;
  machdep.cpu.brand_string) echo "Apple M2 (simulated)" ;;
  *) exit 1 ;;
esac'
stub sw_vers 'echo 15.1'
stub vm_stat 'cat <<END
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                              201234.
Pages active:                            301234.
Pages inactive:                          101234.
Pages speculative:                        11234.
Pages throttled:                              0.
Pages wired down:                        151234.
Pages purgeable:                           5123.
END'
stub stat 'if [ "$1" = -f ] && [ "$2" = %z ]; then shift 2; exec /usr/bin/stat -c %s "$@"; fi
exec /usr/bin/stat "$@"'

export EXTRA_PATH=/sim
export DOCKER_RUN_OPTS="${DOCKER_RUN_OPTS:-} -v $SIM/stubs:/sim:ro -v /dev/null:/usr/bin/setsid:ro -e SIM_GPU_MIB=${SIM_GPU_MIB:-10922}"
rc=0
test/bash32.sh "$SIM/bundle" "$IMAGE" || rc=$?
rm -rf "$SIM"
exit $rc
