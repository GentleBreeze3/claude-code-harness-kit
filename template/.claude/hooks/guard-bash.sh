#!/bin/bash
# PreToolUse (Bash) guard. Generic engine: project rules come from .claude/harness/config.json
#   guard.block[] / guard.ask[]  {id, regex (POSIX ERE), message, scope: "sub"|"command", examples}
#   guard.allow_git_push         true to let the agent push / open or merge PRs (default false)
#   guard.allow_git_commit       true to let the agent commit, merge, rebase, pull... (default false)
#   protect.harness[]            files/folders the agent must not change (also via the shell)
#
# How it decides:
#   - Fails closed: no jq or no valid config = block.
#   - Splits the command on ; && || | and checks each part, after removing env assignments,
#     sudo/env/exec/time/nohup, and looking inside `docker exec <c> ...` and `sh -c "..."`.
#   - Core rules apply to every project; config rules add to them.
#   - Harness files: if the command names one, any part of it that writes is blocked.
# Exit 2 = block (stderr goes to the agent). JSON "ask" on stdout = the user confirms.
# Runs before every Bash call, so it matches with bash's own [[ =~ ]] and reads the config in
# one jq call (no grep per rule). This is a net for accidents and shortcuts, not a security
# boundary: use Claude Code's sandbox (sandbox.filesystem.denyWrite) for a hard limit.

set -f  # inspect `rm -rf *` as the literal text "*"
source "${0%/*}/lib/common.sh" || { echo "Harness: cannot load lib/common.sh; blocking by default." >&2; exit 2; }
require_jq

PARSED=$(jq -r '[.session_id // "", .tool_input.command // ""] | join("\u001f")') ||
  { echo "Harness: cannot parse the tool call; blocking by default." >&2; exit 2; }
