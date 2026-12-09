#!/bin/bash
# Detect a project's stack and print a harness config (JSON) for it on stdout.
#
# usage: lib/detect.sh <project dir>
#
# Deterministic: the same repository always gives the same config. It reads only files that are in the
# repository (tracked, or untracked and not ignored), and, when a compose file exists and docker is
# installed, `docker compose config` to find which container runs each part.
# What it cannot decide is listed in "setup_notes" for a person (or the setup skill) to finish.
#
# Per part of the repository (a folder with a package.json, pyproject.toml, go.mod, ...) it picks the
# tools the project already uses: formatter, linter, type checker, test runner, and how a source file
# maps to its tests. It never adds a tool the project does not have; where there is none, it says so.

KIT=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$1" 2>/dev/null && pwd -P) || { echo "detect: no such directory: $1" >&2; exit 1; }
cd "$ROOT" || exit 1
command -v jq >/dev/null 2>&1 || { echo "detect: jq is required" >&2; exit 1; }
git rev-parse --show-toplevel >/dev/null 2>&1 || { echo "detect: $ROOT is not a git repository" >&2; exit 1; }

NL=$'\n'
NOTES=""; CHECKS=""; BLOCK=""; ASK=""; HARNESS_EXTRA=""
note()  { NOTES="$NOTES$1$NL"; }
arr()   { jq -nc '$ARGS.positional' --args "$@"; }          # JSON array from words
esc()   { printf '%s' "$1" | sed 's/[][\.*^$()+?{}|/]/\\&/g'; } # regex-escape a literal
has_file() { printf '%s\n' "$FILES" | grep -Eq "$1"; }

# Every file in the repository, minus vendored and generated trees.
FILES=$(git ls-files --cached --others --exclude-standard 2>/dev/null |
  grep -Ev '(^|/)(node_modules|vendor|\.venv|venv|dist|build|target|\.next|\.nuxt|coverage|__pycache__)/' | sort -u)

# ---------- Units: folders (depth <= 3) that hold a manifest ----------
kind_of() {  # manifest file name -> stack
  case "$1" in
    (package.json) echo node ;;
    (pyproject.toml|requirements.txt|setup.py|Pipfile) echo python ;;
    (go.mod) echo go ;;
    (Cargo.toml) echo rust ;;
    (composer.json) echo php ;;
    (Gemfile) echo ruby ;;
    (pom.xml|build.gradle|build.gradle.kts) echo jvm ;;
    (*.csproj|*.fsproj) echo dotnet ;;
  esac
}
list_units() {
  local f k
  printf '%s\n' "$FILES" | awk -F/ 'NF <= 3' | while IFS= read -r f; do
    k=$(kind_of "$(basename "$f")")
    [ -n "$k" ] && printf '%s\t%s\n' "$k" "$(dirname "$f")"
  done | grep -Ev '(^|/)(examples?|samples?|fixtures?|testdata|docs?)(/|$)' | sort -u
}
UNITS=$(list_units)

