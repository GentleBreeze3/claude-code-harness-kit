---
description: Write an implementation plan with acceptance criteria a machine can check (no code changes)
---

Write the implementation plan for task $ARGUMENTS (an issue number or ticket id; call it ID).
If no ID is given, ask the user. Do not change any code.

1. Read `docs/requirements/requirements_ID.md` if it exists, and the issue text the user gave you.
2. Investigate the code that will change. Find the existing patterns to reuse.
3. If the requirements are genuinely ambiguous, ask the user before planning.
4. Write `docs/plans/plan_ID.md` with these sections:

```markdown
# Plan: <title> (ID)

## 1. Requirements Summary
## 2. Impact Investigation
Files and behaviour affected, and why.
## 3. Details of Changes
- [ ] `path/to/file` — what changes
## 4. Acceptance Criteria
Each item is a check a machine can run, naming the test or command that proves it.
- [ ] <behaviour> — `tests/test_orders.py::test_cancel_refunds_payment` passes
- [ ] No lint, type or rule errors — `scripts/harness/verify-changed.sh` exits 0
## 5. Test Strategy
At least one test per acceptance criterion; edge cases (empty input, permissions, other users' data).
## 6. Risks
```

5. Run `scripts/harness/check-plan.sh docs/plans/plan_ID.md` and fix every problem it reports.
6. Tell the user the plan is ready and that `/review-plan ID` reviews it.
