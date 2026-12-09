# Claude Code harness kit

**Make Claude Code follow your project's rules, not just read them.** One command detects your stack and
installs guard hooks, lint feedback, a test gate and read-only review agents, configured for that project.

```bash
claude plugin marketplace add GentleBreeze3/claude-code-harness-kit
claude plugin install harness-kit@harness-kit
# then, inside Claude Code in your project:
/harness-kit:harness-setup
```

> A community project for [Claude Code](https://code.claude.com/docs), not affiliated with or endorsed by
> Anthropic. MIT licensed.

## Why

A harness makes **tools enforce** the rules a coding agent should follow, instead of asking it to:

- Hooks block dangerous commands.
- Lint errors go straight back to the agent after every edit.
- A gate won't let it stop until the project's checks pass.
- A read-only critic decides whether the work is done.

This kit installs that harness into any project and **configures it for that project by itself**. It detects
the stack and writes the project's settings, so a team only reviews and commits the result.

## Quick start

Requirements: bash 3.2 or later (the macOS default is fine), `git`, `jq`, Claude Code. On Windows, use WSL or a
devcontainer.

### Option 1: Claude Code plugin (recommended)

Once per person:

```bash
claude plugin marketplace add GentleBreeze3/claude-code-harness-kit     # or any git URL ending in .git (GitLab, Bitbucket, ...)
claude plugin install harness-kit@harness-kit
```

(In a session, `/plugin install harness-kit --marketplace GentleBreeze3/claude-code-harness-kit` does both in one step.)
A private repository works with the person's own git login (credential helper or an SSH key without a
passphrase prompt). For a host other than github.com, use the full URL ending in `.git`.

Then, once per project, open Claude Code in the repository and type:

```
/harness-kit:harness-setup
```

Or ask in plain words: "set up the harness in this project". Claude runs the installer with detection, then
finishes what a script cannot decide:

- the test mapping,
- the project's own dangerous commands,
- CLAUDE.md,
- the CI job.

Then it verifies everything and reports. You review `git diff` and commit; the agent never commits.

Claude works on a draft, `harness.config.draft.json` at the repository root, and switches the hooks on
only at the end (`install.sh --activate`). There are two reasons:

- Claude Code asks before every edit under `.claude/`.
- The hooks would start protecting the half-finished config the moment they are wired in.

Activation self-tests the draft first, and refuses to continue if any rule's examples fail.

Updating the engine in projects is done by the kit's maintainer only. See [Updating projects](#updating-projects-maintainer-only).

### Option 2: from a terminal, without Claude

```bash
git clone https://github.com/GentleBreeze3/claude-code-harness-kit.git ~/.harness-kit   # once; `git -C ~/.harness-kit pull` to update
~/.harness-kit/install.sh /path/to/project --auto
```

Same detection and checks. The items in the "To review" list are left for you.

### Option 3: by hand

`install.sh <project> --config examples/<name>.json` installs with an example config to edit yourself.

### Making it available to everyone

- Host this folder as a git repository. It is the marketplace (`.claude-plugin/marketplace.json`) and the plugin
  (`.claude-plugin/plugin.json`) at once.
- To skip the per-person install step, a claude.ai admin can register the marketplace and enable the plugin
  for the whole organization in managed settings. Each person gets it at the start of their next session:

  ```json
  {
    "extraKnownMarketplaces": {
      "harness-kit": { "source": { "source": "github", "repo": "GentleBreeze3/claude-code-harness-kit" } }
    },
    "enabledPlugins": { "harness-kit@harness-kit": true }
  }
  ```

- Listing the plugin in a project's `.claude/settings.json` does not install it for teammates. Each person
  still runs the install command, unless managed settings are used.

**The plugin only installs.** The harness itself is written into each project and committed there, so it
also applies to teammates without the plugin and to CI.

## Updating projects (maintainer only)

Each project has its own committed copy of the engine, so improving the kit does not change projects that
were already set up. The plugin has no update command on purpose: only the maintainer updates projects.
This also means the agent can never replace its own guardrails.

