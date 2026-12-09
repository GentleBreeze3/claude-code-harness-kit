---
description: Review a plan, first with the structure check, then with the read-only plan-critic subagent (fresh context). Saves the verdict in docs/reviews/.
---

You **coordinate** the review of the plan for task $ARGUMENTS (ID). You do not review it yourself.

1. If there is no ID, ask the user.
2. Structure check (fact 1):
   `scripts/harness/check-plan.sh docs/plans/plan_ID.md > docs/reviews/input_plan_checks_ID.txt 2>&1`
   If it fails, report its output and stop: the plan must be fixed before a critic reads it.
3. Start the `plan-critic` subagent with the Agent tool. Prompt: `Review the plan for task ID.` and nothing
   else. Do not pass your opinion, a summary, or hints.
4. Round R = 1 + the number of existing `docs/reviews/review_plan_ID.round-*.json` files. Save the JSON
   exactly as returned to `docs/reviews/review_plan_ID.round-R.json`, and render it as markdown in
   `docs/reviews/review_plan_ID.md`, adding nothing.
5. `scripts/harness/log-event.sh review-plan <verdict> "ID round R" "blocking=<n> needs_human=<true|false>"`
6. Tell the user the verdict and the blocking items. If the critic's output is not valid JSON, run it once
   more; if it fails again, say so. Never edit or soften findings; if you disagree, say so beside them.
