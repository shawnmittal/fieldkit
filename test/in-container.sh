#!/usr/bin/env bash
# Runs inside a distribution image (see matrix.sh): exercise the bundle the way a user would,
# with no network, a read-only root filesystem and an unprivileged user.
#   /opt/fieldkit   the bundle     /ws   an empty working directory        /fixtures   test documents
#   /fake-llm.py a stand-in model server for the knowledge tool check (FAKE_LLM; skipped when absent)
# BUNDLE, WS and FIXTURES override those paths, so the same checks run on a real host
# (see host-check.sh); FIELDKIT_MODEL then picks the model under test.
# Uses bash and coreutils only; minimal images have little else. It also runs on a Mac
# (bash 3.2, BSD tools): keep it to what both understand.
set -u
B=${BUNDLE:-/opt/fieldkit}
G=$B/fieldkit
MAC=0; [ "$(uname -s)" = Darwin ] && MAC=1
PY=$B/python/bin/python3; [ $MAC = 1 ] && PY=$B/macos/python/bin/python3
# Where a program might leave something behind outside the folder.
places() {
  if [ $MAC = 1 ]; then ls -A "$HOME" "$HOME/.config" "$HOME/.cache" "$HOME/.local/share" "$HOME/.local/state" "$HOME/Library/Application Support" "$HOME/Library/Caches" 2>/dev/null | grep -i -e opencode -e fieldkit -e llama
  else ls -A /tmp "$HOME" 2>/dev/null; fi
}
FX=${FIXTURES:-/fixtures}
fail=0
pass() { echo "PASS  $1"; }
flunk() { echo "FAIL  $1"; fail=1; }
has() { # has NAME PATTERN FILE
  if grep -qiE -- "$2" "$3" 2>/dev/null; then pass "$1"; else flunk "$1"; echo "----- $3"; tail -n 25 "$3" 2>/dev/null; echo "-----"; fi
}
# After a session the servers must be gone. (Not checked when host-check.sh holds the model
# server open between the steps, KEEP_SERVER=1: reloading it from a slow drive takes minutes.)
gone() { [ "${KEEP_SERVER:-0}" = 1 ] && return 0; "$G" status > status.out 2>&1; has "$1" 'not running' status.out; }
cd "${WS:-/ws}" || exit 1
before=$(places)
# A bundle built with the "tiny" profile carries a toy model: everything runs, but what the
# model says is not checked and it is not asked to read images.
PLUMBING=0; grep -q "plumbing test" "$B/VERSION" && { PLUMBING=1; ADD_OPTS="${ADD_OPTS:---no-ocr}"; }
# A toy model can ramble until the output limit; a small context keeps that limit low.
[ $PLUMBING = 1 ] && export FIELDKIT_CTX="${FIELDKIT_CTX:-8192}"
if [ $MAC = 1 ]; then echo "## macOS $(sw_vers -productVersion 2>/dev/null), bash $BASH_VERSION"
else . /etc/os-release 2>/dev/null; echo "## ${PRETTY_NAME:-unknown}, $(ldd --version 2>/dev/null | head -1)"; fi

"$G" doctor > doctor.out 2>&1;                                   has "doctor says Ready" '^Ready\.' doctor.out
[ $MAC = 1 ] && has "doctor finds the Mac's GPU" 'will use +GPU .*Metal\)' doctor.out
"$G" add ${ADD_OPTS:-} "$FX" > add.out 2>&1;                 has "add: no failures" ' 0 failed' add.out
has "pdf text with page marker"   '^## Page 1' docs/fixtures/observatory-briefing.pdf.md
has "pdf content"                 'Varga-Thompson' docs/fixtures/observatory-briefing.pdf.md
has "docx content"                'Eklund-Reyes' docs/fixtures/staff-memo.docx.md
has "xlsx content"                'Marrow Point.*4310' docs/fixtures/fuel-deliveries.xlsx.md
has "pptx content"                '1,284 metres' docs/fixtures/tunnel-survey.pptx.md
has "index lists documents"       'tunnel-survey.pptx.md' docs/INDEX.md
if [ -z "${ADD_OPTS:-}" ]; then
  has "scanned pdf read by the model" '31-7-44' docs/fixtures/scanned-notice.pdf.md
  has "image read by the model"       'Brennan-Shah' docs/fixtures/keyholder-notice.png.md
