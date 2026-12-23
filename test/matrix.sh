#!/usr/bin/env bash
# Run the bundle on a range of distributions, offline, as an unprivileged user.
#
#   test/matrix.sh [bundle-dir] [image...]
#
# Each image gets: no network, read-only root, a tmpfs /tmp mounted noexec (as on hardened
# hosts), an empty home, and the bundle mounted writable at /opt/fieldkit (its state/ directory
# is wiped between runs). Uses the CPU; GPU paths need real hardware (see test/gpu-check.sh).
#   DOCKER=...  docker command (default docker)       ADD_OPTS=--no-ocr  skip the vision steps
#   BUNDLE_RO=1  mount the bundle read-only, as from a write-protected drive; /tmp then
#                allows execution, because the state has to live somewhere
#   FIELDKIT_THREADS=N  limit CPU threads             DOCKER_RUN_OPTS="--cpus 2"  extra docker run options
set -u
unset CDPATH
cd "$(dirname "$0")/.." || exit 1
DOCKER=${DOCKER:-docker}
BUNDLE=$(cd "${1:-dist/fieldkit-test}" && pwd) || exit 1
[ -x "$BUNDLE/fieldkit" ] || { echo "No launcher in $BUNDLE" >&2; exit 1; }
shift || true
IMAGES=("$@")
[ ${#IMAGES[@]} -gt 0 ] || IMAGES=(rockylinux:8 rockylinux:9 ubuntu:20.04 ubuntu:24.04 debian:12 opensuse/leap:15.6 fedora:43)
WORK=$(mktemp -d) || exit 1
trap 'rm -rf "$BUNDLE/state" "$WORK"' EXIT
RO= TMPFS=/tmp:noexec
[ "${BUNDLE_RO:-0}" = 1 ] && RO=:ro TMPFS=/tmp:exec
rc=0
for image in "${IMAGES[@]}"; do
  rm -rf "$BUNDLE/state" "$WORK/ws"; mkdir -p "$WORK/ws"
  echo "=== $image"
  $DOCKER run --rm --network none --read-only --tmpfs $TMPFS --tmpfs /home/u:uid=$(id -u),gid=$(id -g) \
    -e HOME=/home/u -e ADD_OPTS="${ADD_OPTS:-}" -e FIELDKIT_THREADS="${FIELDKIT_THREADS:-}" -u "$(id -u):$(id -g)" ${DOCKER_RUN_OPTS:-} \
    -v "$BUNDLE":/opt/fieldkit$RO -e BUNDLE_RO="${BUNDLE_RO:-0}" -v "$WORK/ws":/ws -v "$PWD/test/fixtures":/fixtures:ro -v "$PWD/test/in-container.sh":/in-container.sh:ro -v "$PWD/test/fake-llm.py":/fake-llm.py:ro \
    "$image" bash /in-container.sh || rc=1
done
rm -rf "$BUNDLE/state" "$WORK"
[ $rc = 0 ] && echo "MATRIX ok" || echo "MATRIX failed"
exit $rc
