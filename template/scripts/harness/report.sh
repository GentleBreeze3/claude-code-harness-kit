#!/bin/bash
# Harness report: which guards fire, how often lint and the Stop gate fail, how many rounds the
# loops take, which checks were skipped. Use it to decide which rule to add, promote
# (prose -> lint rule -> hook) or delete.
#
# usage: scripts/harness/report.sh [days]   (default 7)

ROOT="$(git rev-parse --show-toplevel)" || exit 1
LOG="$ROOT/.claude/logs/harness.jsonl"
DAYS="${1:-7}"
[ -s "$LOG" ] || { echo "No harness log yet ($LOG)."; exit 0; }

SINCE=$(date -u -v-"${DAYS}"d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "-${DAYS} days" +%Y-%m-%dT%H:%M:%SZ)
RECENT=$(jq -c --arg since "$SINCE" 'select(.ts >= $since)' "$LOG")
[ -n "$RECENT" ] || { echo "No harness events in the last $DAYS days."; exit 0; }

section() { echo; echo "== $1"; }
section "Events by hook and decision (last $DAYS days)"
echo "$RECENT" | jq -r '"\(.hook)\t\(.decision)"' | sort | uniq -c | sort -rn
section "Guards: blocked or asked, by rule (a rule that fires often on harmless commands needs loosening)"
echo "$RECENT" | jq -r 'select(.decision == "block" or .decision == "ask") | "\(.hook)\t\(.reason)"' | sort | uniq -c | sort -rn
section "Lint feedback: files that failed most often"
echo "$RECENT" | jq -r 'select(.hook == "lint-feedback" and .decision == "fail") | .detail' | sort | uniq -c | sort -rn | head -10
section "Stop gate outcomes"
echo "$RECENT" | jq -r 'select(.hook == "stop-gate") | .decision' | sort | uniq -c | sort -rn
section "Loops: rounds and results"
echo "$RECENT" | jq -r 'select(.hook | endswith("-loop")) | "\(.hook)\t\(.reason)\t\(.decision)"' | sort | uniq -c
section "Skipped checks: work that was not verified locally"
echo "$RECENT" | jq -r 'select(.decision == "skip") | "\(.hook)\t\(.reason)"' | sort | uniq -c | sort -rn
