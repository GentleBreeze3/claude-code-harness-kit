#!/bin/bash
# SessionStart (startup|resume|clear): remember which files were already modified, and how, when the
# session began. The Stop gate compares against this to find every file changed during the session,
# including changes made through the shell (sed -i, scripts, code generators), not only Edit/Write.
# A resumed session keeps its first snapshot. Never blocks.

source "${0%/*}/lib/common.sh" || exit 0
command -v jq >/dev/null 2>&1 || exit 0
read_input
SNAP=$(state_file snapshot)
[ -e "$SNAP" ] && exit 0
cd "$PROJECT_DIR" 2>/dev/null && git rev-parse --git-dir >/dev/null 2>&1 || exit 0
dirty_state > "$SNAP"
exit 0
