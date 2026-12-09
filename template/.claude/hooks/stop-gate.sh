#!/bin/bash
# Stop hook: verification gate. When the agent tries to finish, run scripts/harness/verify-changed.sh
# on the files edited this session. Failure = "not done": the output goes back to the agent.
#   - Only runs if this session edited files (a Q&A turn costs nothing).
#   - At most stop_gate.max_attempts blocks (default 3), then control returns to the human.
#   - If checks cannot run (container down, tool missing) it says so and lets the stop through.

source "${0%/*}/lib/common.sh" || exit 0
command -v jq >/dev/null 2>&1 || exit 0   # cannot read input; never trap the session
read_input
[ -f "$HARNESS_CONFIG" ] || exit 0

MAX_ATTEMPTS=$(cfg '.stop_gate.max_attempts // 3')
EDITED=$(state_file edited-files)
ATTEMPTS=$(state_file stop-attempts)
[ -s "$EDITED" ] || exit 0

cd "$PROJECT_DIR" || exit 0
FILES=$(while IFS= read -r f; do [ -e "$f" ] && echo "$f"; done < "$EDITED")
[ -z "$FILES" ] && { rm -f "$EDITED" "$ATTEMPTS"; exit 0; }

OUT=$(printf '%s\n' "$FILES" | scripts/harness/verify-changed.sh --stdin 2>&1)
RC=$?

case "$RC" in
  0)
    harness_log stop-gate pass "" "$(echo "$FILES" | tr '\n' ' ')"
    rm -f "$EDITED" "$ATTEMPTS"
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
