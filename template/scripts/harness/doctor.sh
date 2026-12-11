#!/bin/bash
# Doctor: is the harness installed and adapted correctly in this project?
# Run after installing, after editing config.json, and when a hook behaves unexpectedly.
#
# usage: scripts/harness/doctor.sh
# exit:  0 = no errors (warnings allowed), 1 = errors

ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "✗ not inside a git repository"; exit 1; }
cd "$ROOT" || exit 1
export CLAUDE_PROJECT_DIR="$ROOT"
ERR=0
ok()   { echo "✓ $1"; }
warn() { echo "! $1"; }
bad()  { echo "✗ $1"; ERR=1; }

command -v jq >/dev/null 2>&1 && ok "jq installed" || { bad "jq is not installed (every guard blocks without it)"; exit 1; }
# shellcheck source=../../.claude/hooks/lib/common.sh
source .claude/hooks/lib/common.sh || { bad "cannot load .claude/hooks/lib/common.sh"; exit 1; }

if [ ! -f "$HARNESS_CONFIG" ]; then bad "missing $HARNESS_CONFIG"; exit 1; fi
jq empty "$HARNESS_CONFIG" 2>/dev/null && ok "config.json is valid JSON" || { bad "config.json is not valid JSON"; exit 1; }
[ "$(cfg '.project // ""')" = "CHANGE-ME" ] && warn "config.json: project is still CHANGE-ME"
KV=$(jq -r '.version + (if (.commit // "") != "" then " (" + .commit + ")" else "" end)' .claude/harness/kit.json 2>/dev/null || head -1 .claude/harness/kit-version 2>/dev/null)
if [ -n "$KV" ]; then ok "harness kit version $KV"; else warn "no .claude/harness/kit.json: installed by an older kit"; fi

for h in guard-bash.sh protect-files.sh lint-feedback.sh stop-gate.sh session-snapshot.sh after-compact.sh; do
  [ -x ".claude/hooks/$h" ] || bad ".claude/hooks/$h is missing or not executable"
  grep -q "hooks/$h" .claude/settings.json 2>/dev/null || bad ".claude/settings.json does not run hooks/$h"
done
for s in verify-changed.sh check-plan.sh check-baseline-shrinks.sh log-event.sh report.sh; do
  [ -x "scripts/harness/$s" ] || bad "scripts/harness/$s is missing or not executable"
done

# Regexes compile (an invalid regex would make a rule silently never match).
jq -r '(.checks // [])[] | .match, ((.test_map // [])[] | .from)' "$HARNESS_CONFIG" | while IFS= read -r re; do
  jq -n --arg r "$re" '"" | test($r)' >/dev/null 2>&1 || echo "✗ invalid regex in checks: $re"
done | grep . && ERR=1
jq -r '((.guard.block // []) + (.guard.ask // []))[] | .regex' "$HARNESS_CONFIG" | while IFS= read -r re; do
  echo | grep -Eq -- "$re" 2>/dev/null; [ $? -le 1 ] || echo "✗ invalid guard regex (grep -E): $re"
done | grep . && ERR=1

N=$(check_count)
[ "${N:-0}" -gt 0 ] && ok "$N check(s) configured" || warn "no checks configured: no lint feedback, and the Stop gate passes everything"
i=0
while [ "$i" -lt "${N:-0}" ]; do
  name=$(check_field "$i" .name)
  [ -n "$(check_field "$i" .verify)" ] || warn "check '$name' has no verify commands (the Stop gate checks nothing for it)"
  if check_ready "$i"; then ok "check '$name' can run"; else warn "check '$name' cannot run now: $READY_MSG"; fi
  i=$((i + 1))
done

[ -n "$(cfg '.protect.harness // [] | .[]')" ] || bad "protect.harness is empty: the agent could switch off its own rules"
cfg '.protect.harness // [] | .[]' | grep -qx '.claude/harness/' || warn "protect.harness should include .claude/harness/ (the config itself)"
grep -qs '\.claude/logs' .gitignore || warn ".gitignore does not ignore .claude/logs/"
grep -qs 'harness:behaviour' CLAUDE.md || warn "CLAUDE.md has no 'How this harness behaves' section (see CLAUDE.harness.md)"

T=$(mktemp)
if .claude/hooks/tests/run-hook-tests.sh >"$T" 2>&1; then
  ok "$(tail -1 "$T")"
else
  bad "hook self-tests fail: run .claude/hooks/tests/run-hook-tests.sh"
fi
rm -f "$T"
exit "$ERR"
