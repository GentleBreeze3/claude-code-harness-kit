#!/bin/bash
# PostToolUse (Edit|Write|MultiEdit|NotebookEdit): format, then lint the edited file, using every check in
# config.json whose "match" regex fits the path. Remaining errors go back to the agent (exit 2)
# while the file is still in its context. The file is also recorded for the Stop gate.
# A stopped container or missing tool is reported, never treated as a pass.

source "${0%/*}/lib/common.sh" || exit 0
require_jq
read_input
[ -f "$HARNESS_CONFIG" ] || exit 0

FILE=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty')
[ -z "$FILE" ] && exit 0
REL="${FILE#"$PROJECT_DIR"/}"
MAX_LINES=$(cfg '.lint_feedback.max_lines // 60')

EDITED=$(state_file edited-files)
grep -qxF "$REL" "$EDITED" 2>/dev/null || echo "$REL" >> "$EDITED"

OUT=""; RC=0; RAN=0
for i in $(checks_for_file "$REL"); do
  NAME=$(check_field "$i" .name)
  if ! check_ready "$i"; then
    harness_log lint-feedback skip "$READY_MSG" "$REL"
    jq -nc --arg m "Harness: lint feedback for $REL is OFF: $READY_MSG." '{systemMessage:$m}'
    continue
  fi
  RAN=1
  IN=$(rel_in_check "$i" "$REL")
  FMT=$(check_field "$i" .format)
  [ -n "$FMT" ] && run_in_check "$i" "$(fill "$FMT" '{files}' "$IN")" >/dev/null 2>&1
  while IFS= read -r tmpl; do
    [ -z "$tmpl" ] && continue
    res=$(run_in_check "$i" "$(fill "$tmpl" '{files}' "$IN")" 2>&1) || { RC=1; OUT="$OUT"$'\n'"[$NAME] $tmpl"$'\n'"$res"; }
  done <<EOF
$(jq -r --argjson i "$i" '.checks[$i].lint // [] | .[]' "$HARNESS_CONFIG")
EOF
done

[ "$RAN" = 0 ] && exit 0
if [ "$RC" -ne 0 ]; then
  harness_log lint-feedback fail "lint errors" "$REL"
  {
    echo "Lint errors remain in $REL after auto-fix. Fix them now; the check runs again on your next edit."
    echo "Do not silence them (no disable comments, no baseline entries): fix the code."
    printf '%s\n' "$OUT" | head -n "$MAX_LINES"
  } >&2
  exit 2
fi
harness_log lint-feedback pass "" "$REL"
exit 0