fi

"$G" ask "What is the emergency shutdown code word in the relay station manual? Search the files under docs/." > ask.out 2> ask.err; ask_rc=$?
if [ $PLUMBING = 1 ]; then
  if [ $ask_rc = 0 ] && [ -s ask.out ]; then pass "ask ran to the end (toy model, answer not checked)"; else flunk "ask exit code $ask_rc"; tail -n 20 ask.err; fi
else
  has "ask answers from the document" 'cobalt lantern' ask.out
fi
gone "server stopped after the session"

# A second model, when the folder has one: picked by name, with its own server.
ids=$(FIELDKIT_MODEL= "$G" models 2>/dev/null | sed -n 's/^  \([a-z0-9][^ ]*\)  .*/\1/p')
first=${FIELDKIT_MODEL:-$(echo "$ids" | head -1)}   # the default is listed first; FIELDKIT_MODEL must be a full id here
second=$(echo "$ids" | grep -vxF -- "$first" | head -1)
if [ -n "$second" ]; then
  second_name=$(sed -n 's/^name=//p' "$B/models/$second/model.conf" 2>/dev/null)
  "$G" -m "$second" ask "Reply with exactly one word: pong" > ask2.out 2> ask2.err; ask_rc=$?
  if grep -qF -- "Starting ${second_name:-$second} on " ask2.err 2>/dev/null; then pass "second model ($second) is the one that starts"
  else flunk "second model ($second) is the one that starts"; echo "----- ask2.err"; tail -n 25 ask2.err 2>/dev/null; echo "-----"; fi
  if [ $PLUMBING = 1 ]; then
    if [ $ask_rc = 0 ] && [ -s ask2.out ]; then pass "second model: ask ran to the end (toy model, answer not checked)"; else flunk "second model: ask exit code $ask_rc"; tail -n 20 ask2.err; fi
  else
    has "second model answers" 'pong' ask2.out
  fi
  "$G" -m no-such-model doctor > nomodel.out 2>&1;               has "unknown model name is refused with the list" "$second" nomodel.out
  gone "server stopped after the second model's session"
  # Which model to use is the user's choice and is kept; the listing says how each fits here.
  "$G" models > models.out 2>&1;                                 has "models says how each model fits this machine" '^ +here: ' models.out
  has "models recommends one" 'recommended on this machine' models.out
  default=$(echo "$ids" | head -1)
  "$G" use "$second" > use.out 2>&1
  if [ "${BUNDLE_RO:-0}" = 1 ]; then
    has "use on a read-only folder points to FIELDKIT_MODEL" 'FIELDKIT_MODEL=' use.out
  else
    FIELDKIT_MODEL= "$G" models 2>/dev/null | sed -n 's/^  \([a-z0-9][^ ]*\)  .*/\1/p' | head -1 > use.first
    has "use keeps the chosen model as the default" "^$second\$" use.first
    "$G" use "$default" > /dev/null 2>&1
    FIELDKIT_MODEL= "$G" models 2>/dev/null | sed -n 's/^  \([a-z0-9][^ ]*\)  .*/\1/p' | head -1 > use.first
    has "use puts the folder's own default back" "^$default\$" use.first
  fi
fi

