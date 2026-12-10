<p align="center">
  <img src="assets/banner.svg" alt="Claude Code harness kit: make Claude Code follow your project's rules, not just read them" width="100%">
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-3fb950"></a>
  <img alt="Claude Code plugin" src="https://img.shields.io/badge/Claude%20Code-plugin-d97757">
  <img alt="Stacks: Python, Node, Go, Rust, PHP, Ruby, JVM, .NET" src="https://img.shields.io/badge/stacks-Python%20%C2%B7%20Node%20%C2%B7%20Go%20%C2%B7%20Rust%20%C2%B7%20PHP%20%C2%B7%20Ruby%20%C2%B7%20JVM%20%C2%B7%20.NET-1f6feb">
  <img alt="bash 3.2+" src="https://img.shields.io/badge/bash-3.2%2B-4EAA25?logo=gnubash&logoColor=white">
</p>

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

## See it in action

<p align="center">
  <img src="assets/demo.svg" alt="Demo: after an edit, a lint error is sent back to Claude; when it says it is done, the verification gate fails on a test and sends it back; when it tries git push, the push is blocked; it ends by proposing a commit for you to make." width="100%">
</p>

The agent makes the usual mistakes. The harness catches each one and says what to do instead:

1. a lint error after an edit;
2. "done" while a test fails;
3. a `git push`.

The agent ends with a change that passes the project's checks, and you make the commit.

## Why

Rules written in `CLAUDE.md` are requests. A coding agent will mostly follow them, until it doesn't:

- it pushes to the wrong branch;
- it runs a migration on a shared database;
- it says "done" while the tests fail;
- it silences a lint error instead of fixing it.

A **harness** turns those rules into checks that run every time, whatever the model decides. Setting one up
by hand takes a lot of work: every project needs its own lint commands, test mapping and list of dangerous
commands. This kit does it for you. It reads the project, configures the harness for it, and leaves you a
diff to review.

## What it does

```mermaid
flowchart LR
    you([🧑‍💻 Your request]) --> agent{{🤖 Claude Code}}
    agent --> guard[🛡️ Guard<br/>every command]
    guard --> lint[🧹 Lint feedback<br/>every edit]
    lint --> gate[🚦 Stop gate<br/>checks + related tests]
    gate --> review[🔍 Read-only<br/>reviewer]
    review --> done([✅ Ready for your review])
    guard -. "⛔ blocked + what to do instead" .-> agent
    lint -. errors to fix .-> agent
    gate -. failed checks .-> agent
    review -. changes needed .-> agent
```

| When | What happens |
| --- | --- |
| Before every shell command | Dangerous commands are blocked with a message saying what to do instead: `git push`/`commit`, `reset --hard`, recursive `rm` outside the project, `DROP TABLE`, reading `.env` (templates like `.env.example` are fine), removing docker volumes, `--no-verify`. Commands hidden inside `bash -c`, `eval`, `$( )` or `xargs` are checked too. The project's own deploy, migration and publish commands are detected and blocked or confirmed. |
| Before every file edit | Secrets, lockfiles and the harness's own files (hooks, settings, config, commands, agents, skills) are protected, so the agent can't switch off its rules. Changes to `CLAUDE.md` and `.claude/rules/` need your OK: Claude Code asks you first. |
| After every edit | The project's formatter and linter run, and errors go straight back to the agent to fix. |
| When the agent wants to stop | The project's checks and the related tests run on everything that changed during the session, including changes made through the shell or by scripts. If they fail, the agent keeps working, for up to 3 attempts before it hands back to you. |
| Code review | A read-only reviewer in a fresh context checks the change against the plan and returns a verdict. `/plan-loop` and `/implement-loop` repeat until the checks pass and the reviewer approves. |

Every decision is logged, and `scripts/harness/report.sh` shows which rules fire, so you can tune them.

## Quick start

**Requirements:** Claude Code, `git`, `jq`, and bash 3.2 or later (the macOS default works). On Windows, use
WSL.

1. Install the plugin, once:

   ```bash
   claude plugin marketplace add GentleBreeze3/claude-code-harness-kit
   claude plugin install harness-kit@harness-kit
   ```

2. Open Claude Code in your project and run `/harness-kit:harness-setup`, or just say "set up the harness in
   this project". Claude does the following:
   - detects the stack and writes the config;
   - reads your README, Makefile, scripts and CI to find what a script can't, like deploy commands and
     the test layout;
   - fills in `CLAUDE.md`;
   - self-tests everything, then switches the hooks on.

3. Review the changes with `git diff`, and commit them yourself. The agent never commits. The harness is now
   part of the project, so it also protects teammates who don't have the plugin.

```mermaid
flowchart LR
    a[📦 Install plugin] --> b[🔎 Detect stack<br/>tools, tests, containers]
    b --> c[🤖 Claude reads README,<br/>Makefile, scripts, CI]
    c --> d[📝 Config +<br/>CLAUDE.md]
    d --> e[🧪 Self-test<br/>every rule]
    e --> f[🔒 Hooks on]
    f --> g[👀 You review<br/>and commit]
```