```bash
git -C ~/.harness-kit pull                         # your clone of this repository
~/.harness-kit/install.sh /path/to/project --update
```

`--update` touches only these:

- It replaces the engine: hooks, critics, commands and `scripts/harness/`.
- It adds new config keys with their defaults, keeping the project's values.
- It adds new hooks and permissions to `settings.json`, removing nothing.

CLAUDE.md and the CI files are left alone. Review the diff and commit it in that project, for example as a
merge request.

Every install and update writes the kit version to `.claude/harness/kit-version`. `scripts/harness/doctor.sh`
prints it, so you can tell which projects run an older engine. Bump `version` in `.claude-plugin/plugin.json`
and `marketplace.json` when you release a change.

## What setup detects

`lib/detect.sh` looks at every folder up to three levels deep that holds a manifest. It configures only the
tools the project already uses; it never adds a tool. Anything it cannot decide becomes a note in
`config.json` (`setup_notes`), which the installer prints and the setup skill works through.

| Stack (manifest) | Detected tools |
| --- | --- |
| Python (`pyproject.toml`, `requirements.txt`, `setup.py`, `Pipfile`) | runner `uv run` / `poetry run` / `pipenv run` / `.venv` / `python3 -m`; ruff, flake8 or pylint (else a syntax check); ruff format or black; mypy, pyright; pytest or unittest; test map from where `test_*.py` files live |
| Node / TypeScript (`package.json`) | `pnpm exec` / `yarn` / `bunx` / `npx --no-install`; ESLint or Biome; Prettier; vue-tsc, svelte-check or tsc; Vitest or Jest (related tests) |
| Go (`go.mod`) | gofmt, go vet, golangci-lint (if configured), go test for the changed packages |
| Rust (`Cargo.toml`, workspaces) | cargo fmt, clippy, cargo test |
| PHP (`composer.json`) | Pint or PHP-CS-Fixer; PHPStan/Larastan or PHP_CodeSniffer; Pest or PHPUnit; Laravel test map |
| Ruby (`Gemfile`) | RuboCop or Standard; RSpec or Rails tests; Rails test map |
| JVM (`pom.xml`, `build.gradle`) | build + tests (wrapper if present) |
| .NET (`*.csproj`) | dotnet format, build, test |

The detector also handles these:

| Area | What it does |
| --- | --- |
| Containers | If a compose file bind-mounts a folder, that part's checks run in the service's container (`docker compose config`; no containers are started). |
| Monorepos | Each part gets its own check. A parent folder's check skips the nested parts. |
| Guard rules | Detects migrations (Alembic, Flask-Migrate, Django, Laravel, Rails, Prisma), deploy CLIs (Vercel, Netlify, Firebase, Serverless, CDK, Wrangler, Fly, gcloud), package scripts that deploy, release or publish, `npm publish`, `docker push`, Terraform, Helm and kubectl. Each rule ships with examples that become self-tests. |
| Protected files | Lint and type-check configs found in the repository, plus the CI files. |
| CI | GitLab (`.gitlab/harness.gitlab-ci.yml`, plus an `include` line to add) or GitHub (`.github/workflows/harness.yml`). |
| Base branch | Taken from `origin/HEAD`. |

## What gets installed

```
Engine (same everywhere; replaced on update)      Adapter (this project; never overwritten)
.claude/hooks/        guards, lint feedback, gate  .claude/harness/config.json   checks, guard rules, protected paths
.claude/agents/       read-only critics            CLAUDE.md                     map, commands, rules
.claude/commands/     plan / review / loops        .claude/settings.json         merged: hooks + permissions added
scripts/harness/      verify, plan check, ratchet  CI job                        image / toolchain lines
```

