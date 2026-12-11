#!/bin/bash
# Kit self-test: builds sample repositories for each supported stack in a temp folder, runs
# `install.sh --auto` on them and checks what was detected, installed and verified.
# Needs: bash, git, jq, python3. Uses docker (only `docker compose config`, no containers) if installed.
#
# usage: tests/run-kit-tests.sh [-v]     -v prints the installer output

KIT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export TMPDIR="$WORK/tmp"; mkdir -p "$TMPDIR"
VERBOSE=0; [ "${1:-}" = -v ] && VERBOSE=1
PASS=0; FAIL=0

ok()   { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "FAIL  [$CASE] $1"; }
# usage: expect '<jq filter that must be true on config.json>' '<description>'
expect() { jq -e "$1" "$P/.claude/harness/config.json" >/dev/null 2>&1 && ok || fail "$2  ($1)"; }
has()    { [ -e "$P/$1" ] && ok || fail "missing $1"; }
hasnt()  { [ ! -e "$P/$1" ] && ok || fail "should not exist: $1"; }
guard()  {  # usage: guard <expected exit> <command>
  local rc
  jq -nc --arg c "$2" '{session_id:"kit", tool_input:{command:$c}}' |
    CLAUDE_PROJECT_DIR="$P" "$P/.claude/hooks/guard-bash.sh" >/dev/null 2>&1; rc=$?
  [ "$rc" = "$1" ] && ok || fail "guard: '$2' exit $rc, want $1"
}
new_repo() {  # usage: new_repo <name>; then create files; then install
  CASE="$1"; P="$WORK/$1"; mkdir -p "$P"; git -C "$P" init -q -b main
  git -C "$P" config user.email kit@example.com; git -C "$P" config user.name kit
}
f() { mkdir -p "$(dirname "$P/$1")"; printf '%b' "${2:-}" > "$P/$1"; }   # write a file in the repo
install_auto() {
  git -C "$P" add -A >/dev/null 2>&1; git -C "$P" commit -qm init >/dev/null 2>&1
  OUT=$("$KIT/install.sh" "$P" --auto "$@" 2>&1); RC=$?
  [ "$VERBOSE" = 1 ] && printf '%s\n' "$OUT" | sed "s/^/   [$CASE] /"
  printf '%s' "$OUT" | grep -q 'hook tests: [0-9]* passed, 0 failed' && ok || fail "hook self-tests did not pass: $(printf '%s' "$OUT" | grep 'hook tests')"
  printf '%s' "$OUT" | grep -q '^  ✗' && fail "doctor reported an error: $(printf '%s' "$OUT" | grep '^  ✗' | head -3)" || ok
}