# Rust: a member crate of a workspace is checked through the workspace root.
for d in $(printf '%s\n' "$UNITS" | awk -F'\t' '$1=="rust"{print $2}'); do
  for a in $(printf '%s\n' "$UNITS" | awk -F'\t' '$1=="rust"{print $2}'); do
    [ "$a" != "$d" ] || continue
    if { [ "$a" = . ] || case "$d" in "$a"/*) true ;; *) false ;; esac; } && grep -q '^\[workspace\]' "$a/Cargo.toml" 2>/dev/null; then
      UNITS=$(printf '%s\n' "$UNITS" | grep -vxF "$(printf 'rust\t%s' "$d")")
    fi
  done
done

UNIT_DIRS=$(printf '%s\n' "$UNITS" | cut -f2 | sort -u)   # after dropping workspace members

# Files of a unit with given extensions, excluding nested units. usage: unit_files <dir> <ext regex>
nested_of() {
  local d="$1"
  printf '%s\n' "$UNIT_DIRS" | while IFS= read -r n; do
    [ -n "$n" ] && [ "$n" != "$d" ] || continue
    if [ "$d" = . ] || case "$n" in "$d"/*) true ;; *) false ;; esac; then echo "$n"; fi
  done
}
unit_files() {
  local d="$1" ext="$2" pre="" nested
  [ "$d" = . ] || pre="$d/"
  nested=$(nested_of "$d" | sed 's/[.]/\\./g' | paste -sd'|' -)
  printf '%s\n' "$FILES" | grep -E "^$(esc "$pre").*\\.($ext)\$" |
    { if [ -n "$nested" ]; then grep -Ev "^($nested)/"; else cat; fi; }
}
# The "match" regex of a check: files of the unit with these extensions, not inside nested units.
match_re() {
  local d="$1" exts="$2" pre="" neg="" n rel
  [ "$d" = . ] || pre="$(esc "$d")/"
  for n in $(nested_of "$d"); do
    rel=${n#"$d"/}; [ "$d" = . ] && rel=$n
    neg="${neg:+$neg|}$(esc "$rel")"
  done
  printf '^%s%s.*\\.(%s)$' "$pre" "${neg:+(?!($neg)/)}" "$exts"
}
# Extensions (from a list) that the unit really has. usage: present_exts <dir> <ext> ...
present_exts() {
  local d="$1" e out=""; shift
  for e in "$@"; do unit_files "$d" "$e" | grep -q . && out="${out:+$out|}$e"; done
  printf '%s' "$out"
}
in_unit() { if [ "$1" = . ]; then echo "$2"; else echo "$1/$2"; fi; }
label()   { if [ "$2" = . ]; then echo "$1"; else echo "$1:$2"; fi; }

# ---------- Containers: which compose service mounts each folder ----------
COMPOSE_JSON=""
if command -v docker >/dev/null 2>&1; then
  for cf in compose.yaml compose.yml docker-compose.yaml docker-compose.yml docker-compose.dev.yml docker-compose.dev.yaml compose.dev.yaml docker-compose.local.yml; do
    [ -f "$cf" ] || continue
    COMPOSE_JSON=$(cd "$ROOT" && docker compose -f "$cf" config --format json 2>/dev/null) && break
    note "Compose file $cf exists but 'docker compose config' failed (missing env file?). Checks run on the host; set \"container\"/\"workdir\" per check if the tools only exist in containers."
    COMPOSE_JSON=""
  done
elif printf '%s\n' "$FILES" | grep -Eq '^(docker-)?compose(\.[a-z]+)?\.ya?ml$'; then
  note "A compose file exists but docker is not installed here, so containers were not detected. If the tools only exist in containers, set \"container\"/\"workdir\" per check."
fi
# Sets CONTAINER and WORKDIR for a unit folder (empty when no service bind-mounts it).
container_for() {
  CONTAINER=""; WORKDIR=""
  [ -n "$COMPOSE_JSON" ] || return 0
  local p="$ROOT"; [ "$1" = . ] || p="$ROOT/$1"
  local hit
  hit=$(printf '%s' "$COMPOSE_JSON" | jq -r --arg p "$p" '
    (.name // "") as $proj
    | [ .services // {} | to_entries[] | .key as $svc | .value as $v
        | ($v.volumes // [])[] | select(.type == "bind") | . as $vol
        | select($p == $vol.source or ($p | startswith($vol.source + "/")))
        | { c: ($v.container_name // ($proj + "-" + $svc + "-1")),
            w: ($vol.target + ($p | ltrimstr($vol.source))),
            n: ($vol.source | length) } ]
    | sort_by(-.n) | first // empty | "\(.c)\u001f\(.w)"')
  [ -n "$hit" ] || return 0
  CONTAINER=${hit%%$'\x1f'*}; WORKDIR=${hit#*$'\x1f'}
}

# ---------- Emitters ----------
add_check() {  # name dir match container workdir tool_check format lint-json verify-json test_map-json
  CHECKS="$CHECKS$(jq -nc --arg name "$1" --arg dir "$2" --arg match "$3" --arg container "$4" \
    --arg workdir "$5" --arg tool "$6" --arg format "$7" --argjson lint "$8" --argjson verify "$9" \
    --argjson tm "${10}" '{name:$name, match:$match, dir:$dir, container:$container, workdir:$workdir,
      tool_check:$tool, format:$format, lint:$lint, verify:$verify, test_map:$tm}')$NL"
}
add_rule() {  # block|ask id regex message examples-json
  local r
  r=$(jq -nc --arg id "$2" --arg regex "$3" --arg message "$4" --argjson ex "$5" \
    '{id:$id, regex:$regex, message:$message, examples:$ex}')
  if [ "$1" = block ]; then BLOCK="$BLOCK$r$NL"; else ASK="$ASK$r$NL"; fi
}
W='(^|[[:space:]/])'   # start of a command word (also after a path or a runner like `npx`)

# ---------- Python ----------
detect_python() {
  local d="$1" deps runner="" py tool="" fmt="" lint="" verify="" tm="[]" exts tests td cmdtest=""
  exts=$(present_exts "$d" py); [ -n "$exts" ] || return 0
  deps=$(cd "$d" && cat pyproject.toml setup.cfg setup.py Pipfile tox.ini requirements*.txt requirements/*.txt 2>/dev/null | tr 'A-Z' 'a-z')
  dep() { printf '%s' "$deps" | grep -Eq "(^|[^a-z0-9_.-])$1([^a-z0-9_-]|$)"; }
  cfgf() { local f; for f in "$@"; do [ -e "$(in_unit "$d" "$f")" ] && return 0; done; return 1; }
  container_for "$d"
  if [ -n "$CONTAINER" ]; then py="python"
  elif [ -f "$(in_unit "$d" uv.lock)" ]; then runner="uv run"
  elif [ -f "$(in_unit "$d" poetry.lock)" ] || printf '%s' "$deps" | grep -q '\[tool\.poetry\]'; then runner="poetry run"
  elif [ -f "$(in_unit "$d" Pipfile)" ]; then runner="pipenv run"
  elif [ -x "$(in_unit "$d" .venv/bin/python)" ]; then py=".venv/bin/python"
  else py="python3"; fi
  x() { if [ -n "$runner" ]; then echo "$runner $1"; else echo "$py -m $1"; fi; }
  pyrun() { if [ -n "$runner" ]; then echo "$runner python $1"; else echo "$py $1"; fi; }
  local L=() V=()
  if dep ruff || printf '%s' "$deps" | grep -q '\[tool\.ruff' || cfgf ruff.toml .ruff.toml; then
    tool="$(x ruff) --version"
    L+=("$(x ruff) check --fix {files}"); V+=("$(x ruff) check {files}")
    if ! dep black; then fmt="$(x ruff) format {files}"; V+=("$(x ruff) format --check {files}"); fi
  elif dep flake8 || cfgf .flake8 || grep -qs '^\[flake8\]' "$(in_unit "$d" setup.cfg)" "$(in_unit "$d" tox.ini)"; then
    tool="$(x flake8) --version"; L+=("$(x flake8) {files}"); V+=("$(x flake8) {files}")
  elif dep pylint || cfgf .pylintrc pylintrc; then
    tool="$(x pylint) --version"; L+=("$(x pylint) --errors-only {files}"); V+=("$(x pylint) --errors-only {files}")
  else
    L+=("$(pyrun "-m py_compile") {files}"); V+=("$(pyrun "-m py_compile") {files}")
    note "$(label python "$d"): no Python linter found (ruff, flake8, pylint); only a syntax check runs. Adding ruff is the usual choice."
  fi
  if dep black; then fmt="$(x black) -q {files}"; V+=("$(x black) --check -q {files}"); fi
  if dep mypy || printf '%s' "$deps" | grep -q '\[tool\.mypy' || cfgf mypy.ini .mypy.ini; then V+=("$(x mypy) {files}"); fi
  if cfgf pyrightconfig.json || printf '%s' "$deps" | grep -q '\[tool\.pyright'; then V+=("$(x pyright) {files}"); fi
  [ -n "$tool" ] || tool="$(pyrun --version)"
  # Tests: where do the test files live?
  tests=$(unit_files "$d" py | sed "s|^$( [ "$d" = . ] || esc "$d/")||" | grep -E '(^|/)(test_[^/]+|[^/]+_test)\.py$')
  if [ -n "$tests" ]; then
    if dep pytest || cfgf pytest.ini conftest.py || printf '%s' "$deps" | grep -q '\[tool\.pytest'; then
      cmdtest="$(x pytest) -q -x {tests}"
    else
      cmdtest="$(x unittest) -q {tests}"
    fi
    V+=("$cmdtest")
    # The folder that holds most test files, up to and including a "tests"/"test" folder.
    td=$(printf '%s\n' "$tests" | awk -F/ '{p=""; for(i=1;i<NF;i++){p=p (i>1?"/":"") $i; if($i=="tests"||$i=="test"){print p; next}} print "."}' |
      sort | uniq -c | sort -rn | awk 'NR==1{print $2}')
    if [ "$td" = . ] || [ -z "$td" ]; then
      tm=$(jq -nc '[{from:"^(?<t>(.*/)?(test_[^/]+|[^/]+_test)\\.py)$", to:"{t}"},
                    {from:"^(?<d>(.+/)?)(?<m>[^/]+)\\.py$", to:"{d}test_{m}.py"}]')
      note "$(label python "$d"): tests sit next to the code; test_map assumes test_<module>.py in the same folder. Check it."
    else
      tm=$(jq -nc --arg td "$td" '[
        {from:"^(?<t>(.*/)?(test_[^/]+|[^/]+_test)\\.py)$", to:"{t}"},
        {from:"^(src/)?(?<p>(.+/)?)(?<m>[^/]+)\\.py$", to:($td + "/{p}test_{m}.py")},
        {from:"^(src/)?[^/]+/(?<p>(.+/)?)(?<m>[^/]+)\\.py$", to:($td + "/{p}test_{m}.py")},
        {from:"^(src/)?(.+/)?(?<m>[^/]+)\\.py$", to:($td + "/test_{m}.py")}]')
      note "$(label python "$d"): test_map guesses tests in $td/ named test_<module>.py (mirrored folders, or flat). Check it against a few real files; tests that do not follow this are not run by the Stop gate."
    fi
  else
    note "$(label python "$d"): no test files (test_*.py) found; the Stop gate only lints."
  fi
  add_check "$(label python "$d")" "$d" "$(match_re "$d" py)" "$CONTAINER" "$WORKDIR" "$tool" "$fmt" \
    "$(arr "${L[@]}")" "$(arr "${V[@]}")" "$tm"
  [ -n "$CONTAINER" ] && note "$(label python "$d"): runs in container $CONTAINER (compose bind-mounts $d at $WORKDIR). Tools are called without uv/poetry there; check that 'docker exec $CONTAINER $tool' works."
  # Migrations
  if dep alembic || cfgf alembic.ini; then
    add_rule block alembic-downgrade "${W}alembic[[:space:]].*downgrade" \
      "Migration rollbacks are run by a person. Say which revision and why, and ask the user." \
      '{"block":["alembic downgrade -1","uv run alembic downgrade base"],"allow":["alembic history"]}'
    add_rule ask alembic-upgrade "${W}alembic[[:space:]].*upgrade" \
      "Applying a migration changes the database. Confirm the migration was reviewed." '{"ask":["alembic upgrade head"]}'
  fi
  if dep flask-migrate; then
    add_rule block flask-db-downgrade "flask[[:space:]]+db[[:space:]]+downgrade" \
      "Migration rollbacks are run by a person. Say which revision and why, and ask the user." \
      '{"block":["flask db downgrade"],"allow":["flask db history"]}'
    add_rule ask flask-db-upgrade "flask[[:space:]]+db[[:space:]]+upgrade" \
      "Applying a migration changes the database. Confirm the migration was reviewed." '{"ask":["flask db upgrade"]}'
  fi
  if [ -f "$(in_unit "$d" manage.py)" ]; then
    add_rule block django-flush "manage\\.py[[:space:]]+(flush|sqlflush|reset_db)" \
      "This deletes all data in the database. Ask the user." \
      '{"block":["python manage.py flush --no-input"],"allow":["python manage.py makemigrations"]}'
    add_rule ask django-migrate "manage\\.py[[:space:]]+migrate([[:space:]]|$)" \
      "Applying migrations changes the database. Confirm the migration was reviewed." '{"ask":["python manage.py migrate"]}'
  fi
}

