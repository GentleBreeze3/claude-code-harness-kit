#!/bin/bash
# Log one harness event from a prompt-driven workflow (a loop round, a review), so it is measurable.
# Hooks log by themselves.
#
# usage: scripts/harness/log-event.sh <source> <decision> <reason> [detail]
# e.g.   scripts/harness/log-event.sh implement-loop round-reject "#1802 round 2" "blocking=3 checks=pass"

ROOT="$(git rev-parse --show-toplevel)" || exit 0
export CLAUDE_PROJECT_DIR="$ROOT"
# shellcheck source=../../.claude/hooks/lib/common.sh
source "$ROOT/.claude/hooks/lib/common.sh" || exit 0
harness_log "${1:?source}" "${2:?decision}" "${3:-}" "${4:-}"
