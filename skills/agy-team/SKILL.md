---
name: agy-team
description: Use ONLY when the user explicitly wants Gemini / agy workers on a large task that splits into several phases with dependencies, run in parallel worktrees with Claude reviewing and merging each phase - e.g. "run this with a team of Gemini workers", "parallel agy phases", "chia phase cho nhiều Gemini chạy song song". For one task, or two or three independent side jobs, use the agy-delegate skill instead (delegate.sh, --worktree); it is simpler. Builds on agy-delegate, which must be installed next to it.
---

# agy-team: several Gemini workers, Claude reviews each phase

Use when a task splits into phases that can run at the same time and some depend on others (e.g. "analyze the site, then add effects to hero, sections and components"). For one task, or a few independent side jobs, the `agy-delegate` skill is simpler: in the field trial two phases took ~15 team.sh commands versus ~6 for two `delegate.sh --worktree` runs.

`SCRIPTS` below = `SKILL_DIR/../agy-delegate/scripts` (the scripts are shared with agy-delegate). Briefs, the review checklist and the fix-request template are in `SKILL_DIR/../agy-delegate/references/`; the agy-delegate rules apply (verify everything, reports are claims, Claude decides).

`team.sh` keeps the bookkeeping (state, worktrees, rounds, ledger) in `<repo>/.agy/plan.json`. Claude still makes every decision: what the phases are, when a review passes, what to fix, what to merge. After an interruption or a context compaction, `team.sh status` and `team.sh next` are enough to pick up where you left off.

## 1. Plan the phases
Write `<repo>/.agy/plan.json`:

```json
{
  "goal": "Add motion to the marketing site",
  "integration_branch": "main",
  "phases": [
    { "id": "scout",     "tier": "scout",    "depends_on": [],                  "owns": [] },
    { "id": "hero",      "tier": "moderate", "depends_on": ["scout"],           "owns": ["src/hero/**"] },
    { "id": "reveal",    "tier": "moderate", "depends_on": ["scout"],           "owns": ["src/sections"] },
    { "id": "integrate", "tier": "claude",   "depends_on": ["hero", "reveal"],  "owns": ["src/styles/global.css", "package.json"] }
  ]
}
```
- Rate each phase on its own with `agy-delegate/references/tier-guide.md`. `tier: "claude"` = Claude does it itself (shared files, integration, and any phase that writes under ~200 lines: delegating it costs Claude more, see agy-delegate Step 0).
- `owns`: globs (`*`, `**`, `?`) or plain paths; a plain directory owns everything under it.
- `team.sh` adds `status`, `round`, `model`, `conversation_id`, `base`, `worktree`, `last_exit`, `result` as it goes. Status: pending → running → review → fixing → review … → merged (or done for scout/claude phases) | failed.

Then:
```bash
bash "SCRIPTS/team.sh" validate "<repo>"   # PLAN_OK, or the errors
```
It rejects unknown deps, cycles, and **overlapping `owns` between phases that can run at the same time** (merged/done phases no longer own anything; the check is conservative: it may flag globs that real files never both hit; split them more precisely or chain the phases with `depends_on`).

Tests first, when the behavior is well specified: a `tests` phase (template `agy-delegate/references/briefs/tests.md`, owns only test files) and an implementation phase that depends on it and owns only source files. `team.sh check` then stops the implementer from weakening the tests it was given.
```json
{ "id": "cart-tests", "tier": "simple",   "depends_on": [],             "owns": ["tests/cart/**"] },
{ "id": "cart",       "tier": "moderate", "depends_on": ["cart-tests"], "owns": ["src/cart/**"] }
```

Rules for splitting:
- A file two phases need goes to one owner, or to the `claude` integrate phase.
- Shared hot spots (global CSS, `package.json`, lockfiles, routes index, design tokens) belong to integrate unless one phase clearly owns them.
- Briefs say: "Only edit files matching: <owns>. Anything else you think must change → list it in out_of_scope_edits instead of editing."
- Workers at once: `AGY_MAX_WORKERS` (default 3) across the machine. Extra runs wait for a slot in `delegate.sh`; `team.sh next` only offers as many launches as there are free slots.

## 2. Before launching
- Commit or stash: workers branch from HEAD.
- Write `<repo>/.agy/brief-<id>.md` for each phase (or set `"brief": "<file in .agy/>"` on the phase).
- Write `<repo>/.agy/verify-<id>.cmd` with the checks the phase must make pass (its tests, plus build/lint).
- Record which checks already fail on the base commit:
  ```bash
  bash "SCRIPTS/verify.sh" "<repo>" --save-baseline "<repo>/.agy/baseline.txt"
  ```
- Projects that need dependencies in a fresh checkout: put the install command in `<repo>/.agy/setup.cmd` (e.g. `pnpm install --frozen-lockfile`); the worktree runs it (log: `.agy/setup-<id>.log`).
- Don't edit an existing `.agy/verify*.cmd` or `setup.cmd` while any worker runs: each run restores those files to how they were when it started (that is what stops a worker from weakening its own checks), so your edit would be reverted and the run would exit 6. Adding a new `verify-<other>.cmd` is fine.

