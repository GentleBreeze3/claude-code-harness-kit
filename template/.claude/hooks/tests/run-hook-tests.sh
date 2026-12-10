#!/bin/bash
# Hook self-tests: pipe sample tool calls into the guards and check each decision.
# Core cases are fixed; project cases are generated from .claude/harness/config.json
# (protect.* paths, and each guard rule's "examples": {"block": [...], "allow": [...]}),
# so a new rule or protected path is tested without editing this file.
# Needs only bash and jq. Runs locally and in CI.
#
# usage: .claude/hooks/tests/run-hook-tests.sh

HOOKS="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "$HOOKS/../.." && pwd)"
export HARNESS_CONFIG="${HARNESS_CONFIG:-$ROOT/.claude/harness/config.json}"
# Isolate: a throwaway project dir (keeps the real harness log clean) and state dir.
CLAUDE_PROJECT_DIR="$(mktemp -d)"
TMPDIR="$(mktemp -d)"
export CLAUDE_PROJECT_DIR TMPDIR
unset CLAUDE_HARNESS_UNLOCK
PASS=0; FAIL=0

check() {  # usage: check <hook> <expected-exit> <json> [stdout-must-contain]
  local out err rc
  err=$(mktemp)
  out=$(printf '%s' "$3" | "$HOOKS/$1" 2>"$err"); rc=$?
  if [ "$rc" = "$2" ] && { [ -z "${4:-}" ] || printf '%s' "$out" | grep -q "$4"; }; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL  $1  expected exit $2${4:+ + '$4'}, got $rc"
    echo "      input:  $3"
    echo "      stderr: $(head -c 300 "$err")"
  fi
  rm -f "$err"
}
bash_cmd()  { jq -nc --arg c "$1" '{session_id:"test", tool_input:{command:$c}}'; }
edit_file() { jq -nc --arg f "$CLAUDE_PROJECT_DIR/$1" '{session_id:"test", tool_input:{file_path:$f}}'; }
blocks()    { check guard-bash.sh 2 "$(bash_cmd "$1")"; }
allows()    { check guard-bash.sh 0 "$(bash_cmd "$1")"; }
protects()  { check protect-files.sh 2 "$(edit_file "$1")"; }
permits()   { check protect-files.sh 0 "$(edit_file "$1")"; }
read_file() { jq -nc --arg f "$CLAUDE_PROJECT_DIR/$1" '{session_id:"test", tool_name:"Read", tool_input:{file_path:$f}}'; }
asks()      { check "$1" 0 "$2" '"permissionDecision":"ask"'; }
no_ask() {  # usage: no_ask <hook> <json>  -- allowed without a question
  local out rc
  out=$(printf '%s' "$2" | "$HOOKS/$1" 2>/dev/null); rc=$?
  if [ "$rc" = 0 ] && ! printf '%s' "$out" | grep -q '"ask"'; then PASS=$((PASS + 1))
  else FAIL=$((FAIL + 1)); echo "FAIL  $1  expected a plain allow, got exit $rc: $out"; echo "      input:  $2"; fi
}
cfg_list()  { jq -r "$1 // [] | .[]" "$HARNESS_CONFIG"; }
# A concrete path for a glob: "**/" -> "a/", "*" -> "x".
sample()    { local s="${1//\*\*\//a/}"; printf '%s' "${s//\*/x}"; }

[ -f "$HARNESS_CONFIG" ] || { echo "no config at $HARNESS_CONFIG"; exit 1; }

ALLOW_PUSH=$(jq -r '.guard.allow_git_push // false' "$HARNESS_CONFIG")
ALLOW_COMMIT=$(jq -r '.guard.allow_git_commit // false' "$HARNESS_CONFIG")
echo "core: must block"
for c in 'git push' 'git push --force origin main' 'git -C . push' 'cd app && git push' 'FOO=1 git push' \
  'docker exec app git push' 'bash -c "git push origin main"' 'git reset --hard HEAD~1' \
  'git reset --soft HEAD~1 && git reset --hard' 'git clean -fd' 'git checkout .' 'git restore .' \
  'git branch -D feature/x' 'git commit --no-verify -m "x"' 'docker rm -f app' 'docker volume rm data' \
  'docker system prune -a' 'docker compose down -v' 'mysql -e "DROP TABLE users"' 'psql -c "truncate table users"' \
  'rm -rf /' 'rm -rf ~' 'rm -r -f .' 'rm --recursive --force *' 'sudo rm -rf $HOME' 'cat .env' \
  'cat config/app.env.production' 'echo KEY=1 >> .env.local'; do
  case "$c" in *push*) [ "$ALLOW_PUSH" = true ] && continue ;; esac
  blocks "$c"