HARNESS_SESSION_ID=${PARSED%%"$US"*}
CMD=${PARSED#*"$US"}
[ -z "$CMD" ] && exit 0

# One pass over the config: P = allow_git_push, C = allow_git_commit, R = rule, H = harness entry (regex-escaped).
CONF=$(jq -r '
  "P\u001f" + ((.guard.allow_git_push // false) | tostring),
  "C\u001f" + ((.guard.allow_git_commit // false) | tostring),
  ((.guard.block // [])[] | ["R", "block", .id, (.scope // "sub"), .regex, .message] | join("\u001f")),
  ((.guard.ask   // [])[] | ["R", "ask",   .id, (.scope // "sub"), .regex, .message] | join("\u001f")),
  ((.protect.harness // [])[] | "H\u001f" + gsub("(?<c>[.\\[\\]*^$()+?{}|\\\\])"; "\\\(.c)"))
' "$HARNESS_CONFIG" 2>/dev/null) || {
  echo "Harness: $HARNESS_CONFIG is missing or not valid JSON, so this guard blocks by default. Ask the user to run scripts/harness/doctor.sh." >&2
  exit 2
}

ASK_ID=""; ASK_MSG=""
block() {  # usage: block <rule-id> <message>
  harness_log guard-bash block "$1" "$CMD"
  echo "Blocked by harness [$1]: $2" >&2
  exit 2
}
m() { [[ $1 =~ $2 ]]; }   # ERE match without a subprocess

# ---------- Read the config ----------
ALLOW_PUSH=false; ALLOW_COMMIT=false; RULES=""; FULL_ALT=""; PART_ALT=""; ANC_ALT=""
while IFS="$US" read -r kind a b c d e; do
  case "$kind" in
    P) ALLOW_PUSH="$a" ;;
    C) ALLOW_COMMIT="$a" ;;
    R) RULES="$RULES$a$US$b$US$c$US$d$US$e"$'\n' ;;
    H)
      # Entry "a/b/file" matches a/b/file anywhere (also /abs/a/b/file in a container), and the
      # shorter "b/file" or "file" when it starts a word (after `cd a`). "dir/" = whole folder.
      p=${a%/}
      FULL_ALT="$FULL_ALT|$p"
      rest=$p
      while [[ $rest == */* ]]; do rest=${rest#*/}; PART_ALT="$PART_ALT|$rest"; done
      anc=$p
      while [[ $anc == */* ]]; do anc=${anc%/*}; ANC_ALT="$ANC_ALT|$anc"; done ;;
  esac
done <<EOF
$CONF
EOF
FULL_ALT=${FULL_ALT#|}; PART_ALT=${PART_ALT#|}; ANC_ALT=${ANC_ALT#|}
PC='[A-Za-z0-9_.-]'                                    # characters of a path word
FULL_RE="(^|[^A-Za-z0-9_.-])($FULL_ALT)([^A-Za-z0-9_.-]|$)"
PART_RE="(^|[^A-Za-z0-9_./-])($PART_ALT)([^A-Za-z0-9_.-]|$)"
ANC_RE="(^|[^A-Za-z0-9_.-])($ANC_ALT)/?([^A-Za-z0-9_./-]|$)"

apply_config_rules() {  # usage: apply_config_rules <scope> <text>
  local kind id scope re msg
  [ -z "$RULES" ] && return 0
  while IFS="$US" read -r kind id scope re msg; do
    [ "$scope" = "$1" ] || continue
    m "$2" "$re" || continue
    [ "$kind" = block ] && block "$id" "$msg"
    [ -z "$ASK_ID" ] && { ASK_ID="$id"; ASK_MSG="$msg"; }
  done <<EOF
$RULES
EOF
}

# ---------- Whole-command core rules (the text may sit inside quotes) ----------
shopt -s nocasematch
m "$CMD" '(^|[^a-z])(drop[[:space:]]+(table|database|schema)|truncate[[:space:]]+table)([^a-z]|$)' &&
  block "sql-destructive" "DROP/TRUNCATE statements are run by a human only. Put the SQL in your reply and ask the user to run it."
shopt -u nocasematch
NOENV=${CMD//process.env/}; NOENV=${NOENV//import.meta.env/}   # code, not files
m "$NOENV" '(^|[^A-Za-z0-9_])(\.env(\.[A-Za-z0-9_-]+)*|[A-Za-z0-9_-]+\.env(\.[A-Za-z0-9_-]+)+)([^A-Za-z0-9_.-]|$)' &&
  block "env-file" "env files hold secrets and must not be read or written from the shell. Ask the user for the specific non-secret setting you need."
apply_config_rules command "$CMD"

mentions_harness() {
  [ -n "$FULL_ALT" ] && m "$1" "$FULL_RE" && return 0
  [ -n "$PART_ALT" ] && m "$1" "$PART_RE" && return 0
  return 1
}
HARNESS_IN_CMD=0; ANCESTOR_IN_CMD=0
if [ "${CLAUDE_HARNESS_UNLOCK:-}" != "1" ]; then
  mentions_harness "$CMD" && HARNESS_IN_CMD=1
  [ -n "$ANC_ALT" ] && m "$CMD" "$ANC_RE" && ANCESTOR_IN_CMD=1
fi
HARNESS_MSG="Harness files (hooks, settings, the harness config, lint rules and baselines, CI) are changed by humans only, through the shell as well as Edit/Write. If a rule blocks correct code, stop and explain the problem to the user. To only read a harness file, use a read-only command on its own, not chained with a command that writes."

# ---------- Per-sub-command helpers ----------
GIT='^git([[:space:]]+(-C|-c)[[:space:]]+[^[:space:]]+|[[:space:]]+--[A-Za-z-]+(=[^[:space:]]+)?)*[[:space:]]+'
ASSIGN='^[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+'
PREFIX='^(sudo|command|exec|time|nohup|env)[[:space:]]+'
DOCKER_EXEC='^docker([[:space:]]+compose)?[[:space:]]+exec(([[:space:]]+(-w|-e|-u|--workdir|--env|--user)[[:space:]]+[^[:space:]]+)|([[:space:]]+-[^[:space:]]+))*[[:space:]]+[^[:space:]]+[[:space:]]+'
SHELL_C="^(ba|z)?sh[[:space:]]+-c[[:space:]]+[\"']?"
REDIR='>>?[[:space:]]*([^[:space:]&;|)]+)'

normalize() {  # sets NORM
  local s="$1" changed=1
  s=${s#"${s%%[![:space:]]*}"}
  while [ "$changed" = 1 ]; do
    changed=0
    while [[ $s == \(* ]]; do s=${s#\(}; s=${s#"${s%%[![:space:]]*}"}; changed=1; done
    if [[ $s =~ $ASSIGN ]]; then s=${s:${#BASH_REMATCH[0]}}; changed=1; fi
    if [[ $s =~ $PREFIX ]]; then s=${s:${#BASH_REMATCH[0]}}; changed=1; fi
  done
  NORM=$s
}

# True if this sub-command can change files.
is_write_sub() {
  local sub="$1" verb rest tok target redirs whole
  verb=${sub%%[[:space:]]*}; verb=${verb##*/}
  rest=${sub#"${sub%%[[:space:]]*}"}
  redirs=$sub
  while [[ $redirs =~ $REDIR ]]; do
    # Save the match first: mentions_harness runs its own [[ =~ ]] and overwrites BASH_REMATCH
    # (without this the loop stops shrinking $redirs and never ends).
    whole=${BASH_REMATCH[0]}; target=${BASH_REMATCH[1]}
    redirs=${redirs#*"$whole"}
    mentions_harness "$target" && return 0
  done
  case "$verb" in
    tee|truncate|touch|chmod|chown|chgrp|rm|rmdir|unlink|shred|mv|cp|ln|install|rsync|dd|patch) return 0 ;;
    sed|perl)
      for tok in $rest; do
        case "$tok" in -i*|--in-place*|-[A-Za-z]*i*) return 0 ;; esac
        [ "$verb" = perl ] && [ "$tok" = -e ] && return 0
      done ;;
    git) m "$sub" "${GIT}(checkout|restore|rm|mv)([[:space:]]|\$)" && return 0 ;;
    find) m "$rest" '-delete|-exec' && return 0 ;;
    xargs) m "$rest" '(^|[[:space:]/])(tee|truncate|touch|chmod|chown|rm|mv|cp|ln|install|sed|perl|shred|unlink|dd)([[:space:]]|$)' && return 0 ;;
    python|python3|node|ruby|deno|bun) m "$rest" '(^|[[:space:]])-(c|e)([[:space:]]|$)' && return 0 ;;
  esac
  return 1
}

check_rm() {
  local sub="$1" tok recursive=0 targets=""
  m "$sub" '^rm([[:space:]]|$)' || return 0
  for tok in $sub; do
    tok=${tok//\"/}; tok=${tok//\'/}
    case "$tok" in
      rm) ;; --recursive) recursive=1 ;; --*) ;;
      -*) case "$tok" in *[rR]*) recursive=1 ;; esac ;;
      *) targets="$targets $tok" ;;
    esac
  done
  [ "$recursive" = 1 ] || return 0
  for tok in $targets; do
    case "$tok" in
      '/'|'/*'|'~'|'~/'|'~/*'|'$HOME'|'$HOME/'|'$HOME/*'|'${HOME}'|'.'|'./'|'./*'|'..'|'../'|'*'|"$PROJECT_DIR"|"$PROJECT_DIR/")
        block "rm-root" "Recursive delete of a root, home or whole-project path is never run by the agent. Delete the specific paths you created, or ask the user." ;;
    esac
  done
}