| Point in the agent's cycle | What runs |
| --- | --- |
| Before a Bash command | `guard-bash.sh`: core rules + your `guard.block` / `guard.ask` rules + no writes to harness files through the shell. The core rules block commit and push (unless allowed in config), `reset --hard`, `clean -f`, `rm` of root or home, DROP/TRUNCATE, `.env` access, docker volume removal and `--no-verify`. |
| Before an Edit/Write | `protect-files.sh`: secrets, generated files (lockfiles), harness files |
| After an edit | `lint-feedback.sh`: each matching check's `format`, then `lint`. Errors go back to the agent, capped at 60 lines. |
| Agent wants to stop | `stop-gate.sh` runs `verify-changed.sh` on the session's edits. A failure means keep working, at most 3 times, then it hands back to you. |
| After compaction | `after-compact.sh` puts the harness rules and the unverified files back into context. |
| Review | `code-critic` / `plan-critic`: fresh context, Read/Grep/Glob only, JSON verdict with `needs_human` |
| Loops | `/plan-loop`, `/implement-loop`: done only when the checks pass AND the critic approves. They stop early on `needs_human` or when a round makes no progress. |
| Merge request | CI: hook self-tests, baseline ratchet, `verify-changed.sh` |
| Always | Every decision is logged to `.claude/logs/harness.jsonl`; `scripts/harness/report.sh` summarizes it. |

Existing files are respected:

- `config.json`, `CLAUDE.md` and CI files are never overwritten.
- An existing `CLAUDE.md` gets a `CLAUDE.harness.md` beside it to merge.
- An existing `settings.json` gets the harness hooks and permissions added, with nothing removed and a
  backup at `.claude/settings.json.bak`.
- Running `--auto` again on an adapted project writes `config.detected.json` for comparison.

## config.json reference

```jsonc
{
  "project": "my-app",
  "base_ref": "origin/main",              // what "changed files" are compared with
  "checks": [{
    "name": "python:api",
    "match": "^api/.*\\.py$",             // regex on repo-relative paths
    "dir": "api",                         // commands run here; {files} are relative to it
    "container": "", "workdir": "",       // set both to run inside `docker exec` (HARNESS_RUN=direct overrides)
    "tool_check": "uv run ruff --version",// if this fails, the check is reported as "cannot run", never as passed
    "format": "uv run ruff format {files}",
    "lint":   ["uv run ruff check --fix {files}"],              // after each edit (keep it fast)
    "verify": ["uv run ruff check {files}", "uv run pytest -q {tests}"],  // Stop gate, people, CI
    "test_map": [{ "from": "^src/(?<mod>[^/]+)\\.py$", "to": "tests/test_{mod}.py" }]
  }],
  "guard": {
    "allow_git_push": false,              // true lets the agent push and open/merge pull requests
    "allow_git_commit": false,            // true lets the agent commit, merge, rebase, pull
    "block": [{ "id": "deploy", "regex": "^npm[[:space:]]+run[[:space:]]+deploy",
                "message": "Deploys run from CI.", "scope": "sub",
                "examples": { "block": ["npm run deploy"], "allow": ["npm run build"] } }],
    "ask":   [{ "id": "migrate", "regex": "migrate", "message": "Confirm the migration.",
                "examples": { "ask": ["python manage.py migrate"] } }]
  },
  "protect": { "secrets": ["…globs"], "generated": ["…globs"], "harness": ["files", "folders/"] },
  "baselines": ["ruff.toml"],             // files whose harness-baseline:start/end block may only shrink
  "stop_gate": { "max_attempts": 3 }, "lint_feedback": { "max_lines": 60 },
  "plan": { "sections": ["…"] },
  "setup_notes": ["…"]                    // written by detection: what a person should still decide
}
```

- **Placeholders.**
  - `{files}`: the changed files that match, quoted.
  - `{tests}`: the tests found through `test_map`. Named regex groups become `{name}` in `to`, and a result
    must exist unless the rule says `"check_exists": false`.
  - A command with `{tests}` is skipped, with a note, when no test is found.
- **Guard regexes** are POSIX ERE.
  - With `scope: "sub"` (the default), they match each part of a command, after `docker exec` and `sh -c`
    are unwrapped.
  - With `scope: "command"`, they match the whole command.
  - Each rule's `examples` become self-tests automatically.
- **Harness entries.** An entry like `a/b/file` also catches `/container/path/a/b/file`, and `file` after
  `cd a/b`. Entries ending in `/` cover a whole folder.

## Adopting it, in order of value

