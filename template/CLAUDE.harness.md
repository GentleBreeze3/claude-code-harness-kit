<!-- Paste this into the project's root CLAUDE.md (install.sh creates CLAUDE.md from it if there is none).
     Fill in the CHANGE-ME parts. Keep the root CLAUDE.md short: a map, the commands, the rules.
     Put detailed, path-specific rules in .claude/rules/<topic>.md with "paths:" front matter. -->

# CHANGE-ME project name

CHANGE-ME: one sentence on what this repository is and how it runs locally.

## Map

- `CHANGE-ME/`: CHANGE-ME (rules: `.claude/rules/CHANGE-ME.md`)
- `docs/requirements/`, `docs/plans/`, `docs/reviews/`: per-task specs, plans and reviews (`*_<ID>.md`)

## Commands (from the repo root)

```bash
scripts/harness/verify-changed.sh      # lint + rules + typecheck + related tests for your changes
CHANGE-ME                              # run one test file
CHANGE-ME                              # lint / typecheck
```

## Workflow for a task

`/plan ID` → `/review-plan ID` → implement → `/review-code ID`, or the loops `/plan-loop ID` and `/implement-loop ID`.
Reviews are done by read-only critic subagents (`.claude/agents/`) in a fresh context.

<!-- harness:behaviour -->
## How this harness behaves (so its messages don't surprise you)

- Blocked commands and files explain why and what to do instead. Do not work around a block; tell the user.
- After each edit, lint errors come back automatically. Fix the code; never add disable comments or baseline entries.
- When you finish, the Stop gate runs `scripts/harness/verify-changed.sh`. If it fails, you are not done.
- Harness files (hooks, settings, `.claude/harness/`, `.claude/commands/`, `.claude/agents/`, `.claude/skills/`, lint rules,
  baselines, CI) are changed by humans only, through any tool.
- Changes to `CLAUDE.md` and `.claude/rules/` need the user's OK: Claude Code asks them before the change is made.
- You do not commit or push (nor merge, rebase, cherry-pick, revert, pull, `gh pr create/merge`). Leave changes uncommitted and propose a commit message; a human commits. (Unless `guard.allow_git_commit` / `allow_git_push` are true in `.claude/harness/config.json`.)

## Critical rules

Each rule names what enforces it. Move a rule from prose to a tool when it keeps being broken.

- CHANGE-ME rule. *(enforced by: CHANGE-ME lint rule / guard hook / review only)*