# Knowledge search, when the folder has a knowledge base. The sample one (test and tiny
# builds) holds invented facts, so what is found can be checked exactly.
if ls "$B"/knowledge/*.db > /dev/null 2>&1 && [ -f "$B/knowledge/embed.gguf" ]; then
  has "doctor sees the knowledge base" '^  knowledge    .*articles' doctor.out
  "$G" kb > kb.out 2>&1;                                         has "kb lists the knowledge base" 'passages' kb.out
fi
if [ -f "$B/knowledge/sample.db" ]; then
  # (--kb: a folder may hold other knowledge bases beside the sample, with better matches.)
  "$G" search --kb sample -n 2 "How tall is the lighthouse at Vellamo Point?" > search.out 2> search.err
  has "search finds a passage by its meaning" '31 metres' search.out
  "$G" search --kb sample --json -n 1 "a fish that lives in only one lake" > search.json 2>> search.err
  has "search --json" '"title": "Lake Orrin"' search.json
  gone "embedding server stopped after the search"
  # The same search the way the model gets it: as tools, over the Model Context Protocol.
  printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}' \
      '{"jsonrpc":"2.0","method":"notifications/initialized"}' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
      '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"search","arguments":{"query":"when was the weather satellite launched","limit":2}}}' \
      '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"read","arguments":{"title":"halvard process"}}}' |
    FIELDKIT_HOME=$B "$PY" -I -B "$B/lib/knowledge.py" mcp > mcp.out 2> mcp.err
  has "tools are listed"        '"name": "search"' mcp.out
  has "search tool answers"     '3 March 1991' mcp.out
  has "read tool answers"       'Edda Halvard' mcp.out
  "$G" stop > stop.out 2>&1;                                     has "stop names the embedding server" 'Embedding server stopped' stop.out
  # With a stand-in for the model: the agent must offer the tools, run the search the "model"
  # asks for without a prompt, and pass the passages back.
  FAKE=${FAKE_LLM:-/fake-llm.py}
  if [ -f "$FAKE" ]; then
    rm -f fake.port fake.log
    "$PY" -I -B "$FAKE" "$PWD/fake.port" "$PWD/fake.log" & fake=$!
    for i in 1 2 3 4 5 6 7 8 9 10; do [ -s fake.port ] && break; sleep 0.5; done
    FIELDKIT_SERVER_URL=http://127.0.0.1:$(cat fake.port) FIELDKIT_API_KEY=test \
      "$G" ask "How tall is the lighthouse at Vellamo Point?" > ask-kb.out 2> ask-kb.err
    kill $fake 2>/dev/null; wait $fake 2>/dev/null
    has "agent offers the knowledge tools to the model" 'knowledge_search' fake.log
    has "agent runs the search the model asks for"      'FINAL: \[1\] Vellamo Point' ask-kb.out
    has "agent passes the passages back to the model"   '31 metres tall' ask-kb.out
    gone "embedding server stopped after the session"
    if [ "${KEEP_SERVER:-0}" != 1 ] && grep -q 'Knowledge search' status.out; then flunk "embedding server still running"; fi
  fi
fi

# The Wikipedia knowledge base of the release build: one search, without the model.
if [ -f "$B/knowledge/wikipedia.db" ] && [ -f "$B/knowledge/embed.gguf" ]; then
  "$G" search -n 5 "How high are the tides in the Bay of Fundy?" > search-wp.out 2> search-wp.err
  has "search finds the Wikipedia article"    'Bay of Fundy' search-wp.out
  has "search finds the passage with the answer" '16[ -]?(m|met)|52[ -]?(ft|feet|foot)' search-wp.out
  gone "embedding server stopped after the search"
fi

# The real model and the knowledge base: does it reach for the search when a question needs
# it, and answer from what comes back? (The sample holds invented facts no model can know.)
kq=
if [ $PLUMBING = 0 ] && [ -f "$B/knowledge/embed.gguf" ]; then
  if [ -f "$B/knowledge/sample.db" ]; then kq="Who was the first keeper of the Vellamo Point lighthouse?"; kw='Brekke'
  elif [ -f "$B/knowledge/wikipedia.db" ]; then kq="What is the tidal range of the Bay of Fundy? Look it up in the knowledge base."; kw='16[ -]?(m|met)|52[ -]?(ft|feet|foot)'; fi
fi
if [ -n "$kq" ]; then
  "$G" ask --json "$kq" > ask-kb.json 2> ask-kb-model.err
  has "model calls the knowledge search"      '"tool":"knowledge_search".*"status":"completed"' ask-kb.json
  grep '"type":"text"' ask-kb.json > ask-kb.txt 2>/dev/null
  has "model answers from the knowledge base" "$kw" ask-kb.txt
  gone "servers stopped after the knowledge question"
fi

allow=(-e '^/' -e '^$')
[ "${BUNDLE_RO:-0}" = 1 ] && allow+=(-e "^fieldkit-$(id -u)\$")
[ "${KEEP_SERVER:-0}" = 1 ] && allow+=(-e '^fieldkit-gpu-libs-')
left=$(places | grep -vxF -- "${before:-/}" | grep -v "${allow[@]}" | tr '\n' ' ')
if [ -z "$left" ]; then pass "nothing left in /tmp or the home directory"; else flunk "left behind outside the bundle: $left"; fi
[ $fail = 0 ] && echo "RESULT ok" || echo "RESULT failed"
exit $fail