# ---------------------------------------------------------------- Python with uv, ruff, mypy, pytest, alembic
new_repo python-uv
f pyproject.toml '[project]\nname = "svc"\ndependencies = ["fastapi", "alembic>=1.13"]\n[dependency-groups]\ndev = ["ruff>=0.5", "pytest>=8", "mypy"]\n[tool.ruff]\nline-length = 100\n'
f uv.lock; f alembic.ini; f Dockerfile 'FROM python:3.12\n'
f src/svc/__init__.py; f src/svc/services/users.py 'def n():\n    return 1\n'
f tests/services/test_users.py 'def test_n():\n    assert True\n'
f .github/workflows/ci.yml 'on: push\n'
install_auto
expect '.checks | length == 1 and .[0].name == "python"' 'one python check'
expect '.checks[0].tool_check == "uv run ruff --version"' 'uv runner + ruff'
expect '.checks[0].format == "uv run ruff format {files}"' 'ruff format'
expect '.checks[0].verify | index("uv run mypy {files}") and index("uv run pytest -q -x {tests}")' 'mypy + pytest'
expect '[.guard.block[].id] | index("alembic-downgrade") and index("docker-push")' 'alembic + docker push rules'
expect '[.guard.ask[].id] == ["alembic-upgrade"]' 'alembic upgrade asks'
expect '(has("ci") | not) and (.protect.harness | index(".github/workflows/"))' 'existing GitHub workflows protected, no CI field'
expect '.setup_notes | any(test("pyproject.toml"))' 'note: lint settings in pyproject'
hasnt .github/workflows/harness.yml; hasnt .gitlab/harness.gitlab-ci.yml
[ "$(cat "$P/.github/workflows/ci.yml")" = 'on: push' ] && ok || fail 'existing workflow was changed'
has CLAUDE.md; has .claude/settings.json; has .claude/harness/kit.json; hasnt .claude/harness/kit-version
jq -e '.version != "" and (.update_command | test("^/[^:]+:.*update"))' "$P/.claude/harness/kit.json" >/dev/null && ok || fail "kit.json lacks the version or the update command"
printf '%s' "$OUT" | grep -q 'harness kit version' && ok || fail 'doctor does not show the kit version'
grep -q 'uv run pytest -q -x <test files>' "$P/CLAUDE.md" && ok || fail 'CLAUDE.md commands not filled in'
grep -q '^# python-uv$' "$P/CLAUDE.md" && ok || fail 'CLAUDE.md title not filled in'
guard 2 'uv run alembic downgrade -1'; guard 0 'uv run alembic history'; guard 2 'git commit -m x'
# test_map: src/svc/services/users.py -> tests/services/test_users.py
T=$(cd "$P" && CLAUDE_PROJECT_DIR="$P" bash -c 'source .claude/hooks/lib/common.sh; map_tests 0 src/svc/services/users.py' | head -1)
[ "$T" = tests/services/test_users.py ] && ok || fail "test_map gave '$T'"
# Re-running --auto keeps an adapted config.
jq '.project = "adapted"' "$P/.claude/harness/config.json" > "$WORK/c" && mv "$WORK/c" "$P/.claude/harness/config.json"
"$KIT/install.sh" "$P" --auto --no-check >/dev/null 2>&1
expect '.project == "adapted"' 'second --auto keeps the adapted config'
has .claude/harness/config.detected.json
# --update restores engine files and keeps config.
echo '# local change' >> "$P/.claude/hooks/guard-bash.sh"
OUT=$("$KIT/install.sh" "$P" --update 2>&1)
cmp -s "$P/.claude/hooks/guard-bash.sh" "$KIT/template/.claude/hooks/guard-bash.sh" && ok || fail '--update did not restore guard-bash.sh'
expect '.project == "adapted"' '--update keeps config'
printf '%s' "$OUT" | grep -q 'updated  .claude/hooks/guard-bash.sh' && ok || fail '--update did not report the updated file'

