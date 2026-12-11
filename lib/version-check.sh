#!/bin/bash
# Plugin SessionStart hook: tell the user, with a one-line command, when
#   - the maintainer has published a newer release than the plugin installed on this machine, or
#   - the project's harness is older (or newer) than the installed plugin.
# It only notifies; it never changes anything. Silent when everything is current, when offline,
# and on any error. The release check contacts the git server at most every 12 hours (4 s timeout).

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cat >/dev/null 2>&1                      # the hook input is not needed
command -v jq >/dev/null 2>&1 || exit 0
MINE=$(jq -r '.version // empty' "$ROOT/.claude-plugin/plugin.json" 2>/dev/null)
PLUGIN=$(jq -r '.name // empty' "$ROOT/.claude-plugin/plugin.json" 2>/dev/null)
MARKET=$(jq -r '.name // empty' "$ROOT/.claude-plugin/marketplace.json" 2>/dev/null)
SKILL=$(cd "$ROOT/skills" 2>/dev/null && ls -d *update* 2>/dev/null | head -1)
[ -n "$MINE" ] && [ -n "$PLUGIN" ] && [ -n "$MARKET" ] || exit 0
UPDATE_PLUGIN="claude plugin marketplace update $MARKET && claude plugin update $PLUGIN@$MARKET"
APPLY="(then run /reload-plugins, or open a new Claude Code session)"

newer() {  # usage: newer A B -> true if version A is higher than B (x.y.z)
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" = "$1" ]
}
MSG=""
add() { MSG="${MSG:+$MSG
}$1"; }

# 1. Is there a newer release? Read it from the marketplace's own git clone, fetched at most every 12 h.
LOC=$(jq -r --arg m "$MARKET" '.[$m].installLocation // empty' "$HOME/.claude/plugins/known_marketplaces.json" 2>/dev/null)
if [ -n "$LOC" ] && [ -d "$LOC/.git" ]; then
  STAMP="${TMPDIR:-/tmp}/claude-harness/latest-release-$MARKET"
  mkdir -p "$(dirname "$STAMP")" 2>/dev/null
  if [ -f "$STAMP" ] && [ -z "$(find "$STAMP" -mmin +720 2>/dev/null)" ]; then
    LATEST=$(cat "$STAMP" 2>/dev/null)
  else
    LATEST=""
    if GIT_TERMINAL_PROMPT=0 perl -e 'alarm 4; exec @ARGV' git -C "$LOC" fetch -q origin >/dev/null 2>&1; then
      LATEST=$(git -C "$LOC" show FETCH_HEAD:.claude-plugin/plugin.json 2>/dev/null | jq -r '.version // empty' 2>/dev/null)
    fi
    printf '%s\n' "$LATEST" > "$STAMP" 2>/dev/null   # offline: stay quiet for 12 h instead of retrying every session
  fi
  if [ -n "$LATEST" ] && newer "$LATEST" "$MINE"; then
    add "Harness kit $LATEST is available (you have $MINE). Update: $UPDATE_PLUGIN  $APPLY"
  fi
fi

# 2. Is this project's harness behind (or ahead of) the plugin?
P="${CLAUDE_PROJECT_DIR:-$PWD}"
if [ -f "$P/.claude/harness/config.json" ]; then
  OWNER=$(jq -r '.plugin // empty' "$P/.claude/harness/kit.json" 2>/dev/null)
  if [ -z "$OWNER" ] || [ "$OWNER" = "$PLUGIN" ]; then   # skip projects set up from another copy of the kit
    PV=$(jq -r '.version // empty' "$P/.claude/harness/kit.json" 2>/dev/null)
    [ -n "$PV" ] || PV=$(head -1 "$P/.claude/harness/kit-version" 2>/dev/null | awk '{print $1}')
    if [ -z "$PV" ] || newer "$MINE" "$PV"; then
      add "This project's harness is ${PV:-an older version}; the plugin has $MINE. Update the project: ${SKILL:+/$PLUGIN:$SKILL}"
    elif newer "$PV" "$MINE" && [ -z "$MSG" ]; then   # a release notice already gives the plugin command
      add "This project's harness ($PV) is newer than your plugin ($MINE). Update the plugin: $UPDATE_PLUGIN  $APPLY"
    fi
  fi
fi

# Shown to the user, and also given to Claude so it mentions the notice in its first reply.
[ -n "$MSG" ] && jq -nc --arg m "$MSG" '{
  systemMessage: $m,
  hookSpecificOutput: { hookEventName: "SessionStart",
    additionalContext: ("Harness update notice. Mention it to the user once, briefly, at the start of your first reply, with the command exactly as written:\n" + $m) } }'
exit 0