done
if [ "$ALLOW_PUSH" != true ]; then
  for c in 'gh pr create --fill' 'gh pr merge 12 --squash'; do blocks "$c"; done
fi
if [ "$ALLOW_COMMIT" != true ]; then
  for c in 'git commit -m "fix: do not git push from scripts"' 'git commit -am x' 'git -C app commit --amend' \
    'git add -A && git commit -m x' 'docker exec app git commit -m x' 'sh -c "git commit -m x"' \
    'git merge feature/x' 'git rebase origin/main' 'git cherry-pick abc123' 'git revert HEAD' \
    'git am < fix.patch' 'git pull' 'git commit-tree HEAD^{tree} -m x'; do
    blocks "$c"
  done
fi

echo "core: must allow"
for c in 'git status' 'git diff main...HEAD' 'git log --oneline --grep="git push"' \
  'git add src/app.py' 'git merge-base HEAD origin/main' 'git log --grep="commit"' 'git stash list' \
  'gh pr view 12' 'rm -rf node_modules/.cache' 'rm tmp.txt' 'ls -la' \
  'grep -rn "getenv" src' 'echo "drop tables are bad"' 'node -e "console.log(process.env.HOME)"' \
  'grep -rn import.meta.env src' 'docker ps'; do
  allows "$c"
done

echo "core: commands hidden inside other commands are checked too"
if [ "$ALLOW_PUSH" != true ]; then
  for c in 'bash -lc "git push"' 'bash -l -c "git push"' 'sh -ec "git push"' 'bash -c "ls && git push"' \
    'eval git push' 'eval "git push origin main"' 'echo $(git push)' 'echo `git push`' 'diff <(git push) a' \
    'echo origin | xargs git push' 'xargs -n1 git push' 'timeout 10 git push'; do
    blocks "$c"
  done
fi
for c in 'echo $(git status)' 'eval "echo hi"' 'bash -lc "echo hi"' 'ls | xargs -0 echo' 'echo $((1+2))' \
  'timeout 30 ls'; do
  allows "$c"
done

echo "core: recursive rm outside the project"
for c in 'rm -rf ~/Documents' 'rm -rf $HOME/projects' 'rm -rf /Users/someone/Documents' 'rm -rf ../other-project' \
  'rm -r -f /etc/nginx'; do
  blocks "$c"
done
for c in 'rm -rf node_modules' 'rm -rf ./build dist' 'rm -rf /tmp/build-123' 'docker exec app rm -rf /app/tmp' \
  "rm -rf $CLAUDE_PROJECT_DIR/build" 'rm ~/notes.txt'; do
  allows "$c"
done

echo "core: env templates are not secrets"
for c in 'cat .env.example' 'cat .env.sample' 'cp .env.example /tmp/check.txt' 'cat config/app.env.template'; do allows "$c"; done
for c in 'cat .env' 'cat .env.example .env.local'; do blocks "$c"; done
check protect-files.sh 0 "$(read_file .env.example)"
check protect-files.sh 2 "$(read_file .env)"
check protect-files.sh 2 "$(read_file .env.local)"
permits .env.example

echo "config: guard rule examples"
while IFS= read -r c; do [ -n "$c" ] && blocks "$c"; done <<EOF
$(jq -r '(.guard.block // [])[] | .examples.block // [] | .[]' "$HARNESS_CONFIG")
EOF
while IFS= read -r c; do [ -n "$c" ] && allows "$c"; done <<EOF
$(jq -r '((.guard.block // []) + (.guard.ask // []))[] | .examples.allow // [] | .[]' "$HARNESS_CONFIG")
EOF
while IFS= read -r c; do
  [ -n "$c" ] && check guard-bash.sh 0 "$(bash_cmd "$c")" '"permissionDecision":"ask"'