# ---------------------------------------------------------------- Staged setup (what the setup skill does)
new_repo staged
f requirements.txt 'requests\n'; f app.py 'x = 1\n'
f .claude/settings.json '{"permissions":{"allow":["Bash(make test)"]}}'
git -C "$P" add -A; git -C "$P" commit -qm init
"$KIT/install.sh" "$P" --auto --stage >/dev/null 2>&1
jq -e '.hooks == null' "$P/.claude/settings.json" >/dev/null && ok || fail '--stage must not wire hooks into settings.json'
has harness.config.draft.json; hasnt .claude/harness/config.json; hasnt .claude/settings.json.bak
grep -q 'python3 -m unittest\|py_compile' "$P/CLAUDE.md" && ok || fail 'CLAUDE.md not filled from the draft'
# A draft whose rule examples fail is refused.
cp "$P/harness.config.draft.json" "$WORK/good.json"
jq '.guard.block += [{"id":"bad","regex":"never-matches","message":"x","examples":{"block":["make deploy"]}}]' "$WORK/good.json" > "$P/harness.config.draft.json"
"$KIT/install.sh" "$P" --activate >/dev/null 2>&1 && fail '--activate accepted a draft with a failing rule example' || ok
hasnt .claude/harness/config.json
cp "$WORK/good.json" "$P/harness.config.draft.json"
OUT=$("$KIT/install.sh" "$P" --activate 2>&1); RC=$?
has .claude/harness/config.json; hasnt harness.config.draft.json
[ "$RC" = 0 ] && ok || fail "--activate exit $RC: $(printf '%s' "$OUT" | grep '✗' | head -3)"
jq -e '(.hooks.PreToolUse | length) > 0 and (.permissions.allow | index("Bash(make test)"))' "$P/.claude/settings.json" >/dev/null && ok || fail '--activate did not merge hooks'
has .claude/settings.json.bak
# Regression: the guard must answer fast on a long multi-line command (it once looped forever).
CMD=$(printf 'cfg=.claude/harness/config.json && jq %s\n| .guard.block += [{"regex": "^a|b|c|d|e"}]\n| .x = 1\n%s $cfg > /tmp/c.json && mv /tmp/c.json $cfg' "'" "'")
jq -nc --arg c "$CMD" '{session_id:"kit", tool_input:{command:$c}}' |
  CLAUDE_PROJECT_DIR="$P" perl -e 'alarm 5; exec @ARGV' "$P/.claude/hooks/guard-bash.sh" >/dev/null 2>&1; RC=$?
[ "$RC" = 2 ] && ok || fail "guard on a long command: exit $RC (want 2 within 5 s; 142 = timed out)"

# ---------------------------------------------------------------- Plain Python, unittest, no linter: real end-to-end run
new_repo python-plain
f requirements.txt 'requests\n'
f calc.py 'def add(a, b):\n    return a + b\n'
f test_calc.py 'import unittest\nfrom calc import add\n\nclass T(unittest.TestCase):\n    def test_add(self):\n        self.assertEqual(add(2, 3), 5)\n'
install_auto
expect '.checks[0].lint == ["python3 -m py_compile {files}"]' 'syntax check when no linter'
expect '.checks[0].verify | index("python3 -m unittest -q {tests}")' 'unittest when no pytest'
expect '.setup_notes | any(test("no Python linter"))' 'note: no linter'
expect '.protect.harness | index(".github/workflows/") | not' 'no workflows path when the project has none'
hasnt .github/workflows/harness.yml; hasnt .gitlab/harness.gitlab-ci.yml
printf 'def add(a, b):\n    return a - b\n' > "$P/calc.py"
(cd "$P" && scripts/harness/verify-changed.sh calc.py >/dev/null 2>&1); RC=$?
[ "$RC" = 1 ] && ok || fail "verify with a failing test: exit $RC, want 1"
printf 'def add(a, b):\n    return a + b\n' > "$P/calc.py"
(cd "$P" && scripts/harness/verify-changed.sh calc.py >/dev/null 2>&1); RC=$?
[ "$RC" = 0 ] && ok || fail "verify after the fix: exit $RC, want 0"
# Stop gate: files changed through the shell are verified; files already modified before the session are not.
gate_input() { jq -nc '{session_id:"kit-session"}'; }
gate() { (cd "$P" && gate_input | CLAUDE_PROJECT_DIR="$P" .claude/hooks/stop-gate.sh 2>"$WORK/gate.err" >/dev/null); }
printf 'def broken(:\n' > "$P/old_broken.py"                        # broken before the session starts
(cd "$P" && gate_input | CLAUDE_PROJECT_DIR="$P" .claude/hooks/session-snapshot.sh)
gate; RC=$?
[ "$RC" = 0 ] && ok || fail "stop gate, nothing changed this session: exit $RC, want 0 (old_broken.py predates the session)"
sed -i.orig 's/a + b/a - b/' "$P/calc.py" && rm -f "$P/calc.py.orig"   # changed with sed, not with Edit
gate; RC=$?
[ "$RC" = 2 ] && grep -q 'verification gate failed' "$WORK/gate.err" && ok || fail "stop gate after a shell change that breaks a test: exit $RC, want 2"
grep -q 'old_broken' "$WORK/gate.err" && fail 'stop gate verified a file the session never touched' || ok
printf 'def add(a, b):\n    return b + a\n' > "$P/calc.py"        # fixed (differently), again without Edit
gate; RC=$?
[ "$RC" = 0 ] && ok || fail "stop gate after the shell fix: exit $RC, want 0"
gate; RC=$?
[ "$RC" = 0 ] && ok || fail "stop gate again with no new changes: exit $RC, want 0"
rm -f "$P/old_broken.py"