# ---------- Node / TypeScript ----------
detect_node() {
  local d="$1" pj exts deps x="" lock tool="" fmt="" tm="[]" names
  pj=$(in_unit "$d" package.json)
  exts=$(present_exts "$d" ts tsx js jsx mjs cjs vue svelte)
  deps=$(jq -r '((.dependencies // {}) + (.devDependencies // {})) | keys[]' "$pj" 2>/dev/null)
  dep() { printf '%s\n' "$deps" | grep -qx "$1"; }
  cfgf() { local f; for f in "$@"; do ls $(in_unit "$d" "$f") >/dev/null 2>&1 && return 0; ls $f >/dev/null 2>&1 && return 0; done; return 1; }
  for lock in "$(in_unit "$d" pnpm-lock.yaml)" pnpm-lock.yaml; do [ -f "$lock" ] && x="pnpm exec" && break; done
  [ -n "$x" ] || for lock in "$(in_unit "$d" yarn.lock)" yarn.lock; do [ -f "$lock" ] && x="yarn" && break; done
  [ -n "$x" ] || for lock in "$(in_unit "$d" bun.lockb)" "$(in_unit "$d" bun.lock)" bun.lockb bun.lock; do [ -f "$lock" ] && x="bunx" && break; done
  [ -n "$x" ] || x="npx --no-install"
  container_for "$d"
  local L=() V=()
  if [ -n "$exts" ]; then
    if dep @biomejs/biome || cfgf biome.json biome.jsonc; then
      tool="$x biome --version"; L+=("$x biome check --write {files}"); V+=("$x biome check {files}")
    else
      if dep eslint || cfgf 'eslint.config.*' '.eslintrc*'; then
        tool="$x eslint --version"; L+=("$x eslint --quiet --fix {files}"); V+=("$x eslint --quiet {files}")
      fi
      if dep prettier || cfgf '.prettierrc*' 'prettier.config.*'; then
        fmt="$x prettier --write --ignore-unknown {files}"; V+=("$x prettier --check --ignore-unknown {files}")
        [ -n "$tool" ] || tool="$x prettier --version"
      fi
    fi
    if dep vue-tsc; then V+=("$x vue-tsc --noEmit"); [ -n "$tool" ] || tool="$x vue-tsc --version"
    elif dep svelte-check; then V+=("$x svelte-check")
    elif dep typescript && [ -f "$(in_unit "$d" tsconfig.json)" ]; then V+=("$x tsc --noEmit"); [ -n "$tool" ] || tool="$x tsc --version"
    fi
    if dep vitest; then V+=("$x vitest related --run --passWithNoTests {files}")
    elif dep jest; then V+=("$x jest --findRelatedTests --passWithNoTests {files}")
    else note "$(label node "$d"): no vitest or jest found; the Stop gate runs no tests for it (vitest/jest find related tests by themselves, other runners need a command)."; fi
    [ "${#L[@]}" -gt 0 ] || note "$(label node "$d"): no ESLint or Biome found; no lint feedback after edits."
    [ -n "$tool" ] || tool="node --version"
    add_check "$(label node "$d")" "$d" "$(match_re "$d" "$exts")" "$CONTAINER" "$WORKDIR" "$tool" "$fmt" \
      "$(arr ${L[@]+"${L[@]}"})" "$(arr ${V[@]+"${V[@]}"})" "$tm"
    [ -n "$CONTAINER" ] && note "$(label node "$d"): runs in container $CONTAINER at $WORKDIR. Check that node_modules exist inside it."
  fi
  # Scripts that deploy, release or publish.
  names=$(jq -r '.scripts // {} | to_entries[]
    | select((.key | test("(^|[:_-])(deploy|release|publish)([:_-]|$)"))
          or (.value | test("(vercel|netlify|firebase|serverless|\\bsls\\b|\\bcdk\\b|wrangler|flyctl|\\bfly\\b|gh-pages|semantic-release|changeset publish|npm publish|docker push|kubectl|helm |terraform apply|aws s3|\\bscp\\b|\\brsync\\b)")))
    | .key' "$pj" 2>/dev/null)
  if [ -n "$names" ]; then
    local alt first
    alt=$(printf '%s\n' "$names" | while IFS= read -r n; do esc "$n"; echo; done | paste -sd'|' -)
    first=$(printf '%s\n' "$names" | head -1)
    add_rule block "deploy-scripts$( [ "$d" = . ] || echo "-$(echo "$d" | tr '/' '-')")" \
      "${W}(npm|pnpm|yarn|bun)([[:space:]]+run)?[[:space:]]+($alt)([[:space:]]|$)" \
      "This package script deploys, releases or publishes. That runs from CI or by a person. Build and test locally instead." \
      "$(jq -nc --arg c "npm run $first" '{block:[$c], allow:["npm run build"]}')"
  fi
  NODE_SEEN=1
}

# ---------- Go, Rust, PHP, Ruby, JVM, .NET ----------
detect_go() {
  local d="$1"; present_exts "$d" go | grep -q . || return 0
  container_for "$d"
  local pk='$(for f in {files}; do dirname "$f"; done | sort -u | sed "s|^|./|")'
  local V=("test -z \"\$(gofmt -l {files})\"" "go vet $pk")
  [ -n "$(ls "$(in_unit "$d" .golangci.yml)" "$(in_unit "$d" .golangci.yaml)" 2>/dev/null)" ] && V+=("golangci-lint run $pk")
  V+=("go test $pk")
  add_check "$(label go "$d")" "$d" "$(match_re "$d" go)" "$CONTAINER" "$WORKDIR" "go version" "gofmt -w {files}" \
    "$(arr "go vet $pk")" "$(arr "${V[@]}")" "[]"
}
detect_rust() {
  local d="$1"; present_exts "$d" rs | grep -q . || return 0
  container_for "$d"
  add_check "$(label rust "$d")" "$d" "$(match_re "$d" rs)" "$CONTAINER" "$WORKDIR" "cargo --version" "cargo fmt" \
    "$(arr "cargo clippy -q")" "$(arr "cargo fmt --check" "cargo clippy -q -- -D warnings" "cargo test -q")" "[]"
}
detect_php() {
  local d="$1" deps fmt="" tm
  present_exts "$d" php | grep -q . || return 0
  deps=$(jq -r '((.require // {}) + (."require-dev" // {})) | keys[]' "$(in_unit "$d" composer.json)" 2>/dev/null)
  dep() { printf '%s\n' "$deps" | grep -qx "$1"; }
  container_for "$d"
  local L=() V=()
  if dep laravel/pint; then fmt="vendor/bin/pint {files}"; V+=("vendor/bin/pint --test {files}")
  elif dep friendsofphp/php-cs-fixer; then fmt="vendor/bin/php-cs-fixer fix -q {files}"; V+=("vendor/bin/php-cs-fixer fix --dry-run {files}"); fi
  if dep phpstan/phpstan || dep larastan/larastan || dep nunomaduro/larastan; then
    L+=("vendor/bin/phpstan analyse --no-progress {files}"); V+=("vendor/bin/phpstan analyse --no-progress {files}")
  elif dep squizlabs/php_codesniffer; then L+=("vendor/bin/phpcs {files}"); V+=("vendor/bin/phpcs {files}")
  else note "$(label php "$d"): no PHPStan or PHP_CodeSniffer found; no lint feedback after edits."; fi
  if dep pestphp/pest; then V+=("vendor/bin/pest {tests}")
  elif dep phpunit/phpunit; then V+=('for t in {tests}; do vendor/bin/phpunit "$t" || exit 1; done'); fi
  tm=$(jq -nc '[{from:"^(?<t>tests/.+Test\\.php)$", to:"{t}"},
    {from:"^app/(?<p>(.+/)?)(?<c>[^/]+)\\.php$", to:"tests/Unit/{p}{c}Test.php"},
    {from:"^app/(?<p>(.+/)?)(?<c>[^/]+)\\.php$", to:"tests/Feature/{p}{c}Test.php"},
    {from:"^src/(?<p>(.+/)?)(?<c>[^/]+)\\.php$", to:"tests/{p}{c}Test.php"}]')
  add_check "$(label php "$d")" "$d" "$(match_re "$d" php)" "$CONTAINER" "$WORKDIR" "php --version" "$fmt" \
    "$(arr ${L[@]+"${L[@]}"})" "$(arr ${V[@]+"${V[@]}"})" "$tm"
  note "$(label php "$d"): test_map guesses tests/Unit|Feature/<path>/<Class>Test.php. Check it."
  if [ -f "$(in_unit "$d" artisan)" ]; then
    add_rule block laravel-destructive "artisan[[:space:]]+(migrate:(fresh|reset|rollback|refresh)|db:wipe)" \
      "This drops or rolls back database tables. Ask the user." \
      '{"block":["php artisan migrate:fresh --seed"],"allow":["php artisan migrate:status"]}'
    add_rule ask laravel-migrate "artisan[[:space:]]+migrate([[:space:]]|$)" \
      "Applying migrations changes the database. Confirm the migration was reviewed." '{"ask":["php artisan migrate"]}'
  fi
}
detect_ruby() {
  local d="$1" deps tm="[]"
  present_exts "$d" rb | grep -q . || return 0
  deps=$(tr 'A-Z' 'a-z' < "$(in_unit "$d" Gemfile)")
  dep() { printf '%s' "$deps" | grep -Eq "gem[[:space:]]+['\"]$1['\"]"; }
  container_for "$d"
  local L=() V=()
  if dep rubocop || dep rubocop-rails; then L+=("bundle exec rubocop -a {files}"); V+=("bundle exec rubocop {files}")
  elif dep standard; then L+=("bundle exec standardrb --fix {files}"); V+=("bundle exec standardrb {files}")
  else note "$(label ruby "$d"): no RuboCop or Standard found; no lint feedback after edits."; fi
  if dep rspec-rails || dep rspec; then
    V+=("bundle exec rspec {tests}")
    tm=$(jq -nc '[{from:"^(?<t>spec/.+_spec\\.rb)$", to:"{t}"},
      {from:"^(app|lib)/(?<p>(.+/)?)(?<c>[^/]+)\\.rb$", to:"spec/{p}{c}_spec.rb"}]')
  elif [ -d "$(in_unit "$d" test)" ]; then
    V+=("bin/rails test {tests}")
    tm=$(jq -nc '[{from:"^(?<t>test/.+_test\\.rb)$", to:"{t}"},
      {from:"^app/(?<p>(.+/)?)(?<c>[^/]+)\\.rb$", to:"test/{p}{c}_test.rb"}]')
  fi
  add_check "$(label ruby "$d")" "$d" "$(match_re "$d" rb)" "$CONTAINER" "$WORKDIR" "bundle --version" "" \
    "$(arr ${L[@]+"${L[@]}"})" "$(arr ${V[@]+"${V[@]}"})" "$tm"
  if [ -f "$(in_unit "$d" bin/rails)" ] || dep rails; then
    add_rule block rails-destructive "(rails|rake)[[:space:]]+db:(drop|reset|rollback|purge|schema:load)" \
      "This drops or rolls back database data. Ask the user." \
      '{"block":["bin/rails db:drop"],"allow":["bin/rails db:migrate:status"]}'
    add_rule ask rails-migrate "(rails|rake)[[:space:]]+db:migrate([[:space:]]|$)" \
      "Applying migrations changes the database. Confirm the migration was reviewed." '{"ask":["bin/rails db:migrate"]}'
  fi
}
detect_jvm() {
  local d="$1" exts build
  exts=$(present_exts "$d" java kt); [ -n "$exts" ] || return 0
  container_for "$d"
  if [ -f "$(in_unit "$d" gradlew)" ]; then build="./gradlew -q check"
  elif ls "$(in_unit "$d" build.gradle)"* >/dev/null 2>&1; then build="gradle -q check"
  elif [ -f "$(in_unit "$d" mvnw)" ]; then build="./mvnw -q test"
  else build="mvn -q test"; fi
  add_check "$(label jvm "$d")" "$d" "$(match_re "$d" "$exts")" "$CONTAINER" "$WORKDIR" "java -version" "" \
    "[]" "$(arr "$build")" "[]"
  note "$(label jvm "$d"): only build + tests at the Stop gate; no fast per-edit lint was configured (Spotless or Checkstyle could be added as 'lint')."
}
detect_dotnet() {
  local d="$1" exts
  exts=$(present_exts "$d" cs fs); [ -n "$exts" ] || return 0
  container_for "$d"
  add_check "$(label dotnet "$d")" "$d" "$(match_re "$d" "$exts")" "$CONTAINER" "$WORKDIR" "dotnet --version" \
    "dotnet format --include {files}" "[]" "$(arr "dotnet build --nologo -v q" "dotnet test --nologo -v q")" "[]"
}

NODE_SEEN=0
while IFS=$'\t' read -r kind dir; do
  [ -n "$kind" ] || continue
  case "$kind" in
    python) detect_python "$dir" ;; node) detect_node "$dir" ;; go) detect_go "$dir" ;; rust) detect_rust "$dir" ;;
    php) detect_php "$dir" ;; ruby) detect_ruby "$dir" ;; jvm) detect_jvm "$dir" ;; dotnet) detect_dotnet "$dir" ;;
  esac