check_sub() {
  local sub="$1"
  if [ "$ALLOW_PUSH" != true ] && m "$sub" "${GIT}push([[:space:]]|\$)|^gh[[:space:]]+pr[[:space:]]+(create|merge)([[:space:]]|\$)"; then
    block "git-push" "Pushing (and opening or merging pull requests) is done by a human. Stop and tell the user the changes are ready, with a proposed commit message."
  fi
  if [ "$ALLOW_COMMIT" != true ] && m "$sub" "${GIT}(commit|commit-tree|merge|rebase|cherry-pick|revert|am|pull)([[:space:]]|\$)"; then
    block "git-commit" "Committing is done by a human (this includes merge, rebase, cherry-pick, revert, am and pull, which create commits). Leave the changes uncommitted, then tell the user they are ready and propose a commit message."
  fi
  m "$sub" "${GIT}reset([[:space:]]+[^[:space:]]+)*[[:space:]]+--hard" &&
    block "git-reset-hard" "git reset --hard discards work and cannot be undone. Use 'git stash' or ask the user."
  m "$sub" "${GIT}clean([[:space:]]+[^[:space:]]+)*[[:space:]]+-[A-Za-z]*f" &&
    block "git-clean" "git clean -f deletes untracked files permanently. Remove the specific files you created instead."
  m "$sub" "${GIT}(checkout|restore)[[:space:]]+(--[[:space:]]+)?\\.([[:space:]]|\$)" &&
    block "git-discard" "This discards every uncommitted change. Restore only the specific files you changed, or ask the user."
  m "$sub" "${GIT}branch[[:space:]]+(-D|--delete[[:space:]]+--force)" &&
    block "git-branch-delete" "Force-deleting a branch can lose commits. Ask the user."
  m "$sub" "${GIT}(commit|push|merge|rebase|am)([[:space:]].*)?[[:space:]]--no-verify([[:space:]]|\$)" &&
    block "no-verify" "Skipping git hooks (--no-verify) skips the project's checks. Fix what the hook reports instead."
  m "$sub" '^docker([[:space:]]+(container|image|volume|network))?[[:space:]]+(rm|rmi|prune)([[:space:]]|$)|^docker[[:space:]]+system[[:space:]]+prune|^docker(-compose|[[:space:]]+compose)([[:space:]]+[^[:space:]]+)*[[:space:]]+down([[:space:]].*)?[[:space:]](-v|--volumes)' &&
    block "docker-destructive" "Removing containers, images or volumes is done by a human (volumes can hold databases). Ask the user."
  [ "$HARNESS_IN_CMD" = 1 ] && is_write_sub "$sub" && block "harness-file" "$HARNESS_MSG"
  [ "$ANCESTOR_IN_CMD" = 1 ] && m "$sub" '^(rm|rmdir|mv)([[:space:]]|$)' && block "harness-file" "$HARNESS_MSG"
  check_rm "$sub"
  apply_config_rules sub "$sub"
}

# ---------- Split on ; && || | and check each part (and what runs inside docker exec / sh -c) ----------
REST=$CMD
for sep in '&&' '||' ';' '|'; do REST=${REST//"$sep"/$'\n'}; done
while IFS= read -r raw; do
  normalize "$raw"; sub=$NORM
  [ -z "$sub" ] && continue
  check_sub "$sub"
  if [[ $sub =~ $DOCKER_EXEC ]]; then normalize "${sub:${#BASH_REMATCH[0]}}"; sub=$NORM; check_sub "$sub"; fi
  if [[ $sub =~ $SHELL_C ]]; then
    inner=${sub:${#BASH_REMATCH[0]}}; inner=${inner%[\"\']}
    normalize "$inner"; check_sub "$NORM"
  fi
done <<EOF
$REST
EOF

if [ -n "$ASK_ID" ]; then
  harness_log guard-bash ask "$ASK_ID" "$CMD"
  jq -nc --arg r "$ASK_MSG" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$r}}'
fi
exit 0
