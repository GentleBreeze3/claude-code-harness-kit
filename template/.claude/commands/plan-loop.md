---
description: Write a plan and keep improving it until the structure check passes AND the plan critic approves, at most 5 rounds
---

Write the plan for task $ARGUMENTS (ID) and keep improving it until the **facts** say it is ready:
`scripts/harness/check-plan.sh` passes and the independent plan critic approves.

## Each round R (R = 1, 2, …, at most 5)

Print `=== Plan loop round R ===`.

1. **Plan.** Round 1: run `/plan ID`. Round 2+: fix only the `blocking` items in
   `docs/reviews/review_plan_ID.round-<R-1>.json`.
2. **Review.** Run `/review-plan ID` (structure check, then the critic in a fresh context).
3. **Read the result from the files**: the last line of `docs/reviews/input_plan_checks_ID.txt` (ends in
   `OK.` when the structure passes), and `verdict`, `needs_human`, `blocking` in the round-R JSON.
4. **Log:** `scripts/harness/log-event.sh plan-loop round-<approve|reject> "ID round R" "structure=<pass|fail> blocking=<n>"`
5. **Decide.**
   - Structure passes AND `verdict == "approve"` → print `Plan loop finished: approved in R round(s)` and stop.
   - `needs_human == true` → stop and ask the user the questions in the critic's summary.
   - Same blocking items as round R−1 → stop and report them.
   - Otherwise → next round.

After round 5 without approval: stop, report the remaining blocking items, and log
`scripts/harness/log-event.sh plan-loop gave-up "ID" "rounds=5"`. Never edit a review file to pass.