done <<EOF
$UNITS
EOF
[ -n "$CHECKS" ] || note "No supported stack was found (Python, Node/TypeScript, Go, Rust, PHP, Ruby, JVM, .NET). Add checks by hand: without them there is no lint feedback and the Stop gate passes everything."

# ---------- Repository-wide guard rules ----------
if [ "$NODE_SEEN" = 1 ]; then
  add_rule block package-publish "${W}(npm|pnpm|yarn|bun)[[:space:]]+publish" \
    "Publishing a package is done by a person through the release process." \
    '{"block":["npm publish --access public"],"allow":["npm pack --dry-run"]}'
fi
if has_file '(^|/)(prisma/schema\.prisma|schema\.prisma)$'; then
  add_rule block prisma-reset "prisma[[:space:]]+(migrate[[:space:]]+reset|db[[:space:]]+push.*--force-reset)" \
    "This drops the database. Ask the user." '{"block":["npx prisma migrate reset"],"allow":["npx prisma generate"]}'
  add_rule ask prisma-migrate "prisma[[:space:]]+(migrate[[:space:]]+deploy|db[[:space:]]+push)" \
    "Applying a migration changes the database. Confirm the migration was reviewed." '{"ask":["npx prisma migrate deploy"]}'
fi
if has_file '(^|/)(Dockerfile|[^/]*\.Dockerfile)$'; then
  add_rule block docker-push "${W}docker[[:space:]]+(push|buildx[[:space:]]+build.*--push)" \
    "Pushing images is done by CI or a person. Build locally instead." \
    '{"block":["docker push registry.example.com/app:latest"],"allow":["docker build -t app ."]}'
