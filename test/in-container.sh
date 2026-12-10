#!/usr/bin/env bash
# Runs inside a distribution image (see matrix.sh): exercise the bundle the way a user would,
# with no network, a read-only root filesystem and an unprivileged user.
#   /opt/gemma   the bundle        /ws   an empty working directory        /fixtures   test documents
# Uses bash and coreutils only; minimal images have little else.
set -u
G=/opt/gemma/gemma
fail=0
pass() { echo "PASS  $1"; }
flunk() { echo "FAIL  $1"; fail=1; }
has() { # has NAME PATTERN FILE
  if grep -qiE -- "$2" "$3" 2>/dev/null; then pass "$1"; else flunk "$1"; echo "----- $3"; tail -n 25 "$3" 2>/dev/null; echo "-----"; fi
}
cd /ws || exit 1
# A bundle built with the "tiny" profile carries a toy model: everything runs, but what the
# model says is not checked and it is not asked to read images.
PLUMBING=0; grep -q "plumbing test" /opt/gemma/VERSION && { PLUMBING=1; ADD_OPTS="${ADD_OPTS:---no-ocr}"; }
# A toy model can ramble until the output limit; a small context keeps that limit low.
[ $PLUMBING = 1 ] && export GEMMA_CTX="${GEMMA_CTX:-8192}"
. /etc/os-release 2>/dev/null; echo "## ${PRETTY_NAME:-unknown}, $(ldd --version 2>/dev/null | head -1)"

"$G" doctor > doctor.out 2>&1;                                   has "doctor says Ready" '^Ready\.' doctor.out
"$G" add ${ADD_OPTS:-} /fixtures > add.out 2>&1;                 has "add: no failures" ' 0 failed' add.out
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
"$G" status > status.out 2>&1;                                   has "server stopped after the session" 'not running' status.out

left=$(ls -A /tmp "$HOME" 2>/dev/null | grep -v -e '^/' -e '^$' -e '^gemma-portable-' -e '^gemma-gpu-libs-' | tr '\n' ' ')
if [ -z "$left" ]; then pass "nothing left in /tmp or the home directory"; else flunk "left behind outside the bundle: $left"; fi
[ $fail = 0 ] && echo "RESULT ok" || echo "RESULT failed"
exit $fail
