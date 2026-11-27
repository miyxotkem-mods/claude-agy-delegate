# Bug
<symptom as observed: input → actual vs expected>

# Context
- Root directory: <path>
- Where it shows up: <file:line / route / command>
- Suspected area (unconfirmed): <files>
- Reproduce with: <command or steps>

# Requirements
1. Reproduce first; add a failing test that captures the bug.
2. Find the root cause. Grep every caller of the function you change; fix it once in the shared code, not per caller.
3. Make the new test pass without breaking existing ones.

# Do NOT
- Patch only the symptom path, swallow errors, or add retries/sleeps to hide it
- Edit unrelated files, add dependencies, delete or skip tests
- Commit or push

# Acceptance criteria
- [ ] New regression test fails before the fix, passes after
- [ ] `<test command>` passes

# Report
Fill the JSON report; put the root cause in one sentence in summary.