# ---------------------------------------------------------------- Updating a project installed by an older kit
new_repo upgrade
f requirements.txt 'requests\n'; f app.py 'x = 1\n'
install_auto
S=$P/.claude/settings.json; C=$P/.claude/harness/config.json
jq '(.hooks.PreToolUse[] | select(.hooks[0].command | test("protect-files")) | .matcher) = "Edit|Write|MultiEdit|NotebookEdit"
    | .hooks.PostToolUse[0].matcher = "Edit|Write|MultiEdit"
    | .hooks.SessionStart |= map(select(.hooks[0].command | test("session-snapshot") | not))
    | .permissions.deny += ["Read(./.env.*)"]
    | .permissions.allow += ["Bash(make test)"]
    | .hooks.Stop += [{"hooks":[{"type":"command","command":"echo own-stop-hook"}]}]' "$S" > "$WORK/s" && mv "$WORK/s" "$S"
jq 'del(.protect.ask) | .protect.harness -= [".claude/commands/", ".claude/skills/"] | .protect.harness += ["my/own.cfg"]' \
  "$C" > "$WORK/c" && mv "$WORK/c" "$C"
"$KIT/install.sh" "$P" --update >/dev/null 2>&1
jq -e '[.hooks.PreToolUse[] | select(.hooks[0].command | test("protect-files")) | .matcher] == ["Edit|Write|MultiEdit|NotebookEdit|Read|Grep"]' "$S" >/dev/null && ok || fail 'update: protect-files matcher not updated'
jq -e '.hooks.PostToolUse[0].matcher == "Edit|Write|MultiEdit|NotebookEdit"' "$S" >/dev/null && ok || fail 'update: lint-feedback matcher not updated'
jq -e '[.hooks.SessionStart[].hooks[].command] | any(test("session-snapshot"))' "$S" >/dev/null && ok || fail 'update: snapshot hook not added'
jq -e '.permissions.deny | index("Read(./.env.*)") | not' "$S" >/dev/null && ok || fail 'update: retired Read(./.env.*) deny not removed'
jq -e '(.permissions.allow | index("Bash(make test)")) and ([.hooks.Stop[].hooks[].command] | index("echo own-stop-hook"))' "$S" >/dev/null && ok || fail 'update: the project'"'"'s own settings were not kept'
jq -e '.protect.ask == ["CLAUDE.md", ".claude/rules/"]' "$C" >/dev/null && ok || fail 'update: protect.ask not added'
jq -e '.protect.harness | index(".claude/commands/") and index(".claude/skills/") and index("my/own.cfg")' "$C" >/dev/null && ok || fail 'update: protected paths not merged'
(cd "$P" && scripts/harness/doctor.sh >/dev/null 2>&1) && ok || fail 'update: doctor reports errors afterwards'

