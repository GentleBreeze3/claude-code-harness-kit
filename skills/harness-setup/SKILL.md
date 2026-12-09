---
name: harness-setup
description: Install and configure the Claude Code harness in the current project — guard hooks, lint feedback after each edit, a Stop gate that runs the project's checks, read-only critic subagents and plan/implement loops. Detects the stack, writes the project's config, then finishes what detection could not decide. Use when the user asks to set up, install or add the harness, guardrails or quality hooks to this project.
---

# Set up the harness in this project

The kit is at `${CLAUDE_PLUGIN_ROOT}`. Its installer detects the project's stack and writes a working
config; your job is to finish what a script cannot decide, verify it, and report. Work in the repository
root. Do not change application code.

## 1. Check before installing

Run these and read the output:

```bash
git rev-parse --show-toplevel
command -v jq
git status --short | head -20
test -f .claude/harness/config.json && echo "harness already installed"
```

- Not a git repository, or no `jq`: stop and tell the user what is missing (`jq`: `brew install jq` /
  `apt-get install jq`).
- Uncommitted changes: tell the user the install adds files next to their changes, and ask once whether
  to continue.
- Harness already installed: say so. Running setup again keeps their config and writes the fresh
  detection to `.claude/harness/config.detected.json` for comparison. Engine updates are done by the
  kit's maintainer, not by setup: never run `install.sh --update`.

## 2. Install with detection (staged)

```bash
bash "${CLAUDE_PLUGIN_ROOT}/install.sh" "$(git rev-parse --show-toplevel)" --auto --stage
```

It copies the engine, writes the detected config as a **draft at the repository root,
`harness.config.draft.json`**, fills in the CLAUDE.md commands, installs the CI job for GitLab or GitHub,
and runs the hook self-tests against the draft. Read its whole output, especially the `To review` list
(also in `setup_notes` in the draft).

Why a draft: Claude Code treats `.claude/` as sensitive and asks before every edit there, and it loads
hooks as soon as they appear in `.claude/settings.json`, after which the harness blocks edits to its own
files. So you finish the draft first; step 4 moves it into `.claude/harness/` and switches the hooks on.
Do not edit files under `.claude/` yourself.

## 3. Finish the configuration

Work through every setup note. Find answers in the repository (README, CONTRIBUTING, Makefile,
`package.json` scripts, compose files, `.devcontainer/`, CI files), not by guessing. Edit
`harness.config.draft.json`, and after each change run `jq empty harness.config.draft.json`.

1. **Checks that cannot run** (the doctor's `!` lines). Find how this project really runs its tools: a
   container (`"container"`, `"workdir"`), a runner (`uv run`, `poetry run`, `pnpm exec`, `bundle exec`),
   or a make target. Fix the commands. Do not install tools or change dependency files; if a tool is
   missing, report it.
2. **Test mapping** (`test_map`). Take three source files that have tests, see where their tests are,
   and make the rules map each one to its test. Named groups in `from` become `{name}` in `to`, paths
   relative to the check's `dir`. Runners that find related tests themselves (vitest, jest, go test)
   need no map.
3. **Guard rules** (`guard.block`, `guard.ask`). Look for commands that change shared systems: deploys,
   releases, migrations, seeding or wiping data, cloud CLIs, sending messages. Add a rule for each with a
   POSIX ERE `regex`, a `message` that says what to do instead, and `examples` (`block`/`ask` and
   `allow`): the examples become self-tests. Use `block` for irreversible actions and `ask` for ones a
   person may approve. Never set `allow_git_commit` or `allow_git_push` to true unless the user asks.
4. **Protected files** (`protect.harness`). Add the project's own rule files: custom lint configs and
   checker scripts. Lint baselines go in `baselines` too.
5. **CLAUDE.md** — keep it short: a one-line description, a map of the main folders (what each is
   for), the commands (already filled in), the "How this harness behaves" section unchanged, and the
   project's critical rules, each naming what enforces it (a lint rule, the guard, or "review only").
   Take the rules from the project's docs; don't invent any. If `CLAUDE.harness.md` was written because
   the project already had a CLAUDE.md, merge its sections into CLAUDE.md without dropping existing
   content, then delete `CLAUDE.harness.md`.
6. **CI.**
   - GitLab: add `include: [{ local: .gitlab/harness.gitlab-ci.yml }]` to `.gitlab-ci.yml`, and set the
     image and dependency install lines of `harness:verify` to match the project's other jobs.
   - GitHub: fill in the toolchain lines in `.github/workflows/harness.yml` the same way.
   - If unsure, leave the `CHANGE-ME` and report it.
7. **`base_ref`**: the branch merge requests target (usually `origin/main` or `origin/develop`).
8. Remove each note you resolved from `setup_notes`. Keep the ones only a person can decide.

Before moving on, test the draft. Both commands read it through `HARNESS_CONFIG`:

```bash
HARNESS_CONFIG=harness.config.draft.json .claude/hooks/tests/run-hook-tests.sh       # 0 failed: every rule's examples
HARNESS_CONFIG=harness.config.draft.json scripts/harness/verify-changed.sh <a source file>   # per check whose tools run
```

For `verify-changed.sh`, exit 0 or 1 shows the commands work, and exit 3 means they cannot run here.

If an edit is blocked by a hook, the harness was already active in this project. Stop and ask the user to
restart Claude Code with `CLAUDE_HARNESS_UNLOCK=1` and run the setup again.

## 4. Activate and verify

```bash
bash "${CLAUDE_PLUGIN_ROOT}/install.sh" "$(git rev-parse --show-toplevel)" --activate
```

Activation does three things:
1. Runs the self-tests against the draft. It refuses to continue if any fail.
2. Moves the draft to `.claude/harness/config.json`.
3. Merges the harness hooks and permissions into `.claude/settings.json`, keeping an existing file and
   backing it up to `.claude/settings.json.bak`.

It then runs the doctor: no `✗` lines are allowed. From here on the harness files are protected. Do not
edit them any more.

## 5. Report to the user

- A table of checks: files covered, what runs after each edit, and what the Stop gate runs.
- The guard rules added (blocked / ask), and the protected files.
- CI: installed and ready, or what is still `CHANGE-ME`.
- What needs a person: the remaining setup notes, missing tools.
- Next steps: review with `git status` and `git diff`, then commit. You never commit. Start a new Claude
  Code session so the hooks load.
