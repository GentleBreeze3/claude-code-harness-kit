---
description: Implement a planned task and keep improving it until the facts say it is done (checks pass AND the code critic approves), at most 5 rounds
---

Implement task $ARGUMENTS (ID) from `docs/plans/plan_ID.md`, and keep improving it until the **facts** say
it is done: `scripts/harness/verify-changed.sh` exits 0 and the independent code critic approves.

## Each round R (R = 1, 2, …, at most 5)

Print `=== Implement loop round R ===`.

1. **Implement.** Round 1: implement the plan's Details of Changes and the tests for every acceptance
   criterion. Round 2+: fix only the `blocking` items in `docs/reviews/review_code_ID.round-<R-1>.json`.
2. **Checks (fact 1).** Run `scripts/harness/verify-changed.sh`.
   - Exit 1: fix what it reports and run it again, up to 3 times in this round. Still failing → `checks=fail`.
   - Exit 3 (could not run): stop the loop and tell the user. Unverified work never counts as done.
3. **Review (fact 2).** Run `/review-code ID`. It saves `docs/reviews/review_code_ID.round-R.json`.
4. **Read the verdict from that file**, not from memory: `verdict`, `needs_human`, the `blocking` items.
5. **Log:** `scripts/harness/log-event.sh implement-loop round-<approve|reject> "ID round R" "checks=<pass|fail> blocking=<n>"`
6. **Decide.**
   - `checks=pass` AND `verdict == "approve"` → print `Implement loop finished: approved in R round(s)` and stop.
   - `needs_human == true` → stop and give the user the critic's summary and the items only they can decide.
   - Round R has the same blocking items as round R−1 (no progress) → stop and report them.
   - Otherwise → next round.

## After round 5 without approval

Stop. Report the remaining blocking items, whether checks pass, and the round files.
Log `scripts/harness/log-event.sh implement-loop gave-up "ID" "rounds=5"`.

## Rules

- Ask the user nothing between rounds; the only stop points are listed above.
- Never edit a review file, a test's expectations, a lint baseline or a harness file to make a round pass.
  The harness blocks some of these; the critic treats the rest as blocking.
