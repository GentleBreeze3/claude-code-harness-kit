## Harness reminder (restored after the conversation was summarised)

- Blocked commands and files explain why and what to do instead. Do not work around a block; tell the user.
- After each edit, lint errors come back automatically. Fix the code; never add disable comments or baseline entries.
- When you finish, the Stop gate runs `scripts/harness/verify-changed.sh`. If it fails, you are not done.
- Harness files (hooks, settings, `.claude/harness/`, `.claude/commands/`, `.claude/agents/`, `.claude/skills/`, lint rules,
  baselines, CI) are changed by humans only, through any tool.
- Changes to `CLAUDE.md` and `.claude/rules/` need the user's OK: Claude Code asks them before the change is made.
- In a loop (`/implement-loop`, `/plan-loop`), read the round number and the last verdict from the files in
  `docs/reviews/`, not from memory.
