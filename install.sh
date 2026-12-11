#!/bin/bash
# Install, configure or update the Claude Code harness in a project.
#
# usage: install.sh <project dir> --auto              install and configure for this project (recommended)
#        install.sh <project dir> --update            replace the engine with this kit's version
#        install.sh <project dir> [--config <file>]   install with a blank (or example) config to edit by hand
#        install.sh <project dir> --auto --stage      like --auto, but write the config as a draft at the repo root
#                                                     (harness.config.draft.json) and do not wire the hooks yet
#        install.sh <project dir> --activate          test the draft, move it into place, wire the hooks, run the doctor
#
#   --auto     Detect the stack (lib/detect.sh) and write .claude/harness/config.json for it, fill in the
#              CLAUDE.md commands, then run the doctor and the hook self-tests. If config.json was already adapted, it is kept and the detected one is written
#              next to it as config.detected.json.
#   --update   (Maintainer only.) Overwrite engine files (hooks, critics, commands, scripts/harness) with this
#              kit's version.
#              Keeps config.json (only adds new keys) and CLAUDE.md; merges new hooks and
#              permissions into settings.json.
#   --stage    With --auto: write the config to harness.config.draft.json (outside .claude/, which Claude Code
#              treats as sensitive) and leave .claude/settings.json alone (Claude Code loads hooks as soon as
#              they appear there, and the harness then blocks edits to its own files). The setup skill finishes
#              the draft, then runs --activate.
#   --activate If harness.config.draft.json exists: check it, run the hook self-tests against it and move it to
#              .claude/harness/config.json. Then merge the hooks and permissions into .claude/settings.json and
#              run the doctor.
#   --force    On a normal install, overwrite engine files that already exist.
#   --no-check Skip the doctor and self-tests at the end.
#
# Never overwrites config.json or CLAUDE.md. Never adds or changes CI files. An existing .claude/settings.json is merged (hooks and
# permissions added, nothing removed) after a backup to .claude/settings.json.bak.
# Nothing is committed or pushed: review with `git status` / `git diff` and commit yourself.

set -e
KIT="$(cd "$(dirname "$0")" && pwd)"
TARGET=""; MODE=install; FORCE=0; CONFIG=""; CHECK=1; STAGE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --auto) MODE=auto ;;
    --update) MODE=update ;;
    --stage) STAGE=1 ;;
    --activate) MODE=activate ;;
    --force) FORCE=1 ;;
    --config) shift; CONFIG="$1" ;;
    --no-check) CHECK=0 ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    -*) echo "unknown option $1"; exit 1 ;;
    *) TARGET="$1" ;;
  esac
  shift
done
[ -n "$TARGET" ] && [ -d "$TARGET" ] || { echo "usage: $0 <project dir> --auto | --update | [--config <file>]"; exit 1; }
ARG="$TARGET"
TARGET="$(cd "$TARGET" && git rev-parse --show-toplevel 2>/dev/null)" || { echo "$ARG is not inside a git repository."; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "jq is required (brew install jq / apt-get install jq): every guard blocks without it."; exit 1; }
[ "$MODE" = update ] && FORCE=1
CFG="$TARGET/.claude/harness/config.json"
DRAFT="$TARGET/harness.config.draft.json"
SRC="$CFG"   # the config the generated text is read from (the draft when staging)
SETTINGS="$TARGET/.claude/settings.json"
CHANGED=0

say() { printf '  %-8s %s\n' "$1" "$2"; }
copy() {  # usage: copy <src> <path in project> [keep]  -- keep: never overwrite
  local src="$1" rel="$2" dst="$TARGET/$2"
  mkdir -p "$(dirname "$dst")"
  if [ -e "$dst" ]; then
    if cmp -s "$src" "$dst"; then return; fi
    if [ "$FORCE" = 0 ] || [ -n "${3:-}" ]; then say kept "$rel (exists)"; return; fi
    cp "$src" "$dst"; say updated "$rel"; CHANGED=1; return
  fi
  cp "$src" "$dst"; say wrote "$rel"; CHANGED=1
}

