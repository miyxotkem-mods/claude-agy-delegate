# Review checklist (Claude, every round)

Never accept Gemini's report on its own; it is a claim to check.

1. `scripts/verify.sh <repo>` → every line PASS, including `secret scan`. Any FAIL = NOT PASSED; a secret = also tell the user.
2. `git diff <base> --stat` and read the whole diff (`base=` from delegate.sh; it includes commits the worker made). Untracked files: `git status --porcelain`.
3. Compare `report.files_changed` with the diff: unlisted changed files = out-of-scope edit.
4. Report says a command passed but verify.sh fails → serious defect, quote both in the fix request.
5. Each acceptance criterion: pass/fail + evidence.
6. Look for: new dependencies, deleted/skipped/weakened tests, swallowed errors, secrets, debug leftovers, unneeded code or abstractions, missing edge cases.
7. Repo has graphify-out/ and review passed → `graphify update .`

UI tasks, in addition:
8. Open the affected routes in Claude Browser / Playwright at 375px and desktop.
9. Run `design:design-critique` and `design:accessibility-review`. Critical/high findings = NOT PASSED.