fi
if has_file '\.tf$'; then
  add_rule block terraform-apply "${W}terraform[[:space:]]+(apply|destroy|import|state[[:space:]]+(rm|mv|push))" \
    "Infrastructure changes are applied by a person or by CI. Run 'terraform plan' and show the result." \
    '{"block":["terraform apply -auto-approve"],"allow":["terraform plan"]}'
fi
if has_file '(^|/)Chart\.yaml$'; then
  add_rule block helm-release "${W}helm[[:space:]]+(install|upgrade|uninstall|delete|rollback)" \
    "Cluster releases are done by a person or by CI. Use 'helm template' to check the chart." \
    '{"block":["helm upgrade --install app ./chart"],"allow":["helm template ./chart"]}'
fi
if has_file '(^|/)(k8s|kubernetes|manifests|kustomize)/|(^|/)kustomization\.ya?ml$'; then
  add_rule block kubectl-change "${W}kubectl[[:space:]]+(apply|delete|create|replace|patch|scale|rollout|drain|edit)" \
    "Changing a cluster is done by a person or by CI. Read-only kubectl (get, describe, logs) is fine." \
    '{"block":["kubectl apply -f k8s/"],"allow":["kubectl get pods"]}'
fi
deploy_cli() {  # <file regex> <id> <regex> <example> <allow>
  has_file "$1" || return 0
  add_rule block "$2" "$3" "Deploys run from CI or by a person. Build and test locally instead." \
    "$(jq -nc --arg b "$4" --arg a "$5" '{block:[$b], allow:[$a]}')"
}
deploy_cli '(^|/)vercel\.json$'           vercel-deploy   "${W}vercel([[:space:]].*)?(deploy|--prod)" "npx vercel deploy --prod" "npx vercel dev"
deploy_cli '(^|/)netlify\.toml$'          netlify-deploy  "${W}netlify[[:space:]]+deploy" "npx netlify deploy --prod" "npx netlify dev"
deploy_cli '(^|/)firebase\.json$'         firebase-deploy "${W}firebase[[:space:]]+deploy" "npx firebase deploy" "npx firebase emulators:start"
deploy_cli '(^|/)serverless\.ya?ml$'      sls-deploy      "${W}(serverless|sls)[[:space:]]+(deploy|remove)" "npx serverless deploy" "npx serverless package"
deploy_cli '(^|/)cdk\.json$'              cdk-deploy      "${W}cdk[[:space:]]+(deploy|destroy)" "npx cdk deploy" "npx cdk synth"
deploy_cli '(^|/)wrangler\.(toml|jsonc?)$' wrangler-deploy "${W}wrangler[[:space:]]+(deploy|publish)" "npx wrangler deploy" "npx wrangler dev"
deploy_cli '(^|/)fly\.toml$'              fly-deploy      "${W}(fly|flyctl)[[:space:]]+deploy" "fly deploy" "fly status"
deploy_cli '(^|/)(app\.ya?ml|cloudbuild\.ya?ml)$' gcloud-deploy "${W}gcloud[[:space:]]+(app|run|functions)[[:space:]]+deploy" "gcloud run deploy api" "gcloud run services list"
note "Guard rules cover what could be detected (migrations, deploy CLIs, package scripts, publishing, infrastructure). Add rules for other commands that change shared systems: data scripts, cloud CLIs, chat or e-mail notifications."

