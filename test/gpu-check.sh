#!/usr/bin/env bash
# Run on a host with an NVIDIA GPU, from anywhere:   bash /path/to/repo/test/gpu-check.sh /path/to/fieldkit [model]
# Shows what the launcher detects, forces the GPU (FIELDKIT_ACCEL=cuda12 or cuda13 picks the runtime) for one question, and proves where the
# model ran: the bundle's server must appear in nvidia-smi's process list while it answers.
# Writes only to the bundle's state/ and a temporary working directory.
set -u
B=$(cd "${1:?usage: gpu-check.sh <bundle-dir> [model]}" && pwd)
[ -n "${2:-}" ] && export FIELDKIT_MODEL=$2
nvidia-smi --query-gpu=index,name,driver_version,memory.total,memory.used --format=csv 2>&1
echo
"$B/fieldkit" doctor || exit 1
echo
work=$(mktemp -d) && cd "$work" || exit 1
start=$(date +%s)
FIELDKIT_ACCEL=${FIELDKIT_ACCEL:-gpu} "$B/fieldkit" ask "Reply with exactly one word: pong" > ask.out 2>&1 &
ask=$!
seen=
while kill -0 $ask 2>/dev/null; do
  line=$(nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv,noheader 2>/dev/null | grep -F "$B/runtime/" | head -1)
  [ -n "$line" ] && seen=$line
  sleep 0.5
done
wait $ask; rc=$?
tail -5 ask.out
echo "(exit $rc, took $(( $(date +%s) - start )) s including model load)"
echo
if [ -n "$seen" ]; then echo "PASS  on the GPU while answering: $seen"
else echo "FAIL  the bundle's server never appeared in nvidia-smi's process list"; rc=1; fi
echo
echo "From the server log:"
cat "$B"/state/logs/server-*.log | grep -E "n_ctx_slot|eval time| E " | tail -12
cd / && rm -rf "$work"
exit $rc