# ---------------------------------------------------------------- Node: pnpm, Vue, ESLint, Prettier, Vitest, deploy scripts
new_repo node-vue
f package.json '{"name":"shop-web","scripts":{"build":"vite build","deploy:prod":"vercel --prod","release":"semantic-release","lint":"eslint ."},"devDependencies":{"eslint":"9","prettier":"3","vitest":"2","vue-tsc":"2","typescript":"5"}}'
f pnpm-lock.yaml; f eslint.config.js; f tsconfig.json '{}'; f src/App.vue; f src/main.ts
f .gitlab-ci.yml 'stages: [test]\n'
install_auto
expect '.project == "shop-web"' 'name from package.json'
expect '.checks[0].lint == ["pnpm exec eslint --quiet --fix {files}"]' 'pnpm + eslint'
expect '.checks[0].verify | index("pnpm exec vue-tsc --noEmit") and index("pnpm exec vitest related --run --passWithNoTests {files}")' 'vue-tsc + vitest'
expect '.checks[0].match | test("ts") and test("vue") and (test("svelte|jsx|tsx") | not)' 'match only present extensions'
expect '[.guard.block[].id] | index("deploy-scripts") and index("package-publish")' 'deploy scripts + publish'
expect '.protect.harness | index(".gitlab-ci.yml") and index("eslint.config.js") and index("tsconfig.json")' 'existing .gitlab-ci.yml + lint configs protected'
expect '.protect.harness | index(".github/workflows/") | not' 'no GitHub path for a GitLab project'
hasnt .gitlab/harness.gitlab-ci.yml
git -C "$P" diff --quiet -- .gitlab-ci.yml && ok || fail '.gitlab-ci.yml was changed'
printf '%s' "$OUT" | grep -qi 'gitlab-ci\|include:' && fail 'installer still talks about CI' || ok
guard 2 'pnpm run deploy:prod'; guard 2 'npm run release'; guard 0 'npm run build'; guard 2 'npm publish'
guard 2 'docker exec web pnpm run deploy:prod'

# ---------------------------------------------------------------- Monorepo: compose containers, nested units, existing settings + CLAUDE.md
new_repo mono
f compose.yaml 'services:\n  api:\n    image: python:3.12\n    volumes:\n      - ./backend:/app\n  web:\n    image: node:20\n    container_name: web-dev\n    volumes:\n      - ./frontend:/usr/src/app\n'
f package.json '{"name":"mono","private":true,"workspaces":["frontend"],"devDependencies":{"husky":"9"}}'
f backend/requirements.txt 'flask\nflask-migrate\npytest\nruff\n'
f backend/app/__init__.py; f backend/app/services/user/purge.py 'x = 1\n'
f backend/app/tests/services/user/test_purge.py 'def test_p():\n    assert True\n'
f frontend/package.json '{"name":"front","devDependencies":{"eslint":"9","jest":"29","typescript":"5"}}'
f frontend/tsconfig.json '{}'; f frontend/src/index.ts
f .claude/settings.json '{"permissions":{"allow":["Bash(make test)"]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo own-stop-hook"}]}]}}'
f CLAUDE.md '# Mono\n\nOur own notes.\n'
install_auto
expect '[.checks[].name] | sort == ["node:frontend","python:backend"]' 'backend + frontend checks, no root check'
expect '(.checks[] | select(.name == "python:backend") | .match) == "^backend/.*\\.(py)$"' 'backend match'
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  expect '.checks[] | select(.name == "python:backend") | .container == "mono-api-1" and .workdir == "/app"' 'api container from compose'
  expect '.checks[] | select(.name == "node:frontend") | .container == "web-dev" and .workdir == "/usr/src/app"' 'container_name from compose'
  expect '.checks[] | select(.name == "python:backend") | .tool_check == "python -m ruff --version"' 'plain python inside a container'
else
  echo "skip  [mono] docker compose not available: container detection not tested"
