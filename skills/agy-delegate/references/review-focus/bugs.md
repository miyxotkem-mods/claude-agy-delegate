## Bugs (category: bug, test, scope)
- Requirements or acceptance criteria not met; behavior that differs from what the task says.
- Wrong logic, missed edge cases (empty, null, zero, max, unicode, time zones), off-by-one, wrong error paths.
- Concurrency: races, missing awaits, shared mutable state, retries that double-apply.
- Callers broken by a changed signature or behavior (grep for them).
- Tests missing, weakened, skipped, or not testing what they claim; edits outside the allowed files.
