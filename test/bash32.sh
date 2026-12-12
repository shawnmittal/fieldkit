#!/usr/bin/env bash
# Run the distribution test with bash 3.2 as "bash": the bash a Mac comes with, and so the
# oldest one the launcher (and in-container.sh) must work with. Needs docker and, the first
# time, network access to pull the bash:3.2 image.
#
#   test/bash32.sh [bundle-dir] [image...]        (default: the tiny bundle on debian:12)
#
# The bash binary is taken out of the official bash:3.2 image (musl) with the two libraries
# it needs, and put first in PATH of the test container.
set -euo pipefail
cd "$(dirname "$0")/.."
DOCKER=${DOCKER:-docker}
IMAGE=bash:3.2@sha256:c96e207d53f6a1cd1758e53319fb534940b0715547f0db50b498e36db743015a
D=$PWD/work/bash32
if [ ! -x "$D/bin/bash" ]; then
  rm -rf "$D" && mkdir -p "$D/bin" "$D/lib"
  id=$($DOCKER create "$IMAGE")
  $DOCKER cp -L "$id:/usr/local/bin/bash" "$D/lib/bash"
  $DOCKER cp -L "$id:/lib/ld-musl-x86_64.so.1" "$D/lib/ld-musl-x86_64.so.1"
  $DOCKER cp -L "$id:/usr/lib/libncursesw.so.6" "$D/lib/libncursesw.so.6"
  $DOCKER rm "$id" > /dev/null
  printf '#!/bin/sh\nexec /bash32/lib/ld-musl-x86_64.so.1 --library-path /bash32/lib /bash32/lib/bash "$@"\n' > "$D/bin/bash"
  chmod 755 "$D/bin/bash" "$D/lib/bash" "$D/lib/ld-musl-x86_64.so.1"
fi
bundle=${1:-dist/fieldkit-tiny}; [ $# -gt 0 ] && shift
[ $# -gt 0 ] || set -- debian:12
# EXTRA_PATH: directories to put before it (macos-sim.sh has stand-ins for macOS commands there).
export DOCKER_RUN_OPTS="${DOCKER_RUN_OPTS:-} -v $D:/bash32:ro -e PATH=${EXTRA_PATH:+$EXTRA_PATH:}/bash32/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
exec test/matrix.sh "$bundle" "$@"
