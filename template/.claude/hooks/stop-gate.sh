#!/bin/bash
# Stop hook: verification gate. When the agent tries to finish, run scripts/harness/verify-changed.sh
# on the files changed this session. Failure = "not done": the output goes back to the agent.
#   - "Changed this session" = files edited with Edit/Write/NotebookEdit, plus every file whose state
#     differs from the snapshot taken when the session started (session-snapshot.sh), so changes made
#     through the shell (sed -i, scripts, code generators) are verified too. Files that were already
#     modified before the session started and were not touched again are not re-verified.
#   - Only runs if something changed (a Q&A turn costs nothing).
#   - At most stop_gate.max_attempts blocks (default 3), then control returns to the human.
#   - If checks cannot run (container down, tool missing) it says so and lets the stop through.

source "${0%/*}/lib/common.sh" || exit 0
command -v jq >/dev/null 2>&1 || exit 0   # cannot read input; never trap the session
read_input
[ -f "$HARNESS_CONFIG" ] || exit 0

MAX_ATTEMPTS=$(cfg '.stop_gate.max_attempts // 3')
EDITED=$(state_file edited-files)
ATTEMPTS=$(state_file stop-attempts)
SNAP=$(state_file snapshot)
cd "$PROJECT_DIR" || exit 0

# Files changed since the snapshot, however they were changed. Without a snapshot (session started
# before the harness was installed, or not a git repository) only the Edit/Write list is used, and
# a snapshot is taken now so later stops in this session see shell changes too.
SHELL_CHANGED=""
if git rev-parse --git-dir >/dev/null 2>&1; then
  NOW=$(dirty_state)
  if [ -f "$SNAP" ]; then
    SHELL_CHANGED=$(printf '%s\n' "$NOW" | grep -vxF -f "$SNAP" | cut -f1)
  else
    printf '%s\n' "$NOW" > "$SNAP"
  fi
fi
FILES=$( { cat "$EDITED" 2>/dev/null; printf '%s\n' "$SHELL_CHANGED"; } | sort -u |
  while IFS= read -r f; do [ -n "$f" ] && [ -e "$f" ] && echo "$f"; done )
[ -z "$FILES" ] && { rm -f "$EDITED" "$ATTEMPTS"; exit 0; }

OUT=$(printf '%s\n' "$FILES" | scripts/harness/verify-changed.sh --stdin 2>&1)
RC=$?

case "$RC" in
  0)
    harness_log stop-gate pass "" "$(echo "$FILES" | tr '\n' ' ')"
    rm -f "$EDITED" "$ATTEMPTS"
    [ -n "${NOW+x}" ] && printf '%s\n' "$NOW" > "$SNAP"   # verified: the new baseline
    exit 0 ;;
  3)
    harness_log stop-gate skip "checks could not run" ""
    jq -nc --arg o "$(echo "$OUT" | tail -3)" '{systemMessage:("Harness: the Stop gate could not verify this change. " + $o + " Run scripts/harness/verify-changed.sh before pushing.")}'
    exit 0 ;;
esac

N=$(cat "$ATTEMPTS" 2>/dev/null || echo 0)
if [ "$N" -ge "$MAX_ATTEMPTS" ]; then
  harness_log stop-gate give-up "still failing after $MAX_ATTEMPTS attempts" ""
  rm -f "$ATTEMPTS"
  jq -nc --arg n "$MAX_ATTEMPTS" '{systemMessage:("Harness: checks still fail after " + $n + " attempts. Handing back to you; run scripts/harness/verify-changed.sh to see them.")}'
  exit 0
fi
echo $((N + 1)) > "$ATTEMPTS"
harness_log stop-gate fail "checks failed (attempt $((N + 1)))" ""
{
  echo "Not done yet: the verification gate failed (attempt $((N + 1)) of $MAX_ATTEMPTS)."
  echo "Fix the problems below, then finish again. Do not weaken, skip or delete tests to pass."
  echo
  echo "$OUT" | tail -80
} >&2
exit 2
