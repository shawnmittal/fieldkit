#!/usr/bin/env bash
# The whole check with the real models on one real host, as an ordinary user:
#
#   bash test/host-check.sh /path/to/fieldkit [results-dir]
#
# For every model in the folder: the same checks as the distribution matrix (in-container.sh:
# doctor, document conversion including pages read by the model's vision, a question answered
# from the documents, a second model, nothing left behind), then reasoning on/off, then speed
# and peak memory. At the end: both models at once, and a conversation continued on the other
# model. On a host with an NVIDIA GPU it first proves where each model runs (gpu-check.sh),
# with each CUDA runtime the driver allows.
#   FIELDKIT_ACCEL=cpu   run the lot on the CPU even if there is a GPU
#   MODELS="id ..."   only these models
#   RUNTIMES="cuda13" only these CUDA runtimes in the GPU proof (default: all the driver allows)
#   KEEP=1            hold each model's server open between the steps instead of letting it
#                     stop and load again each time (minutes per load from a USB drive); the
#                     "server stopped" checks are then left out
# Needs bash, coreutils, grep, sed, awk; nvidia-smi for the GPU parts. Writes to the bundle's
# state/ and to the results directory only.
set -u
unset CDPATH
B=$(cd "${1:?usage: host-check.sh <bundle-dir> [results-dir]}" && pwd) || exit 1
T=$(cd "$(dirname "$0")" && pwd) || exit 1
R=${2:-$PWD/host-check-$(date +%Y%m%d-%H%M%S)}
mkdir -p "$R" && R=$(cd "$R" && pwd) || exit 1
G=$B/fieldkit
S=${FIELDKIT_STATE:-$B/state}      # where the bundle keeps its state
SAMPLER= keeper=
trap '[ -n "$SAMPLER" ] && kill "$SAMPLER" 2>/dev/null; [ -n "$keeper" ] && { kill "$keeper" 2>/dev/null; rm -f "$S/run/sessions/$keeper"; }' EXIT
fail=0
say()   { echo; echo "=== $*"; }
pass()  { echo "PASS  $1"; }
flunk() { echo "FAIL  $1"; fail=1; }
note()  { echo "NOTE  $1"; }

# Peak memory of the bundle's model servers, sampled while a step runs: resident RAM always,
# GPU memory when there is a GPU.
sample_start() {
  : > "$R/.rss" ; : > "$R/.vram"
  ( while :; do
      ps -axo rss=,args= 2>/dev/null | awk -v b="$B/runtime/" 'index($0, b) { s += $1 } END { print s + 0 }' >> "$R/.rss"
      [ $GPU = 1 ] && nvidia-smi --query-compute-apps=process_name,used_memory --format=csv,noheader,nounits 2>/dev/null |
        awk -F', ' -v b="$B/runtime/" 'index($1, b) { s += $2 } END { print s + 0 }' >> "$R/.vram"
      sleep 2
    done ) & SAMPLER=$!
}
sample_stop() {
  kill $SAMPLER 2>/dev/null; wait $SAMPLER 2>/dev/null; SAMPLER=
  PEAK_RSS=$(sort -n "$R/.rss" | tail -1); PEAK_VRAM=$(sort -n "$R/.vram" | tail -1)
  echo "peak server memory: $(( ${PEAK_RSS:-0} / 1024 )) MiB RAM$([ $GPU = 1 ] && echo ", ${PEAK_VRAM:-0} MiB GPU")"
}
# Tokens and tokens/second over a server log: what was read (prompt) and what was written.
speed() {
  awk 'function add(kind,   i) { for (i = 2; i < NF - 1; i++) if ($i == "ms" && $(i+1) == "/") { ms[kind] += $(i-1); tok[kind] += $(i+2); return } }
       /prompt eval time/ { add("p"); next }
       /eval time/        { add("e") }
       END { if (ms["p"] > 0) printf "read  %d tokens at %.0f tokens/s\n", tok["p"], tok["p"] * 1000 / ms["p"]
             if (ms["e"] > 0) printf "wrote %d tokens at %.1f tokens/s\n", tok["e"], tok["e"] * 1000 / ms["e"] }' "$@" 2>/dev/null
}
timed() { # timed LABEL OUTFILE command...   runs it, prints seconds and the last line of the answer
  local label=$1 out=$2 t0 rc; shift 2
  t0=$(date +%s); "$@" > "$out" 2> "$out.err"; rc=$?
  echo "$label: exit $rc, $(( $(date +%s) - t0 )) s, answer: $(tr '\n' ' ' < "$out" | cut -c1-160)"
  return $rc
}

say "host"
if [ "$(uname -s)" = Darwin ]; then
  echo "macOS $(sw_vers -productVersion 2>/dev/null), kernel $(uname -r), bash $BASH_VERSION"
  echo "$(sysctl -n machdep.cpu.brand_string 2>/dev/null), $(sysctl -n hw.ncpu 2>/dev/null) threads, $(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824 )) GiB RAM"
else
  . /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-unknown}, kernel $(uname -r), $(ldd --version 2>/dev/null | head -1)"
  echo "$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | sed 's/^ //'), $(nproc) threads, $(awk '/MemTotal/ { printf "%d GiB RAM", $2 / 1048576 }' /proc/meminfo)"
  echo "FIPS mode: $(cat /proc/sys/crypto/fips_enabled 2>/dev/null || echo n/a), SELinux: $(getenforce 2>/dev/null || echo n/a)"
fi
GPU=0
if [ "${FIELDKIT_ACCEL:-}" != cpu ] && command -v nvidia-smi > /dev/null 2>&1 && nvidia-smi -L > /dev/null 2>&1; then
  GPU=1; nvidia-smi --query-gpu=index,name,driver_version,memory.total,memory.used --format=csv