## 3. Loop
```bash
bash "SCRIPTS/team.sh" next "<repo>"
```
One line per action:
- `launch <id>` → `team.sh launch "<repo>" <id>` with `run_in_background: true`, all launch lines in the same message. Scout phases run read-only in a throwaway copy, and their report summary is saved as `.agy/map-<id>.md`. The others get a worktree `<repo>.agy-wt/<id>` on branch `agy/<id>`, and a **context pack** appended to their brief (`.agy/brief-<id>.pack.md`): the scope line, the files they own, the lines of the scout's map about those files, the checks you will run, and what other phases own. So the brief itself can stay short. Write `.agy/map.md` yourself to replace the scout's map.
- `review <id>` → review it now (step 4); don't wait for the others.
- `claude <id>` → do that phase yourself in `<repo>`, run `verify.sh`, then `team.sh set "<repo>" <id> status=done`.
- `failed <id>` → read `.agy/run-<id>-<round>.err`; relaunch (`team.sh set "<repo>" <id> status=pending`, then `launch`) or report to the user.
- `wait` → workers are running; you are notified when each background run ends.
- `blocked` → nothing can move (e.g. a failed phase others depend on): tell the user.
- `ALL_DONE` → step 6.

`team.sh launch`/`fix` print delegate.sh's output and end with `TEAM <id> round <n>: exit <rc> -> status <status>`. Exit 6/7/8 still put the phase in `review`: read the warning lines first (`agy-delegate/references/outputs.md`).

## 4. Review each phase as it lands
One call gives everything the review needs; don't add separate `verify.sh`, `check`, `git diff` or `cat` calls (each call re-reads the whole conversation, which is most of Claude's cost):
```bash
bash "SCRIPTS/team.sh" review "<repo>" <id>
```
It prints the worker's report (a claim), the ownership check, `verify.sh --phase <id>` (with `.agy/baseline.txt` if present: `KNOWN_FAIL` checks failed on the base too and don't count, but make sure they did not get worse), the changed files and the **full diff** vs the phase base. Only bulky data (lockfiles, generated/minified data, binaries, files over 1500 changed lines) is listed without its diff, with the command to see it. It ends with `CHECK verify=PASS|FAIL|NONE …`. Exit 0 ok · 1 checks failed · 4 no checks · 9 files changed outside `owns` (send a fix round, or revert those files if the change belongs to integrate).
1. Apply the normal review checklist to that diff.
   Unsure, or a large diff → `team.sh second-opinion "<repo>" <id>`: a read-only Gemini on a different model reviews the diff (including uncommitted files) against the brief; it runs `review.sh` (add `--focus all` for refactor suggestions, `--focus security`), findings land in `.agy/review-<id>.md` sorted by severity with a PASS/FAIL verdict. Treat them as leads to check, not a verdict; you decide.
2. Not passed → write `<repo>/.agy/fix-<id>-<round>.md` (from `agy-delegate/references/fix-request.md`), then `team.sh fix "<repo>" <id>` in the background (`--tier <higher>` after 2 failed rounds). Max 3 rounds, as in the sequential flow.
3. Passed → merge (step 5).

## 5. Merge one at a time
```bash
bash "SCRIPTS/team.sh" merge "<repo>" <id> --next   # check owns → commit → merge → remove worktree → verify.sh on <repo> → next
```
`--next` runs the integration checks (`verify.sh "<repo>"` with the baseline, secret scan over the merge) and, only if they pass, prints `team.sh next`, so you can launch the next phases straight away. Exit 0 merged and green · 1 checks failed after the merge (next not run), dirty `<repo>`, or not on the integration branch · 5 conflict (merge aborted, files listed; phase stays in review) · 9 outside `owns`. Without `--next` it only merges; then run `verify.sh "<repo>" --baseline …` yourself.
- Conflict, small → Claude resolves it in `<repo>` by hand, re-runs verify, then `team.sh set "<repo>" <id> status=merged` and `bash "SCRIPTS/worktree.sh" remove "<repo>" <id>`.
- Conflict, large → the `owns` split was wrong: send a fix round asking the worker to rebase on the integration branch (`git -C "<worktree>" rebase <integration_branch>`), or redo the phase after the other merged.
- verify fails after a merge that was green alone → the phases interact; fix it in integrate, or send a fix round to the phase that caused it.

Keep calls few: every call re-reads the conversation. Chain what doesn't need a decision in between, and after a break of an hour or more (the prompt cache has expired), continue in a fresh session: `team.sh status` and `team.sh next` rebuild the state from `plan.json`.

## 6. Integrate and final review
Claude does the `claude` phases itself, runs the full `verify.sh`, and for UI work the full design + accessibility review on the real pages. Then:
```bash
bash "SCRIPTS/team.sh" report "<repo>"   # per phase: tier, status, rounds, tokens, seconds, models
```
Put that table in the report to the user (it counts every round of the phase, second opinions included). `bash "SCRIPTS/ledger.sh" stats "<repo>"` shows cost per tier and model.
