---
description: Review a task's implementation with the read-only code-critic subagent (fresh context, cannot edit). Saves the JSON verdict and a readable summary in docs/reviews/.
---

You **coordinate** the review of task $ARGUMENTS (ID). You do not review the code yourself: the
`code-critic` subagent does, in a fresh context, so it is not influenced by how the code was written.

1. If there is no ID, ask the user.
2. Prepare the critic's inputs (overwrite each time; use the project's base branch if it is not `main`):
   ```bash
   { git log --oneline main..HEAD; echo; git diff main...HEAD; git diff HEAD; echo; echo "Untracked files:"; git ls-files --others --exclude-standard; } > docs/reviews/input_code_ID.diff
   scripts/harness/verify-changed.sh > docs/reviews/input_checks_ID.txt 2>&1
   ```
3. Start the `code-critic` subagent with the Agent tool. Prompt: `Review task ID.` and nothing else.
4. Round R = 1 + the number of existing `docs/reviews/review_code_ID.round-*.json` files. Save the JSON
   exactly as returned to `docs/reviews/review_code_ID.round-R.json`, and render it as markdown in
   `docs/reviews/review_code_ID.md`, adding nothing.
5. `scripts/harness/log-event.sh review-code <verdict> "ID round R" "blocking=<n> needs_human=<true|false>"`
6. Tell the user the verdict and the blocking items. Do not fix anything. If the output is not valid JSON,
   run the critic once more; if it fails again, say so. Never edit or soften findings.