done <<EOF
$(jq -r '(.guard.ask // [])[] | .examples.ask // [] | .[]' "$HARNESS_CONFIG")
EOF

echo "config: protected secrets and generated files"
while IFS= read -r g; do [ -n "$g" ] && protects "$(sample "$g")"; done <<EOF
$(cfg_list .protect.secrets; cfg_list .protect.generated)
EOF

echo "config: harness files, from Edit/Write and from the shell"
while IFS= read -r h; do
  [ -z "$h" ] && continue
  case "$h" in */) p="${h}x.sh" ;; *) p="$h" ;; esac
  protects "$p"
  blocks "sed -i 's/a/b/' $p"
  blocks "echo x >> $p"
  blocks "cp /dev/null $p"
  blocks "rm -f $p"
  blocks "git checkout HEAD~1 -- $p"
  blocks "docker exec app sh -c \"echo x > /app/$p\""
  allows "cat $p"
  allows "git diff -- $p"
  CLAUDE_HARNESS_UNLOCK=1 check protect-files.sh 0 "$(edit_file "$p")"
  CLAUDE_HARNESS_UNLOCK=1 check guard-bash.sh 0 "$(bash_cmd "sed -i 's/a/b/' $p")"
  check guard-bash.sh 2 "$(bash_cmd "CLAUDE_HARNESS_UNLOCK=1 sed -i 's/a/b/' $p")"
done <<EOF
$(cfg_list .protect.harness)
EOF
blocks 'rm -rf .claude'
blocks 'find .claude/hooks -name "*.sh" -delete'
blocks 'ls .claude/hooks/*.sh | xargs rm'
blocks "python3 -c \"open('.claude/settings.json','w')\""
# A redirect to an ordinary file plus a harness path elsewhere: rewriting the config through a temp file is a
# write to the harness and is blocked. (Regression: this shape once made the redirect scan loop forever.)
blocks 'cfg=.claude/harness/config.json && jq ".a = 1" $cfg > /tmp/cfg.json && mv /tmp/cfg.json $cfg'
allows 'jq . .claude/harness/config.json > /tmp/cfg-copy.json'

echo "config: files changed only with the user's OK (protect.ask)"
while IFS= read -r a; do
  [ -z "$a" ] && continue
  case "$a" in */) p="${a}x.md" ;; *) p="$a" ;; esac
  also=""; case "$a" in */*) ;; *) also="sub/$a" ;; esac   # a bare file name matches in any folder
  for q in "$p" $also; do
    asks protect-files.sh "$(edit_file "$q")"
    asks guard-bash.sh "$(bash_cmd "echo x >> $q")"
    no_ask protect-files.sh "$(read_file "$q")"
    no_ask guard-bash.sh "$(bash_cmd "cat $q")"
    CLAUDE_HARNESS_UNLOCK=1 no_ask protect-files.sh "$(edit_file "$q")"
  done
done <<EOF
$(cfg_list .protect.ask)
EOF

echo "ordinary edits are unaffected"
permits 'src/app.ts'
permits 'docs/plans/plan_1.md'
allows "sed -i 's/a/b/' src/app.py"
allows 'echo "{}" > docs/reviews/review_code_1.round-1.json'
allows 'cp src/a.ts src/b.ts'

echo "fail closed"
out=$(printf '%s' "$(bash_cmd 'ls')" | PATH=/nonexistent /bin/bash "$HOOKS/guard-bash.sh" 2>/dev/null); rc=$?
if [ "$rc" = 2 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL  guard-bash.sh did not fail closed without jq (exit $rc)"; fi
HARNESS_CONFIG=/nonexistent/config.json check guard-bash.sh 2 "$(bash_cmd 'ls')"
HARNESS_CONFIG=/nonexistent/config.json check protect-files.sh 2 "$(edit_file 'src/app.ts')"

rm -rf "$CLAUDE_PROJECT_DIR" "$TMPDIR"
echo
echo "hook tests: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