**Without Claude:**

```bash
git clone https://github.com/GentleBreeze3/claude-code-harness-kit.git ~/.harness-kit
~/.harness-kit/install.sh /path/to/your/project --auto
```

This runs the same detection and checks, and prints a short list of things for you to review.

## Supported stacks

Setup uses only the tools your project already has; it never adds one.

| Stack | Detected |
| --- | --- |
| Python | uv, Poetry, Pipenv or venv; ruff, flake8 or pylint; black; mypy, pyright; pytest or unittest |
| Node / TypeScript | npm, pnpm, yarn or bun; ESLint or Biome; Prettier; tsc, vue-tsc or svelte-check; Vitest or Jest |
| Go | gofmt, go vet, golangci-lint, go test |
| Rust | cargo fmt, clippy, cargo test (including workspaces) |
| PHP | Pint or PHP-CS-Fixer; PHPStan/Larastan or PHP_CodeSniffer; Pest or PHPUnit |
| Ruby | RuboCop or Standard; RSpec or Rails tests |
| Java / Kotlin, .NET | build and tests |

It also handles:
- **Monorepos:** each part gets its own checks.
- **Docker Compose:** checks run in the container that mounts the code.
- **Dangerous commands:**
  - migrations: Alembic, Django, Laravel, Rails, Prisma and others;
  - deploy CLIs: Vercel, Netlify, Firebase, Serverless, CDK, Fly, gcloud;
  - package scripts that deploy or publish;
  - Terraform, Helm, kubectl;
  - `docker push`.

## Configuration

Everything project-specific lives in `.claude/harness/config.json`. Setup writes it; edit it to change what
runs. To let Claude edit harness files for one session, start Claude Code with `CLAUDE_HARNESS_UNLOCK=1 claude`;
Claude can't turn this on by itself.

<details>
<summary><b>Show the config format</b></summary>

```jsonc
{
  "base_ref": "origin/main",              // what "changed files" are compared with
  "checks": [{
    "name": "python:api",
    "match": "^api/.*\\.py$",             // which files this check covers (regex)
    "dir": "api",                         // where its commands run
    "container": "", "workdir": "",       // run inside a docker container instead
    "format": "uv run ruff format {files}",
    "lint":   ["uv run ruff check --fix {files}"],                  // after each edit
    "verify": ["uv run ruff check {files}", "uv run pytest -q {tests}"],  // before the agent stops
    "test_map": [{ "from": "^src/(?<mod>[^/]+)\\.py$", "to": "tests/test_{mod}.py" }]
  }],
  "guard": {
    "allow_git_push": false, "allow_git_commit": false,
    "block": [{ "id": "deploy", "regex": "^npm[[:space:]]+run[[:space:]]+deploy",
                "message": "Deploys run from CI.",
                "examples": { "block": ["npm run deploy"], "allow": ["npm run build"] } }],
    "ask":   [{ "id": "migrate", "regex": "manage\\.py[[:space:]]+migrate", "message": "Confirm the migration.",
                "examples": { "ask": ["python manage.py migrate"] } }]
  },
  "protect": {
    "secrets": [".env", "*.pem"], "generated": ["package-lock.json"],
    "harness": ["ruff.toml"],                 // never changed by the agent
    "ask": ["CLAUDE.md", ".claude/rules/"]    // changed only after you approve; a bare file name matches in any folder
  }
}
```

</details>

- `{files}` is the changed files that match. `{tests}` is the tests found through `test_map`.
- Every guard rule's `examples` become self-tests. Run `.claude/hooks/tests/run-hook-tests.sh`, or
  `scripts/harness/doctor.sh` to check the whole setup.

**Tip:** once it's running, turn the project rule that gets broken most often into a lint rule. List
today's violations as a baseline, and add the file to `"baselines"`: `scripts/harness/check-baseline-shrinks.sh` then fails if
the list grows, so old code is grandfathered in but no new violations get through.

## Updating

**The plugin:** when a new version is released, run these, then restart Claude Code:

```bash
claude plugin marketplace update harness-kit       # fetch the latest version from GitHub
claude plugin update harness-kit@harness-kit       # update the installed plugin
```

**A project you already set up:** each project keeps its own copy of the harness, so a new version of the
kit doesn't change it by itself. To update one:

```bash
git -C ~/.harness-kit pull
~/.harness-kit/install.sh /path/to/your/project --update
```

This replaces the harness engine and keeps your config and `CLAUDE.md`. Review the diff and commit
it.

## Limits

- **The guards stop accidents, not a determined bypass.** A script that writes files can get past the shell
  guard. For a hard limit, also turn on Claude Code's
  [sandbox](https://code.claude.com/docs/en/sandboxing).
- **Detection covers common setups.** Unusual test layouts, and commands that only live in someone's
  head still need a person. Setup lists exactly what it couldn't decide.
- **The review loops are driven by prompts.** The model counts the rounds, so a long loop can drift.

## License

[MIT](LICENSE)