# ---------- Files the agent must not change ----------
HARNESS_EXTRA="$HARNESS_EXTRA$(printf '%s\n' "$FILES" | grep -E '(^|/)(ruff\.toml|\.ruff\.toml|\.flake8|mypy\.ini|\.mypy\.ini|\.pylintrc|pylintrc|pyrightconfig\.json|eslint\.config\.[cm]?[jt]s|\.eslintrc(\.[a-z]+)?|biome\.jsonc?|\.prettierrc(\.[a-z]+)?|prettier\.config\.[cm]?js|tsconfig\.json|\.golangci\.ya?ml|phpstan\.neon(\.dist)?|pint\.json|\.php-cs-fixer(\.dist)?\.php|phpcs\.xml(\.dist)?|\.rubocop\.yml|\.standard\.yml|rustfmt\.toml|\.rustfmt\.toml|clippy\.toml)$')$NL"
for p in .gitlab-ci.yml .gitlab/ .circleci/ Jenkinsfile bitbucket-pipelines.yml azure-pipelines.yml; do
  if [ -e "$p" ]; then HARNESS_EXTRA="$HARNESS_EXTRA$p$NL"; fi
done
PYPROJECTS=$(printf '%s\n' "$FILES" | grep -E '(^|/)pyproject\.toml$')
if [ -n "$PYPROJECTS" ] && printf '%s\n' "$PYPROJECTS" | while IFS= read -r f; do cat "$f"; done | grep -Eq '^\[tool\.(ruff|mypy|pylint)'; then
  note "Lint settings live in pyproject.toml, which is not protected (it also lists dependencies). Moving them to ruff.toml / mypy.ini lets the harness protect them."
