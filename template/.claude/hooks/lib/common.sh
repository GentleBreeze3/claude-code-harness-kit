#!/bin/bash
# Shared helpers for the harness hooks and scripts. Sourced, never run directly.
# Generic engine: do not put project details here. They belong in .claude/harness/config.json.

PROJECT_DIR="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
HARNESS_CONFIG="${HARNESS_CONFIG:-$PROJECT_DIR/.claude/harness/config.json}"
HARNESS_LOG_FILE="$PROJECT_DIR/.claude/logs/harness.jsonl"
HARNESS_STATE_DIR="${TMPDIR:-/tmp}/claude-harness"
HARNESS_SESSION_ID="${HARNESS_SESSION_ID:-}"
US=$'\x1f'   # field separator for multi-field jq output (tabs would mangle regex backslashes)

# A guard that cannot read its input must block, not allow (fail closed).
require_jq() {
  if ! command -v jq >/dev/null 2>&1; then
    echo "Harness: jq is not installed, so this hook cannot inspect the tool call and is blocking it by default. Ask the user to install jq." >&2
    exit 2
  fi
}

# A guard without its config must block too.
require_config() {
  if [ ! -f "$HARNESS_CONFIG" ] || ! jq empty "$HARNESS_CONFIG" >/dev/null 2>&1; then
    echo "Harness: $HARNESS_CONFIG is missing or not valid JSON, so this guard blocks by default. Ask the user to run scripts/harness/doctor.sh." >&2
    exit 2
  fi
}

# Read the hook's JSON input once. Sets $INPUT and $HARNESS_SESSION_ID.
read_input() {
  INPUT=$(cat)
  HARNESS_SESSION_ID=$(printf '%s' "$INPUT" | jq -r '.session_id // empty')
}

# Append one JSON line to the harness log. Never fails the caller.
# usage: harness_log <source> <decision> <reason> [detail]
harness_log() {
  command -v jq >/dev/null 2>&1 || return 0
  mkdir -p "$(dirname "$HARNESS_LOG_FILE")" 2>/dev/null || return 0
  local detail="${4:-}"
  jq -nc --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg session "$HARNESS_SESSION_ID" \
    --arg hook "$1" --arg decision "$2" --arg reason "$3" --arg detail "${detail:0:300}" \
    '{ts:$ts, session:$session, hook:$hook, decision:$decision, reason:$reason, detail:$detail}' \
    >> "$HARNESS_LOG_FILE" 2>/dev/null || true
}

container_up() { docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$1"; }

# Per-session state file. usage: state_file <name>
state_file() {
  mkdir -p "$HARNESS_STATE_DIR" 2>/dev/null
  echo "$HARNESS_STATE_DIR/${HARNESS_SESSION_ID:-nosession}-$1"
}

# Query the config. usage: cfg '<jq filter>'
cfg() { [ -f "$HARNESS_CONFIG" ] && jq -r "$1" "$HARNESS_CONFIG" 2>/dev/null; }

# Quote one word for `sh -c`.
shq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

# ---------- Checks (the "checks" array in config.json) ----------

check_count() { cfg '.checks // [] | length'; }
check_field() { jq -r --argjson i "$1" ".checks[\$i]$2 // empty" "$HARNESS_CONFIG"; }

# Indexes of the checks whose "match" regex matches a repo-relative path.
checks_for_file() {
  jq -r --arg f "$1" '.checks // [] | to_entries[] | select(.value.match as $m | $f | test($m)) | .key' "$HARNESS_CONFIG"
}

# Path relative to the check's "dir". usage: rel_in_check <index> <repo-relative path>
rel_in_check() {
  local dir
  dir=$(check_field "$1" .dir)
  case "$dir" in ""|.) printf '%s' "$2" ;; *) printf '%s' "${2#"$dir"/}" ;; esac
}

