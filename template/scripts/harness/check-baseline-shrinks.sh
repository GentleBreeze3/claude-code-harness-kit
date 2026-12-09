#!/bin/bash
# Ratchet: lint baselines (known violations allowed when a rule was adopted) may only shrink.
# config.json "baselines": list of files. In each file, the baseline is the non-blank lines between
# a line containing "harness-baseline:start" and one containing "harness-baseline:end"
# (put the markers in comments, in any language).
#
# usage: BASE_REF=origin/main scripts/harness/check-baseline-shrinks.sh
# exit:  0 = no baseline grew, 1 = one grew

ROOT=$(git rev-parse --show-toplevel) || exit 1
cd "$ROOT" || exit 1
CONFIG=.claude/harness/config.json
BASE_REF="${BASE_REF:-$(jq -r '.base_ref // "origin/main"' "$CONFIG")}"
BASE=$(git merge-base HEAD "$BASE_REF" 2>/dev/null) || { echo "check-baseline-shrinks: cannot find $BASE_REF."; exit 1; }

count() { awk '/harness-baseline:start/{on=1; next} /harness-baseline:end/{on=0} on && NF' | wc -l | tr -d ' '; }

GREW=0
while IFS= read -r f; do
  [ -z "$f" ] && continue
  [ -f "$f" ] || { echo "check-baseline-shrinks: $f listed in config but missing."; GREW=1; continue; }
  grep -q 'harness-baseline:start' "$f" || { echo "check-baseline-shrinks: $f has no harness-baseline:start marker."; GREW=1; continue; }
  NOW=$(count < "$f")
  if ! git cat-file -e "$BASE:$f" 2>/dev/null; then echo "$f: new baseline, $NOW entries."; continue; fi
  BEFORE=$(git show "$BASE:$f" | count)
  if [ "$NOW" -gt "$BEFORE" ]; then
    echo "check-baseline-shrinks: $f grew from $BEFORE to $NOW entries. Fix the code instead of adding to the baseline."
    GREW=1
  else
    echo "$f: $BEFORE -> $NOW entries."
  fi
done <<EOF
$(jq -r '.baselines // [] | .[]' "$CONFIG")
EOF
exit "$GREW"
