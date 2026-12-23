#!/usr/bin/env bash
# Measure what each model of a bundle takes on an NVIDIA GPU: the figures behind gpu_min_mib
# and gpu_full_mib in models/<id>.conf, which the launcher uses to say how a model fits a
# machine. Run it on a GPU with enough free memory for the largest model at full context
# (or accept the extrapolated figure it prints when that does not fit).
#
#   test/gpu-memory.sh <bundle-dir> [model-id...]
#
# For each model: start its server through the launcher with 16384, 32768, 65536 and 131072
# tokens of context per conversation (two conversations, vision loaded), read the server's
# memory from nvidia-smi, stop it. Memory grows linearly with the context, so a size that
# does not fit is extrapolated from the two largest that did.
set -u
unset CDPATH
B=$(cd "${1:?usage: gpu-memory.sh <bundle-dir> [model-id...]}" && pwd) || exit 1; shift
G=$B/fieldkit
own_state=0
if [ -z "${FIELDKIT_STATE:-}" ]; then FIELDKIT_STATE=$(mktemp -d); own_state=1; fi
export FIELDKIT_STATE
trap '"$G" stop > /dev/null 2>&1; [ $own_state = 1 ] && rm -rf "$FIELDKIT_STATE"' EXIT
IDS=${*:-$(FIELDKIT_MODEL= "$G" models 2>/dev/null | sed -n 's/^  \([a-z0-9][^ ]*\)  .*/\1/p')}
"$G" stop > /dev/null 2>&1
for id in $IDS; do
  prev_c= prev_m= last_c= last_m=
  for ctx in 16384 32768 65536 131072; do
    if FIELDKIT_CTX=$ctx FIELDKIT_START_TIMEOUT=900 "$G" _server -m "$id" --gpu > /dev/null 2> "$FIELDKIT_STATE/gpu-memory.err"; then
      pid=$(sed -n 's/^pid=//p' "$FIELDKIT_STATE/run/server-$id")
      sleep 2
      mib=$(nvidia-smi --query-compute-apps=pid,used_memory --format=csv,noheader,nounits | awk -F', ' -v p="$pid" '$1 == p { print $2 }')
      echo "$id  ctx $ctx  ${mib:-?} MiB"
      prev_c=$last_c prev_m=$last_m last_c=$ctx last_m=$mib
    else
      if [ -n "$prev_m" ]; then
        echo "$id  ctx $ctx  does not fit here; extrapolated: $(( last_m + (last_m - prev_m) * (ctx - last_c) / (last_c - prev_c) )) MiB"
      else
        echo "$id  ctx $ctx  does not fit here ($(tail -n 1 "$FIELDKIT_STATE/gpu-memory.err"))"
      fi
    fi
    "$G" stop > /dev/null 2>&1
    sleep 2
  done
done