fi
expect '.checks[] | select(.name == "node:frontend") | .verify | index("npx --no-install jest --findRelatedTests --passWithNoTests {files}")' 'jest related'
expect '[.guard.block[].id] | index("flask-db-downgrade")' 'flask-migrate rule'
I=$(jq '[.checks[].name] | index("python:backend")' "$P/.claude/harness/config.json")
T=$(cd "$P" && CLAUDE_PROJECT_DIR="$P" bash -c "source .claude/hooks/lib/common.sh; map_tests $I app/services/user/purge.py" | head -1)
[ "$T" = app/tests/services/user/test_purge.py ] && ok || fail "mirrored test_map gave '$T'"
jq -e '.permissions.allow | index("Bash(make test)") and index("Bash(scripts/harness/verify-changed.sh:*)")' "$P/.claude/settings.json" >/dev/null && ok || fail 'settings permissions not merged'
jq -e '[.hooks.Stop[].hooks[].command] | index("echo own-stop-hook") and any(test("stop-gate.sh"))' "$P/.claude/settings.json" >/dev/null && ok || fail 'settings hooks not merged'
has .claude/settings.json.bak; has CLAUDE.harness.md
grep -q 'Our own notes.' "$P/CLAUDE.md" && ok || fail 'existing CLAUDE.md changed'

# ---------------------------------------------------------------- Go, Rust workspace, PHP/Laravel, Ruby/Rails, JVM, nothing
new_repo go-svc
f go.mod 'module example.com/svc\n\ngo 1.22\n'; f main.go 'package main\n'; f internal/x/x.go 'package x\n'; f .golangci.yml
install_auto
expect '.checks[0].name == "go" and .checks[0].format == "gofmt -w {files}"' 'go check'
expect '.checks[0].verify | any(test("golangci-lint run")) and any(test("^go test "))' 'golangci + go test'
expect '.protect.harness | index(".golangci.yml")' 'golangci config protected'

new_repo rust-ws
f Cargo.toml '[workspace]\nmembers = ["crates/a"]\n'; f crates/a/Cargo.toml '[package]\nname = "a"\n'; f crates/a/src/lib.rs
install_auto
expect '[.checks[].name] == ["rust"]' 'one check for the workspace, none per member'

new_repo laravel
f composer.json '{"require":{"laravel/framework":"^11"},"require-dev":{"laravel/pint":"^1","larastan/larastan":"^2","phpunit/phpunit":"^11"}}'
f artisan; f app/Models/User.php '<?php\n'; f tests/Unit/Models/UserTest.php '<?php\n'
install_auto
expect '.checks[0].format == "vendor/bin/pint {files}" and (.checks[0].lint | index("vendor/bin/phpstan analyse --no-progress {files}"))' 'pint + phpstan'
expect '[.guard.block[].id] | index("laravel-destructive")' 'laravel rule'
guard 2 'php artisan migrate:fresh --seed'; guard 0 'php artisan migrate:status'
T=$(cd "$P" && CLAUDE_PROJECT_DIR="$P" bash -c 'source .claude/hooks/lib/common.sh; map_tests 0 app/Models/User.php' | head -1)
[ "$T" = tests/Unit/Models/UserTest.php ] && ok || fail "php test_map gave '$T'"

new_repo rails
f Gemfile "source 'https://rubygems.org'\ngem 'rails'\ngem 'rspec-rails'\ngem 'rubocop'\n"
f bin/rails; f app/models/user.rb; f spec/models/user_spec.rb
install_auto
expect '.checks[0].verify | index("bundle exec rspec {tests}")' 'rspec'
expect '[.guard.block[].id] | index("rails-destructive")' 'rails rule'
guard 2 'bin/rails db:drop'; guard 0 'bin/rails db:migrate:status'

new_repo jvm
f build.gradle; f gradlew; f src/main/java/App.java 'class App {}\n'
install_auto
expect '.checks[0].verify == ["./gradlew -q check"]' 'gradle wrapper'

new_repo nothing
f README.md '# just docs\n'
install_auto
expect '.checks == [] and (.setup_notes | any(test("No supported stack")))' 'no stack: empty checks and a note'

