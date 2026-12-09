#!/bin/bash
# SessionStart (matcher "compact"): after the conversation is summarised, put the harness rules
# back into context (stdout of a SessionStart hook is added to Claude's context), plus any files
# edited this session that the Stop gate has not verified yet.

source "${0%/*}/lib/common.sh" || exit 0
command -v jq >/dev/null 2>&1 && read_input
NOTE="$PROJECT_DIR/.claude/harness/after-compact.md"
[ -f "$NOTE" ] && cat "$NOTE"
EDITED=$(state_file edited-files)
if [ -s "$EDITED" ]; then
  echo
  echo "Files edited this session, not yet verified by the Stop gate:"
  sed 's/^/- /' "$EDITED"
fi
exit 0
