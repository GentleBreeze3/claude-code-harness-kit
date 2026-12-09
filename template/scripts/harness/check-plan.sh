#!/bin/bash
# Deterministic plan check: a plan is reviewable by machines only if its acceptance criteria are checks.
# Sections come from config.json plan.sections (default below). Each "- [ ]" item under
# "Acceptance Criteria" must name a test or command in `backticks`.
#
# usage: scripts/harness/check-plan.sh <plan file>
# exit:  0 = structure OK, 1 = problems (listed on stdout)

PLAN="${1:?usage: scripts/harness/check-plan.sh <plan file>}"
ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
CONFIG="$ROOT/.claude/harness/config.json"
[ -f "$PLAN" ] || { echo "check-plan: $PLAN does not exist."; exit 1; }

SECTIONS=$(jq -r '.plan.sections // empty | .[]' "$CONFIG" 2>/dev/null)
[ -n "$SECTIONS" ] || SECTIONS='Requirements Summary
Impact Investigation
Details of Changes
Acceptance Criteria
Test Strategy
Risks'

PROBLEMS=0
problem() { echo "check-plan: $1"; PROBLEMS=$((PROBLEMS + 1)); }

while IFS= read -r heading; do
  [ -z "$heading" ] && continue
  grep -Eq "^## [0-9.]* *$heading" "$PLAN" || problem "missing section '## … $heading'."
done <<EOF
$SECTIONS
EOF

items() { awk -v h="$1" '$0 ~ "^## [0-9.]* *" h {on=1; next} /^## /{on=0} on && /^- \[[ x]\]/' "$PLAN"; }

CRITERIA=$(items "Acceptance Criteria")
if [ -z "$CRITERIA" ]; then
  problem "'Acceptance Criteria' has no '- [ ]' items."
else
  while IFS= read -r line; do
    printf '%s' "$line" | grep -q '`' || problem "criterion has no test or command in backticks: $line"
  done <<EOF
$CRITERIA
EOF
fi
[ -n "$(items "Details of Changes")" ] || problem "'Details of Changes' has no '- [ ] \`path\` — change' items."

if [ "$PROBLEMS" -gt 0 ]; then echo "check-plan: $PROBLEMS problem(s) in $PLAN."; exit 1; fi
echo "check-plan: $PLAN OK."
