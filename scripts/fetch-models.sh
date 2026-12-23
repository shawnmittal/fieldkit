#!/usr/bin/env bash
# Download the files of one model and verify them against the pinned checksums.
# Needs internet access. Files are cached by checksum and staged, under fixed names, in
# work/models/<id>/ so the bundle never depends on upstream file names.
#
#   scripts/fetch-models.sh <id>             an id from models/models.tsv, e.g. inkling-2-mini
#   MODEL_CACHE=/path                        reuse an existing cache directory
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${1:?usage: fetch-models.sh <model id>}"
CACHE="${MODEL_CACHE:-models/cache}"
STAGE="work/models/$PROFILE"
HF="${HF_ENDPOINT:-https://huggingface.co}"

grep -q "^$PROFILE	" models/models.tsv || { echo "unknown model: $PROFILE (see models/models.tsv)" >&2; exit 1; }
mkdir -p "$CACHE" "$STAGE"

while IFS=$'\t' read -r profile role repo rev file sha bytes; do
  [ "$profile" = "$PROFILE" ] || continue
  cached="$CACHE/$sha.gguf"
  if [ ! -f "$cached" ]; then
    echo ">> $repo/$file ($((bytes / 1000000)) MB)"
    # -C - resumes a partial download; the checksum below is what makes the result trustworthy
    if [ ! -f "$cached.part" ] || [ "$(stat -c %s "$cached.part")" -lt "$bytes" ]; then
      curl -fL --retry 5 --retry-delay 5 -C - -o "$cached.part" "$HF/$repo/resolve/$rev/$file"
    fi
    got=$(sha256sum "$cached.part" | cut -d' ' -f1)
    if [ "$got" != "$sha" ]; then
      echo "checksum mismatch for $file: expected $sha, got $got" >&2
      rm -f "$cached.part"
      exit 1
    fi
    mv "$cached.part" "$cached"
  fi
  [ "$(stat -c %s "$cached")" = "$bytes" ] || { echo "$cached has the wrong size; delete it and run again" >&2; exit 1; }
  case "$role" in
    llm)    dest="$STAGE/model.gguf" ;;
    mmproj) dest="$STAGE/mmproj.gguf" ;;
    *) echo "unknown role: $role" >&2; exit 1 ;;
  esac
  ln -f "$cached" "$dest" 2>/dev/null || cp -f "$cached" "$dest"
  echo "ok $role  $file  sha256:${sha:0:16}"
done < <(grep -v '^#' models/models.tsv)