1. **Setup** (above) gives you lint feedback, the Stop gate, guards and critics on day one.
2. **Turn the rule people break most into a lint rule.** Use something like a ruff banned-api, an ESLint
   selector, or a small checker script.
   - Add it to `lint`/`verify`.
   - List today's violations between `harness-baseline:start`/`end` markers.
   - Add the file to `baselines`, so the list can only shrink.
3. **After a week, run `scripts/harness/report.sh`.** Loosen guards that only produce false positives, and
   promote rules that keep getting broken.

## What cannot be generic

- Which project rules matter and how to check them (layer rules, framework conventions). The kit runs any
  command; writing the checker is per project.
- Test mapping for unusual layouts. Detection guesses, and the setup skill checks the guess against real
  files.
- The CI image and toolchain install.
- Commands that change shared systems but leave no trace in the repository (data scripts, cloud consoles).

## Limits

- **The Bash guard is a net for accidents and shortcuts, not a security boundary.** A script file that
  writes, or a path built at runtime, gets past it. For a hard limit, also enable Claude Code's sandbox
  (`sandbox.filesystem.denyWrite` for the harness paths).
- **Known false positive, by design.** A command that names a harness file and also writes anywhere
  (`git log -- ruff.toml && rm tmp.txt`) is blocked; the message says to split it.
- **The loops are prompt-driven:** the model counts rounds. A driver script using headless `claude -p` would
  make that deterministic.

## Developing the kit

```bash
tests/run-kit-tests.sh       # sample repos per stack: detection, install, update, guard rules, end-to-end verify
claude plugin validate .     # plugin + marketplace manifests
```

Each installed project also has `.claude/hooks/tests/run-hook-tests.sh`. It generates its cases from the
project's config, and its CI job runs it.

Layout:

```
.claude-plugin/   plugin.json, marketplace.json      skills/   setup and update skills (plugin)
install.sh        install / --auto / --update        lib/      detect.sh
template/         the engine copied into projects    ci/       GitLab and GitHub jobs
examples/         hand-written configs for reference tests/    kit self-test
```

## What was verified (2026-12-09, macOS, bash 3.2, jq 1.7, Claude Code 2.1.329)

- **`tests/run-kit-tests.sh`: 112 passed, 0 failed.** For every sample repo it checks the detected config, the
  installed files, the guard decisions for the detected rules, and that the hook self-tests pass. The sample
  repos:
  - Python (uv/ruff/mypy/pytest/Alembic)
  - plain Python (no linter, unittest)
  - Vue (pnpm/ESLint/Prettier/vue-tsc/Vitest, deploy scripts, GitLab)
  - a monorepo with compose containers, an existing `settings.json` and an existing `CLAUDE.md`
  - Go, a Rust workspace, Laravel, Rails, Gradle, and a repo with no code

  The suite also covers:
  - a real failing-then-passing `verify-changed.sh` run;
  - re-running setup on an adapted project, and `--update`;
  - staging and activation, including refusing a draft whose rule examples fail;
  - the plugin and marketplace manifests (`claude plugin validate`);
  - that no project names appear in the kit.
- **Live run of `/harness-kit:harness-setup`** (headless `claude -p --plugin-dir`) on a sample service whose
  risks were only described in its README and Makefile: a production deploy and a script that wipes a shared
  database. Without help, Claude:
  - added block rules for both, plus an ask rule;
  - checked the test mapping against the real test;
  - filled in CLAUDE.md;
  - wired the GitLab include using the existing job's image;
  - activated the hooks.

  The doctor and 201 self-tests pass. The guard blocks `make deploy`, the database reset and `git commit`,
  allows `make test`, and protects the config.
- **Two earlier live runs found problems that are now fixed and tested.** A guard loop on commands that
  redirect to a file and also name a harness path. And the setup editing `.claude/` while the hooks were
  already live, which the draft-then-activate flow replaced.

Not verified yet:
- an interactive session, including installing the plugin from a GitLab marketplace;
- a real container run;
- the CI jobs in a real GitLab or GitHub pipeline;
- Linux.

## License

[MIT](LICENSE)