fi

# ---------- CI provider, base branch, name ----------
REMOTE=$(git remote get-url origin 2>/dev/null)
if [ -e .gitlab-ci.yml ] || printf '%s' "$REMOTE" | grep -qi gitlab; then CI=gitlab
elif [ -d .github ] || printf '%s' "$REMOTE" | grep -qi github; then CI=github
else CI=none; note "No CI provider detected (no .gitlab-ci.yml, .github/ or matching remote). No CI job was installed; the kit has templates for GitLab and GitHub in ci/."; fi
BASE=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)
if [ -z "$BASE" ]; then
  for c in origin/main origin/master origin/develop main master develop; do
    git rev-parse -q --verify "$c^{commit}" >/dev/null 2>&1 && BASE=$c && break
  done
fi
[ -n "$BASE" ] || { BASE=origin/main; note "Could not find the main branch; base_ref is origin/main. Change it if the default branch differs."; }
NAME=$(jq -r '.name // empty' package.json 2>/dev/null); [ -n "$NAME" ] || NAME=$(basename "$ROOT")
note "CLAUDE.md: fill in the map (what each folder is) and the project's own rules; the commands were filled in."

# ---------- Assemble ----------
jsonl() { printf '%s' "$1" | jq -sc '.'; }
lines() { printf '%s' "$1" | grep . | jq -Rsc 'split("\n") | map(select(length > 0))'; }
jq --arg name "$NAME" --arg base "$BASE" --arg ci "$CI" \
   --argjson checks "$(jsonl "$CHECKS")" --argjson block "$(jsonl "$BLOCK")" --argjson ask "$(jsonl "$ASK")" \
   --argjson extra "$(lines "$HARNESS_EXTRA")" --argjson notes "$(lines "$NOTES")" '
  def dedupe: reduce .[] as $x ([]; if any(.[]; . == $x) then . else . + [$x] end);
  .project = $name | .base_ref = $base | .ci = $ci
  | .checks = $checks
  | .guard.block = $block | .guard.ask = $ask
  | .protect.harness = ((.protect.harness | map(select(. != ".github/workflows/" or $ci == "github"))) + $extra | dedupe)
  | .setup_notes = $notes' "$KIT/template/.claude/harness/config.json"