# Replace a placeholder with a quoted list. usage: fill <template> <placeholder> <item>...
fill() {
  local t="$1" ph="$2" list="" item
  shift 2
  for item in "$@"; do list="$list $(shq "$item")"; done
  list=${list# }
  printf '%s' "${t//"$ph"/$list}"
}

# Run a command for a check: in its container (docker mode) or in its folder (direct mode).
# HARNESS_RUN=direct forces direct mode (CI, devcontainer).
run_in_check() {
  local i="$1" cmd="$2" container workdir dir
  container=$(check_field "$i" .container)
  workdir=$(check_field "$i" .workdir)
  dir=$(check_field "$i" .dir)
  if [ -n "$container" ] && [ "${HARNESS_RUN:-}" != direct ]; then
    docker exec ${workdir:+-w "$workdir"} "$container" sh -c "$cmd" </dev/null
  else
    (cd "$PROJECT_DIR/${dir:-.}" && sh -c "$cmd") </dev/null
  fi
}

# 0 = the check can run; 3 = it cannot (container down or tool missing), reason in $READY_MSG.
check_ready() {
  local i="$1" container tool
  READY_MSG=""
  container=$(check_field "$i" .container)
  if [ -n "$container" ] && [ "${HARNESS_RUN:-}" != direct ] && ! container_up "$container"; then
    READY_MSG="container $container is not running"
    return 3
  fi
  tool=$(check_field "$i" .tool_check)
  if [ -n "$tool" ] && ! run_in_check "$i" "$tool" >/dev/null 2>&1; then
    READY_MSG="'$tool' failed for check '$(check_field "$i" .name)'; install the tool (see config.json)"
    return 3
  fi
  return 0
}

# Tests related to one file, from the check's "test_map" rules.
# Rule: {"from": "<regex with named groups>", "to": "<path with {group}>", "check_exists": true}
# usage: map_tests <index> <path relative to the check's dir>
map_tests() {
  local i="$1" f="$2" dir path exists
  dir=$(check_field "$i" .dir)
  jq -r --argjson i "$i" --arg f "$f" '
    .checks[$i].test_map // [] | .[] | . as $r
    | ($f | capture($r.from)?) as $c
    | (reduce ($c | to_entries[]) as $e ($r.to; gsub("\\{" + $e.key + "\\}"; ($e.value // ""))))
      + "\u001f" + (($r.check_exists // true) | tostring)' "$HARNESS_CONFIG" 2>/dev/null |
  while IFS="$US" read -r path exists; do
    [ -z "$path" ] && continue
    if [ "$exists" = false ] || [ -e "$PROJECT_DIR/${dir:-.}/$path" ]; then echo "$path"; fi
  done
}

# ---------- Working-tree snapshot (for the Stop gate) ----------
# One line per modified, added or untracked file: "<path><TAB><content hash>" ("deleted" when gone).
# Comparing two of these shows which files changed in between, however they were changed
# (Edit/Write, sed -i, a script, a code generator). Run from the repository root.
dirty_state() {
  local e skip=0 paths existing
  paths=$(git status --porcelain=v1 -z --untracked-files=all 2>/dev/null | {
    while IFS= read -r -d '' e; do
      if [ "$skip" = 1 ]; then skip=0; continue; fi
      if [[ ${e:0:1} == [RC] ]]; then skip=1; fi   # a rename/copy is followed by its old path
      printf '%s\n' "${e:3}"
    done; })
  [ -n "$paths" ] || return 0
  existing=$(printf '%s\n' "$paths" | while IFS= read -r e; do [ -f "$e" ] && printf '%s\n' "$e"; done)
  if [ -n "$existing" ]; then
    paste <(printf '%s\n' "$existing") <(printf '%s\n' "$existing" | git hash-object --stdin-paths 2>/dev/null)
  fi
  printf '%s\n' "$paths" | while IFS= read -r e; do [ -f "$e" ] || printf '%s\tdeleted\n' "$e"; done
}