# settings.json: add the template's hooks and permissions to an existing file; never remove anything.
merge_settings() {
  local tpl="$KIT/template/.claude/settings.json" tmp
  if [ ! -e "$SETTINGS" ]; then cp "$tpl" "$SETTINGS"; say wrote ".claude/settings.json"; CHANGED=1; return; fi
  jq empty "$SETTINGS" 2>/dev/null || { say SKIPPED ".claude/settings.json is not valid JSON; merge hooks/permissions from $tpl by hand"; return; }
  tmp=$(mktemp)
  # Entries earlier kit versions added that are no longer wanted (Read(./.env.*) also blocked .env.example;
  # protect-files.sh now guards reading secrets).
  jq -s --argjson retired '["Read(./.env.*)"]' '
    .[0] as $cur | .[1] as $tpl
    | def cmds: [.hooks[]?.command];
      def add_unique($a; $b): reduce ($b // [])[] as $x (($a // []); if any(.[]; . == $x) then . else . + [$x] end);
    $cur
    | .permissions.allow = add_unique($cur.permissions.allow; $tpl.permissions.allow)
    | .permissions.ask   = add_unique($cur.permissions.ask;   $tpl.permissions.ask)
    | .permissions.deny  = (add_unique($cur.permissions.deny; $tpl.permissions.deny) - $retired)
    # Kit hook groups (same commands) are replaced by the template version, so a new matcher
    # reaches existing projects. Hooks the project added itself are kept. New kit hooks are added.
    | .hooks = reduce ($tpl.hooks | to_entries[]) as $e (($cur.hooks // {});
        (.[$e.key] // []) as $have | ([$have[] | cmds[]]) as $known
        | .[$e.key] = ([ $have[] | . as $g | ([ $e.value[] | select(cmds == ($g | cmds)) ] | first) // $g ]
                       + [ $e.value[] | select((cmds - $known) | length > 0) ]))
  ' "$SETTINGS" "$tpl" > "$tmp"
  if jq -S . "$tmp" | cmp -s - <(jq -S . "$SETTINGS"); then rm -f "$tmp"; return; fi
  cp "$SETTINGS" "$SETTINGS.bak"
  mv "$tmp" "$SETTINGS"; say merged ".claude/settings.json (harness hooks and permissions added; backup: .claude/settings.json.bak)"; CHANGED=1
}

# The CLAUDE.md "Commands" lines and the map, generated from config.json.
claude_md_fill() {  # usage: claude_md_fill <file>
  local f="$1" gen map tmp
  [ -f "$SRC" ] || return 0
  gen=$(mktemp); map=$(mktemp); tmp=$(mktemp)
  jq -r '.checks[]? | select((.name | startswith("CHANGE-ME")) | not)
    | "# " + .name
      + (if (.dir // ".") != "." then " (run in " + .dir + "/)" else "" end)
      + (if (.container // "") != "" then " (inside the container: docker exec " + (if (.workdir // "") != "" then "-w " + .workdir + " " else "" end) + .container + " sh -c \"...\")" else "" end),
      ((.verify // [])[] | gsub("\\{files\\}"; "<files>") | gsub("\\{tests\\}"; "<test files>"))' "$SRC" > "$gen"
  jq -r '.checks[]? | select((.name | startswith("CHANGE-ME")) | not)
    | "- `" + (if (.dir // ".") == "." then "./" else .dir + "/" end) + "`: " + .name + " code. CHANGE-ME: what it is."' "$SRC" > "$map"
  awk -v gen="$gen" -v map="$map" -v name="$(jq -r '.project // "CHANGE-ME"' "$SRC")" '
    BEGIN { while ((getline l < gen) > 0) g = g l "\n"; while ((getline l < map) > 0) m = m l "\n" }
    /^# CHANGE-ME project name$/ { print "# " name; next }
    /^- `CHANGE-ME\/`/ && m != "" { printf "%s", m; next }
    /^CHANGE-ME[[:space:]]+#/ { if (g != "" && !done) { printf "%s", g; done = 1 } else if (g == "") print; next }
    { print }' "$f" > "$tmp" && mv "$tmp" "$f"
  rm -f "$gen" "$map"
}


engine_files() {  # template files that are engine (replaced on --update)
  ( cd "$KIT/template" && find .claude scripts -type f ) | sort |
    grep -vx '.claude/harness/config.json' | grep -vx '.claude/settings.json'
}

if [ "$STAGE" = 1 ]; then echo "Harness kit: $MODE (staged) in $TARGET"; else echo "Harness kit: $MODE in $TARGET"; fi
if [ "$MODE" = activate ]; then
  [ -x "$TARGET/.claude/hooks/guard-bash.sh" ] || { echo "The harness is not installed here; run install.sh --auto first."; exit 1; }
  if [ -f "$DRAFT" ]; then
    jq empty "$DRAFT" 2>/dev/null || { echo "harness.config.draft.json is not valid JSON; fix it before activating."; exit 1; }
    T=$(cd "$TARGET" && HARNESS_CONFIG="$DRAFT" .claude/hooks/tests/run-hook-tests.sh 2>&1)
    if ! printf '%s' "$T" | grep -q 'hook tests: [0-9]* passed, 0 failed'; then
      echo "Hook self-tests fail with harness.config.draft.json; fix it before activating:"; printf '%s\n' "$T" | grep -E '^FAIL|^ ' | head -20; exit 1
    fi
    mkdir -p "$(dirname "$CFG")"; mv "$DRAFT" "$CFG"; say moved "harness.config.draft.json -> .claude/harness/config.json"
  fi
  [ -f "$CFG" ] || { echo "No .claude/harness/config.json and no draft; run install.sh --auto first."; exit 1; }
  jq empty "$CFG" 2>/dev/null || { echo ".claude/harness/config.json is not valid JSON; fix it before activating."; exit 1; }
  merge_settings
  echo
  echo "Checking the installation (scripts/harness/doctor.sh):"
  ( cd "$TARGET" && scripts/harness/doctor.sh ) | sed 's/^/  /'; STATUS=${PIPESTATUS[0]}
  echo
  echo "The hooks are active from now on (new sessions load them; a running session may too). Review with"
  echo "git status / git diff and commit yourself."
  exit "$STATUS"
fi
engine_files | while IFS= read -r f; do copy "$KIT/template/$f" "$f"; done
# Which kit release this project runs, and how to update it (read by the doctor and the plugin's
# version check at session start).
KIT_VERSION="$(jq -r '.version // "unknown"' "$KIT/.claude-plugin/plugin.json" 2>/dev/null || echo unknown)"
KIT_COMMIT="$(git -C "$KIT" rev-parse --short HEAD 2>/dev/null || true)"   # empty when the kit is not a git checkout
KIT_PLUGIN="$(jq -r '.name // ""' "$KIT/.claude-plugin/plugin.json" 2>/dev/null || true)"
KIT_UPDATE_SKILL="$(cd "$KIT/skills" 2>/dev/null && ls -d *update* 2>/dev/null | head -1)"
mkdir -p "$TARGET/.claude/harness"
jq -n --arg v "$KIT_VERSION" --arg c "$KIT_COMMIT" --arg p "$KIT_PLUGIN" \
      --arg u "$( [ -n "$KIT_PLUGIN" ] && [ -n "$KIT_UPDATE_SKILL" ] && echo "/$KIT_PLUGIN:$KIT_UPDATE_SKILL")" \
  '{version:$v, commit:$c, plugin:$p, update_command:$u}' > "$TARGET/.claude/harness/kit.json.new"
if cmp -s "$TARGET/.claude/harness/kit.json.new" "$TARGET/.claude/harness/kit.json"; then rm -f "$TARGET/.claude/harness/kit.json.new"
else mv "$TARGET/.claude/harness/kit.json.new" "$TARGET/.claude/harness/kit.json"; say wrote ".claude/harness/kit.json ($KIT_VERSION${KIT_COMMIT:+ $KIT_COMMIT})"; fi
if [ -f "$TARGET/.claude/harness/kit-version" ]; then rm -f "$TARGET/.claude/harness/kit-version"; fi   # replaced by kit.json
chmod +x "$TARGET"/.claude/hooks/*.sh "$TARGET"/.claude/hooks/tests/*.sh "$TARGET"/scripts/harness/*.sh
[ "$STAGE" = 1 ] || merge_settings

case "$MODE" in
  update)
    if [ -f "$CFG" ]; then
      tmp=$(mktemp)
      # New settings get their defaults; the project's values win. The kit's default protected paths
      # are added to the project's list (never removed).
      jq -s '(.[1] * .[0]) | .protect.harness = (reduce ((.protect.harness // []) + ($tpl[0].protect.harness // []))[] as $x
               ([]; if any(.[]; . == $x) then . else . + [$x] end))' \
        --slurpfile tpl "$KIT/template/.claude/harness/config.json" "$CFG" "$KIT/template/.claude/harness/config.json" > "$tmp"
      if jq -S . "$tmp" | cmp -s - <(jq -S . "$CFG"); then rm -f "$tmp"; else mv "$tmp" "$CFG"; say updated ".claude/harness/config.json (new settings added with defaults; yours kept)"; fi
    fi ;;
  auto)
    mkdir -p "$(dirname "$CFG")"
    DETECTED=$(mktemp)
    "$KIT/lib/detect.sh" "$TARGET" > "$DETECTED"
    if [ "$STAGE" = 1 ]; then
      SRC="$DRAFT"
      if [ -e "$CFG" ] && ! cmp -s "$CFG" "$KIT/template/.claude/harness/config.json"; then
        cp "$CFG" "$DRAFT"; mv "$DETECTED" "$TARGET/.claude/harness/config.detected.json"
        say wrote "harness.config.draft.json (a copy of the current config; fresh detection in .claude/harness/config.detected.json)"
      else
        mv "$DETECTED" "$DRAFT"; say wrote "harness.config.draft.json (detected: $(jq -r '[.checks[].name] | join(", ")' "$DRAFT"); moved into .claude/harness/ by --activate)"
      fi
    elif [ ! -e "$CFG" ] || cmp -s "$CFG" "$KIT/template/.claude/harness/config.json"; then
      mv "$DETECTED" "$CFG"; say wrote ".claude/harness/config.json (detected: $(jq -r '[.checks[].name] | join(", ")' "$CFG"))"
    else
      mv "$DETECTED" "$TARGET/.claude/harness/config.detected.json"
      say kept ".claude/harness/config.json (already adapted); detection written to .claude/harness/config.detected.json to compare"
    fi
    ;;
  install)
    [ -e "$CFG" ] || { cp "$KIT/template/.claude/harness/config.json" "$CFG"; say wrote ".claude/harness/config.json (blank: edit it)"; }
    if [ -n "$CONFIG" ] && cmp -s "$CFG" "$KIT/template/.claude/harness/config.json"; then
      cp "$KIT/$CONFIG" "$CFG" 2>/dev/null || cp "$CONFIG" "$CFG"; say wrote ".claude/harness/config.json (from $CONFIG)"
    fi
    ;;
esac

if [ "$MODE" != update ]; then
  if [ -e "$TARGET/CLAUDE.md" ]; then
    if ! grep -qs 'harness:behaviour' "$TARGET/CLAUDE.md"; then
      cp "$KIT/template/CLAUDE.harness.md" "$TARGET/CLAUDE.harness.md"; claude_md_fill "$TARGET/CLAUDE.harness.md"
      say wrote "CLAUDE.harness.md (merge its sections into CLAUDE.md, then delete it)"
    fi
  else
    cp "$KIT/template/CLAUDE.harness.md" "$TARGET/CLAUDE.md"; claude_md_fill "$TARGET/CLAUDE.md"
    say wrote "CLAUDE.md (commands filled in; complete the CHANGE-ME parts)"
  fi
  if ! grep -qs '^\.claude/logs/' "$TARGET/.gitignore"; then
    printf '\n# Claude Code harness\n.claude/logs/\n.claude/settings.local.json\n.claude/settings.json.bak\n' >> "$TARGET/.gitignore"; say updated ".gitignore"
  fi
  mkdir -p "$TARGET/docs/plans" "$TARGET/docs/reviews" "$TARGET/docs/requirements"
fi

STATUS=0
if [ "$CHECK" = 1 ] && [ "$STAGE" = 1 ]; then
  echo
  echo "Staged: hooks are NOT active yet. Hook self-tests against this config:"
  ( cd "$TARGET" && HARNESS_CONFIG="$DRAFT" .claude/hooks/tests/run-hook-tests.sh 2>&1 | grep -E '^FAIL|hook tests' ) | sed 's/^/  /'
  echo "  Finish harness.config.draft.json, then: install.sh $TARGET --activate"
elif [ "$CHECK" = 1 ]; then
  echo
  echo "Checking the installation (scripts/harness/doctor.sh):"
  ( cd "$TARGET" && scripts/harness/doctor.sh ) | sed 's/^/  /'; STATUS=${PIPESTATUS[0]}
fi

echo
if [ -f "$SRC" ] && [ "$(jq '.setup_notes // [] | length' "$SRC")" -gt 0 ]; then
  echo "To review (also in .claude/harness/config.json, \"setup_notes\"):"
  jq -r '.setup_notes[] | "  - " + .' "$SRC"
fi
cat <<EOF

Next: review the changes (git status, git diff), then commit them yourself. Nothing was committed.
Changing harness files later from inside Claude Code needs CLAUDE_HARNESS_UNLOCK=1 when starting it.
EOF
exit "$STATUS"
