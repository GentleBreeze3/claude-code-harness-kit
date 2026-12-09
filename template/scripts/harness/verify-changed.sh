#!/bin/bash
# One-change verification: the single definition of "correct" for the Stop gate, humans and CI.
# For each check in .claude/harness/config.json whose "match" fits a changed file, run its
# "verify" commands. Placeholders: {files} = matching files (relative to the check's "dir"),
# {tests} = tests found through "test_map" (the command is skipped, with a note, if none).
#
# usage: scripts/harness/verify-changed.sh [FILE...]   repo-relative paths (default: changed vs base_ref,
#                                                     including uncommitted and untracked files)
#        scripts/harness/verify-changed.sh --stdin      read the file list from stdin
#        scripts/harness/verify-changed.sh --list       print the files it would check
# env:   HARNESS_RUN=direct  run in each check's folder instead of its container (CI, devcontainer)
#        BASE_REF            overrides base_ref from the config (default origin/main)
# exit:  0 = all checks passed, 1 = a check failed, 3 = could not run (container down, tool missing, no config)

set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "verify-changed: not inside a git repository."; exit 3; }
cd "$ROOT" || exit 3
export CLAUDE_PROJECT_DIR="$ROOT"
# shellcheck source=../../.claude/hooks/lib/common.sh
source "$ROOT/.claude/hooks/lib/common.sh" || exit 3
command -v jq >/dev/null 2>&1 || { echo "verify-changed: jq is not installed."; exit 3; }
[ -f "$HARNESS_CONFIG" ] && jq empty "$HARNESS_CONFIG" 2>/dev/null || { echo "verify-changed: $HARNESS_CONFIG is missing or invalid."; exit 3; }
BASE_REF="${BASE_REF:-$(cfg '.base_ref // "origin/main"')}"

changed_files() {
  local base
  base=$(git merge-base HEAD "$BASE_REF" 2>/dev/null || echo HEAD)
  { git diff --name-only "$base" 2>/dev/null; git ls-files --others --exclude-standard; } |
    sort -u | while IFS= read -r f; do [ -e "$f" ] && echo "$f"; done
}

case "${1:-}" in
  --list)  changed_files; exit 0 ;;
  --stdin) FILES=$(cat) ;;
  "")      FILES=$(changed_files) ;;
  *)       FILES=$(printf '%s\n' "$@") ;;
esac

FAILED=""; RAN=0
step() {  # usage: step <label> <check index> <command>
  echo "── $1"
  if run_in_check "$2" "$3"; then echo "   ok"; else echo "   FAILED: $1"; FAILED="$FAILED, $1"; fi
}

N=$(check_count)
i=0
while [ "$i" -lt "${N:-0}" ]; do
  NAME=$(check_field "$i" .name)
  MATCH=$(check_field "$i" .match)
  MATCHED=$(printf '%s\n' "$FILES" | jq -R -r --arg m "$MATCH" 'select(length > 0 and test($m))')
  if [ -z "$MATCHED" ]; then i=$((i + 1)); continue; fi
  RAN=1
  if ! check_ready "$i"; then
    echo "verify-changed: cannot run check '$NAME': $READY_MSG. Nothing was verified for it."
    exit 3
  fi
  # Files and related tests, relative to the check's folder (bash 3.2: no mapfile).
  REL=(); TESTS=()
  while IFS= read -r f; do REL+=("$(rel_in_check "$i" "$f")"); done <<EOF
$MATCHED
EOF
  TLIST=$(for f in "${REL[@]}"; do map_tests "$i" "$f"; done | sort -u)
  while IFS= read -r t; do [ -n "$t" ] && TESTS+=("$t"); done <<EOF
$TLIST
EOF
  while IFS= read -r tmpl; do
    [ -z "$tmpl" ] && continue
    cmd=$(fill "$tmpl" '{files}' "${REL[@]}")
    case "$tmpl" in
      *'{tests}'*)
        if [ "${#TESTS[@]}" -eq 0 ]; then
          echo "── [$NAME] $tmpl: no related tests found for the changed files (consider adding one)"
          continue
        fi
        cmd=$(fill "$cmd" '{tests}' "${TESTS[@]}") ;;
    esac
    step "[$NAME] $tmpl" "$i" "$cmd"
  done <<EOF
$(jq -r --argjson i "$i" '.checks[$i].verify // [] | .[]' "$HARNESS_CONFIG")
EOF
  i=$((i + 1))
done

if [ "$RAN" = 0 ]; then echo "verify-changed: no changed files match a check."; exit 0; fi
if [ -n "$FAILED" ]; then echo; echo "verify-changed: FAILED${FAILED#,}"; exit 1; fi
echo; echo "verify-changed: all checks passed."
exit 0