fi
cat "$B/VERSION"

say "verify"
"$G" verify > "$R/verify.out" 2>&1 && pass "every file matches its checksum" || { flunk "verify"; tail -5 "$R/verify.out"; }
"$G" stop > /dev/null 2>&1

IDS=${MODELS:-$(FIELDKIT_MODEL= "$G" models | sed -n 's/^  \([a-z0-9][^ ]*\)  .*/\1/p')}
for id in $IDS; do
  export FIELDKIT_MODEL=$id
  D=$R/$id; mkdir -p "$D/ws"

  if [ $GPU = 1 ]; then
    drv=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -1); drv=${drv%%.*}
    rts=cuda12; [ "$drv" -ge 580 ] && rts="cuda13 cuda12"
    rts=${RUNTIMES:-$rts}
    for rt in $rts; do
      say "$id: on the GPU with the $rt runtime"
      FIELDKIT_ACCEL=$rt bash "$T/gpu-check.sh" "$B" "$id" > "$D/gpu-$rt.out" 2>&1 && pass "$id answers on the GPU ($rt)" || flunk "$id on the GPU ($rt)"
      grep -E "will use|^PASS|^FAIL|took|n_ctx_slot" "$D/gpu-$rt.out"; speed "$D/gpu-$rt.out"
    done
  fi

  keeper=
  if [ "${KEEP:-0}" = 1 ]; then
    # A session that does nothing but exist: while it lives, the model server is not stopped.
    sleep 86400 & keeper=$!
    mkdir -p "$S/run/sessions" && echo "$id" > "$S/run/sessions/$keeper"
  fi

  say "$id: documents, vision, question from the documents"
  rm -rf "$S/logs"; sample_start; t0=$(date +%s)
  BUNDLE=$B WS=$D/ws FIXTURES=$T/fixtures FAKE_LLM=$T/fake-llm.py KEEP_SERVER=${KEEP:-0} bash "$T/in-container.sh" > "$D/checks.out" 2>&1 || fail=1
  cat "$D/checks.out"; echo "took $(( $(date +%s) - t0 )) s"; sample_stop
  cp -r "$S/logs" "$D/logs-checks" 2>/dev/null; speed "$D"/logs-checks/server-$id.log
  grep -h "n_ctx_slot\|offloaded .* layers" "$D"/logs-checks/server-$id.log 2>/dev/null | sort -u | head -3

  say "$id: reasoning off and on"
  Q="A bat and a ball cost 1.10 in total. The bat costs 1.00 more than the ball. What does the ball cost? End your answer with the amount as a number."
  levels="off on"; grep -q '^reasoning=effort' "$B/models/$id/model.conf" && levels="off low on max"
  cd "$D/ws" || exit 1
  for lv in $levels; do
    "$G" stop > /dev/null 2>&1      # the reasoning setting belongs to the server: a new one per level
    rm -rf "$S/logs"
    FIELDKIT_THINK=$lv timed "think=$lv" "$D/think-$lv.out" "$G" ask "$Q" && grep -q '0\.05\|five cents\|5 cents' "$D/think-$lv.out" && pass "$id think=$lv: right answer" || flunk "$id think=$lv"
    speed "$S"/logs/server-$id.log | sed -n 2p; cp "$S/logs/server-$id.log" "$D/server-think-$lv.log" 2>/dev/null
  done
  [ -n "$keeper" ] && { kill "$keeper" 2>/dev/null; rm -f "$S/run/sessions/$keeper"; keeper=; }
  "$G" stop > /dev/null 2>&1
done
unset FIELDKIT_MODEL

set -- $IDS
if [ $# -ge 2 ]; then
  say "both models at once"
  W=$R/both; mkdir -p "$W" && cd "$W" || exit 1
  sample_start
  "$G" -m "$1" ask "Reply with exactly one word: pong" > a.out 2> a.err & p1=$!
  "$G" -m "$2" ask "Reply with exactly one word: pong" > b.out 2> b.err & p2=$!
  sleep 20; "$G" status > status-during.out 2>&1
  wait $p1; r1=$?; wait $p2; r2=$?
  sample_stop
  grep -h '^Starting' a.err b.err
  [ $r1 = 0 ] && grep -qi pong a.out && pass "$1 answered while $2 was loaded" || { flunk "$1 beside $2 (exit $r1)"; tail -5 a.err; }
  [ $r2 = 0 ] && grep -qi pong b.out && pass "$2 answered while $1 was loaded" || { flunk "$2 beside $1 (exit $r2)"; tail -5 b.err; }

  say "a conversation continued on the other model"
  "$G" -m "$1" ask "Remember this word for later: heliotrope. Reply with OK." > c1.out 2> c1.err
  "$G" -m "$2" -c ask "Which word did I ask you to remember? Reply with that word only." > c2.out 2> c2.err
  grep -qi heliotrope c2.out && pass "$2 continued the conversation $1 started" || { flunk "continue on the other model"; tail -n 3 c2.out c2.err; }
fi

"$G" stop > /dev/null 2>&1
say "afterwards"
"$G" status 2>&1 | head -3
left=$(ps -axo args= | grep -F "$B/runtime/" | grep -v grep | head -3)
[ -z "$left" ] && pass "no model server left running" || flunk "still running: $left"
rm -f "$R/.rss" "$R/.vram"
echo; [ $fail = 0 ] && echo "HOST RESULT ok" || echo "HOST RESULT failed"
echo "details in $R"
exit $fail
