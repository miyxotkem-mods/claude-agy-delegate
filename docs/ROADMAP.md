# Roadmap: from one delegate to a Claude-led team of Gemini workers

Claude stays the only decision maker (scope, split, tier, review, merge). Gemini workers execute.
Each step below is ordered by value per effort; each lists the change and how to know it works.

## v1.5 (done in this release): close the review holes
- Review against the base commit (`base=`), not the working tree.
- Report validated against `report.schema.json` (types, enums, required keys), not just `"status" in report`.
- Control files (`.agy/verify*.cmd`, `setup.cmd`, the brief) are copied before a run and restored if a worker edits or deletes them; a new `verify.cmd`/`verify-NAME.cmd` is moved aside (exit 6). `plan.json` changes are shown as a diff.
- Worker commits are undone with `git reset --soft <base>`; history rewrites / branch switches exit 8.
- `--read-only` for scouts runs the worker in a throwaway detached worktree of HEAD (exit 7 if it edits anything).
- `verify.sh`: `CI=1`, stdin closed, per-command timeout that kills the whole process group (GNU `timeout`, `gtimeout`, or bundled `timeout.py` on macOS), `package.json` scripts read as JSON, `python3` fallback.
- bash 3.2 (macOS default): no empty-array expansions under `set -u`.
- `livetest.sh`: checks the real agy (model list format, JSON fields, structured output, resume, unknown-model wording).
- `worktree.sh`: refuses a dirty integration tree instead of a fake "CONFLICT"; `add` is resumable; `merge --into BRANCH`; setup log kept.
- `pick-model.sh`: per-process cache temp file (parallel workers no longer race), `--list` shows the same pick as `--tier`, bad user config ignored with a message.

Still open after v1.5: restore/rejection happens after the run, so a worker can still read and act on anything
on disk while it runs (only a sandbox, item 9, fixes that); `CONTROL_FILE_NEW`/`PLAN_CHANGED` cannot tell a
worker's write from Claude's own concurrent write, so they warn instead of reverting.

## v1.6: one orchestrator command for the whole team
1. **`team.sh` driven by `.agy/plan.json`.** Commands: `status`, `next` (phases whose `depends_on` are merged and whose `owns` don't overlap a running phase), `launch PHASE`, `mark PHASE STATUS`. Claude still decides; the script just stops Claude from losing track after 5+ phases or a context compaction.
   Done when: an interrupted parallel run resumes from `team.sh status` alone.
2. **Ownership check as a script, not a checklist line.** `worktree.sh check REPO PHASE` compares `git diff --name-only <base>` with the phase's `owns` globs; exit 9 lists offenders.
3. **Concurrency limit + quota backoff.** A lock directory caps live workers (default 3, `AGY_MAX_WORKERS`). On a rate-limit / quota message in `run-*.err`, wait and retry with jitter instead of failing the phase.
4. **Baseline for pre-existing failures.** `verify.sh --save-baseline` / `--against-baseline`: a phase only fails on checks that were green on `base`.

## v1.7: smarter workers, cheaper rounds
5. **Ledger** (`.agy/ledger.jsonl`): one line per round — phase, tier, model, tokens, seconds, verdict. Report totals per phase; feed it back into tier choice ("simple briefs on this repo fail on flash 60% of the time → start at hydrogen").
6. **Context pack per brief.** Scout output stored as `.agy/map.md`; every build brief gets the relevant slice (files, conventions, test command) so workers don't re-explore.
7. **Specialist roles via brief templates**: `test-writer` (writes failing tests from acceptance criteria before the implementer starts), `reviewer` (second-opinion Gemini at a different model reviewing a diff; Claude still makes the call), `docs`. Test-first split: one worker writes tests, another implements against them — the implementer cannot weaken tests it didn't own (`owns` excludes test files).
8. **Best-of-N for hard phases.** Launch the same brief on 2 models in 2 worktrees, Claude keeps the one that passes verify with the smaller diff.

## v2: safety and scale
9. **Sandboxed workers.** Run agy inside a container or a separate OS user with only the worktree mounted, so a worker cannot touch the main checkout, `~/.ssh`, or `.agy/` at all (today only the hash guard catches it after the fact).
10. **Secret scan on every diff** (gitleaks/trufflehog if installed) as part of `verify.sh`.
11. **Prompt-injection hygiene.** Briefs quote repo text inside fenced blocks marked as data; Claude treats `report.summary`/`unsure` as untrusted (already in SKILL.md).
12. **Hooks.** A Claude Code `Stop`/`SubagentStop`-style hook that refuses to end the turn while `team.sh status` shows phases in `running` or `review`.