# ---------------------------------------------------------------- Version notices (the plugin's session-start hook)
new_repo notices
f requirements.txt 'requests\n'; f app.py 'x = 1\n'
install_auto
MKT=$(jq -r .name "$KIT/.claude-plugin/marketplace.json"); PLG=$(jq -r .name "$KIT/.claude-plugin/plugin.json")
CUR=$(jq -r .version "$KIT/.claude-plugin/plugin.json"); FH=$WORK/home; KJ=$P/.claude/harness/kit.json
mkdir -p "$WORK/release/.claude-plugin" "$FH/.claude/plugins/marketplaces"
git -C "$WORK/release" init -q -b main
printf '{"name":"%s","version":"99.0.0"}\n' "$PLG" > "$WORK/release/.claude-plugin/plugin.json"
git -C "$WORK/release" add -A; git -C "$WORK/release" -c user.email=k@example.com -c user.name=k commit -qm release
git clone -q --bare "$WORK/release" "$WORK/release.git"
git clone -q "$WORK/release.git" "$FH/.claude/plugins/marketplaces/$MKT"
jq -n --arg m "$MKT" --arg l "$FH/.claude/plugins/marketplaces/$MKT" '{($m): {installLocation: $l}}' > "$FH/.claude/plugins/known_marketplaces.json"
vc() { echo '{}' | HOME="$FH" TMPDIR="$WORK/vc-$1" CLAUDE_PROJECT_DIR="$P" "$KIT/lib/version-check.sh"; }
O=$(vc 1)
printf '%s' "$O" | jq -e '.systemMessage | contains("99.0.0 is available") and contains("claude plugin update")' >/dev/null && ok || fail "no notice for a newer release: $O"
printf '%s' "$O" | jq -e '.hookSpecificOutput.additionalContext | contains("99.0.0")' >/dev/null && ok || fail 'the notice is not given to Claude as well'
printf '%s' "$O" | jq -e '.systemMessage | contains("This project") | not' >/dev/null && ok || fail 'project notice although the project is current'
jq '.version = "0.1.0"' "$KJ" > "$WORK/kj" && mv "$WORK/kj" "$KJ"
O=$(vc 2)
printf '%s' "$O" | jq -e --arg c "/$PLG:" '.systemMessage | contains("harness is 0.1.0") and contains($c)' >/dev/null && ok || fail "no project-behind notice with the update command: $O"
rm -f "$FH/.claude/plugins/known_marketplaces.json"   # from here on: no release check (offline)
jq '.version = "98.0.0"' "$KJ" > "$WORK/kj" && mv "$WORK/kj" "$KJ"
O=$(vc 3)
printf '%s' "$O" | jq -e '.systemMessage | contains("newer than your plugin") and contains("claude plugin update")' >/dev/null && ok || fail "no notice when the project is ahead of the plugin: $O"
jq --arg v "$CUR" '.version = $v' "$KJ" > "$WORK/kj" && mv "$WORK/kj" "$KJ"
O=$(vc 4)
[ -z "$O" ] && ok || fail "notice although everything is current and no release check is possible: $O"

# ---------------------------------------------------------------- Plugin manifests
CASE=plugin
if command -v claude >/dev/null 2>&1; then
  claude plugin validate "$KIT" >/dev/null 2>&1 && ok || fail 'claude plugin validate (plugin) failed'
  claude plugin validate "$KIT/.claude-plugin/marketplace.json" >/dev/null 2>&1 && ok || fail 'claude plugin validate (marketplace) failed'
  grep -q '^disable-model-invocation: true' "$KIT"/skills/*update*/SKILL.md && ok || fail 'the update skill must be started by a person only'
else
  echo "skip  [plugin] claude CLI not installed"
fi

# ---------------------------------------------------------------- No project names in the kit
CASE=generic
# (The company GitLab URL in README.md is where the kit is distributed from, not a project reference.)
if grep -rIl -i -E 'socrates' "$KIT" --exclude-dir=.git | grep -v '/tests/run-kit-tests.sh$' | grep -q .; then
  fail "project-specific names found: $(grep -rIl -i -E 'socrates' "$KIT" --exclude-dir=.git | grep -v '/tests/run-kit-tests.sh$' | tr '\n' ' ')"
else ok; fi

echo "kit tests: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
