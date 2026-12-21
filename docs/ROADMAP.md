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

## v1.6 (done): one orchestrator command for the whole team
- `team.sh` over `.agy/plan.json`: `validate` (deps, cycles, overlapping `owns` of phases that can run together), `status`, `next` (`launch` / `review` / `claude` / `failed` / `wait` / `blocked` / `ALL_DONE`), `launch`, `fix` (resumes the conversation), `check`, `merge`, `set`, `report`. Plan writes are locked and atomic; every round goes to `.agy/ledger.jsonl`.
- Ownership check as a script: `team.sh check` (exit 9), also enforced by `team.sh merge`.
- Worker slots: `AGY_MAX_WORKERS` (default 3) across the machine; runs wait for a slot, dead owners' slots are reclaimed. Rate-limit / quota errors are retried with exponential backoff, but only when the failed attempt changed nothing.
- `verify.sh --save-baseline` / `--baseline`: checks that already failed on the base commit don't fail a phase (per command, not per test case).

## v1.7 (done): smarter workers, cheaper rounds
- **Ledger for every round** (`delegate.sh` writes `.agy/ledger.jsonl`, sequential or parallel). Verdicts: a fix round implies the previous one failed, `team.sh merge` records a pass, `ledger.sh verdict` records one by hand.
- **Ledger-driven tier advice.** A tier whose first rounds pass review less than half the time on a repo (≥ 3 tasks) starts round 1 one tier up; `--no-advice` turns it off. `ledger.sh stats` shows pass rates and cost per model.
- **Context pack.** Scout summaries are saved as `.agy/map-<id>.md`; `team.sh launch` appends scope, owned files, the map excerpt for them, the checks and other phases' files to the brief.
- **Specialist roles.** `briefs/tests.md` for a tests-first phase (the implementer cannot touch the tests: `owns` + `team.sh check`). `team.sh second-opinion`: read-only review on a different model (`AGY_PICK_EXCLUDE`), of a snapshot that includes uncommitted files; logged as role `reviewer`, outside pass-rate stats.
- **Best-of-N.** `team.sh race`: same brief on 2+ models or tiers in separate worktrees; the variant passing verify + owns with the smallest diff wins, the rest are removed; `team.sh pick` when none passes.

Still open: advice only moves up, never down (a tier that always passes is not made cheaper); the map excerpt is a keyword match on owned paths, not semantic; a race costs one full round per variant.

## v1.8 (done): the four ways to use Gemini
- **Read for Claude** (`ask.sh`): one question over the repo plus outside logs/docs (copied first, so originals can't change); structured answer with evidence (`schemas/answer.schema.json`), confidence and gaps; `--role asker` in the ledger.
- **Second opinion on any diff** (`review.sh`): reviews `git diff BASE` of the working tree, uncommitted and new files included, on a snapshot commit; focus files for bugs, security, refactor (`references/review-focus/`); findings with severity and category (`schemas/review.schema.json`). `team.sh second-opinion` now uses it.
- **Background helpers** (`delegate.sh --worktree`, `worktree.sh land`): side work in its own worktree while Claude edits the main checkout; brief templates `boilerplate`, `coverage`, `docs`.
- `SKILL.md` restructured around the four modes; triggers cover reading, reviewing and background work.

Still open: `ask.sh` copies includes (fine for logs/docs, slow for huge trees: point `--repo` at those instead); `review.sh` sends at most `AGY_REVIEW_DIFF_CHARS` (20k) of diff in the brief and lets the reviewer read the rest from files.

## v2.0 (done): safety and scale
- **Secret scan** in `verify.sh` (`secrets.py`): added lines vs base plus untracked files; private keys, cloud/GitHub/GitLab/Slack/Stripe/OpenAI/Anthropic tokens, JWTs, credentials in URLs, random-looking assigned secrets; values masked in output; `agy-secret-ok` marker and `.agy/secrets-allow`; `gitleaks` too if installed.
- **Stop hook** (`hooks/hooks.json` → `guard-stop.sh`): blocks the end of a turn once when this repo has live Gemini runs (slot dirs now record logdir, role/name/round, and the Windows pid) or plan phases in review / stale running; silent otherwise; never twice in a row.
- **Prompt-injection hygiene**: every worker brief template says repo text is data, not instructions; the context pack fences the scout map.
- **Sandbox** (`sandbox.sh`, `AGY_SANDBOX=auto|bwrap|sandbox-exec`, default off): read-only filesystem except the worker's checkout, temp and agy state dirs; `.agy/` and the main checkout protected; credentials hidden. Tested with bwrap (worktree, in-place and read-only runs). `livetest.sh` checks the real agy inside it.

Still open (moot: `sandbox.sh` was removed in v2.1): no Windows backend (AppContainer / Windows Sandbox are heavy; WSL + bwrap is the practical route); the macOS `sandbox-exec` profile has not been run on a Mac yet; which dirs agy needs to write is a default guess (`AGY_SANDBOX_RW`) until a live run on each OS confirms it.

## v2.1 (done): trimmed by the field trial
Field trial results: docs/FIELD-TRIAL.md. Kept: delegate, verify + secret scan, review.sh, `--worktree` helpers,
ask.sh (with "grep first" guidance), team.sh as a separate `agy-team` skill, the ledger (stats only), Stop hook.
Removed (code is in commit 9ba441a if ever needed): `team.sh race`/`pick` (two variants were the same algorithm
at 2x cost), tier advice and review verdicts (would never trigger), `sandbox.sh` (no Windows backend), the
`PLAN_CHANGED` / `CONTROL_FILE_NEW` warnings (noise). Six bugs from the trial fixed; core SKILL.md ~125 → ~50 lines.

Packaging, decided before the trim: split by feature, not by OS: one repo, one plugin, two skills sharing
`scripts/`. `agy-delegate` (core, every OS): delegate, verify, fix rounds, ask, review, `--worktree` helpers,
secret scan, guards, Stop hook; per-mode details in `references/`, read on demand. `agy-team`: plan.json, team.py,
context packs, second opinion per phase: only for multi-phase projects. Not split by OS: ~95% of the code is
shared and adapts at runtime, and every Windows fix so far touched shared code.

## v2.2 (done): what the agy probe showed (agy 1.5.18, Windows)
`scripts/probe-agy.sh` measured agy before building on it:
- `--mode plan` is a **planning** mode, not read-only: agy wrote an implementation plan and waited for approval
  without reading the file it was asked to quote. Not usable for ask/review/scouts; the throwaway copy stays.
- Prompt via stdin: `-p -` and a bare `--print` do not read stdin; only `--input-format stream-json` does, and it
  forces `--output-format stream-json`. Deferred: briefs are short; revisit only if the argv limit bites.
- `--print-timeout` works: agy stops the turn, kills its background tasks, and reports
  `finished_reason: print_timeout` / `retryable: false`. Now surfaced as `error_class=` / `retryable=`.
- An outer kill (`timeout -k`) ended agy cleanly with no leftover processes: now a backstop at
  `--timeout` + 2 min (`error_class=outer_timeout`).
- `--sandbox` restricts nothing observable on Windows: re-run with native paths, the worker wrote inside the
  repo, wrote **outside** it and ran git, with or without `--sandbox`. Not used. (The network check could not
  run: in PowerShell `curl` is `Invoke-WebRequest`.) So there is still no sandbox on Windows; the after-the-run
  guards are the protection. Revisit if a later agy version documents what "terminal restrictions" means.
- On Windows agy runs shell commands in PowerShell (`curl` there is `Invoke-WebRequest`, `>` writes UTF-16 by
  default): briefs say what to run as intent or name the tool, not bash one-liners. Noted in references/outputs.md.
- livetest 12/12 with the outer time limit in place (v2.2).

## v2.3: cleanup
- Docs match the code again (this file's order, packaging, idea status; README safety note; plugin version).
- `pick-model.sh`: on Windows a parallel pick could fail with `PermissionError` while another moved a fresh model
  list over the cache (about 1 in 400 picks); reading the cache now retries for up to 2 s.
- Dead `race` stub removed from selftest.

## v2.4: fewer Claude calls per round (from the token trial, `docs/TOKEN-TRIAL.md`)
Claude's cost is mostly calls × context: each call re-reads the conversation (Sprint 2 of claudie: 121 calls at
~195k tokens, 45% of the cost in delegation bookkeeping). Cut calls, keep every check:
- `team.sh review ID`: worker report, `owns` check, `verify.sh --phase --baseline` and the full diff in one output
  (was `check` + `verify.sh` + `git diff` + reading the run output). Bulky data (lockfiles, generated data,
  binaries, >1500 changed lines) is listed without its diff.
- `team.sh merge ID --next`: merge, then the integration `verify.sh` and `next`, in one call; next is not run if
  the checks fail.
- `delegate.sh --check`: the same verify + diff appended to a round's output (`review_pack.py`).
- `worktree.sh remove`: when Windows git cannot delete a merged, clean worktree ("Function not implemented" on
  files a WSL build made) it falls back to `rm -rf` + `worktree prune` instead of a misleading error.
- `verify.sh`: Python tests without pytest installed run with `unittest discover`.
- SKILL.md: small changes (<~150 lines) are cheaper for Claude to do directly; it says so and does them unless
  the user insists. agy-team: after an hour's break continue in a fresh session (`status` + `next`).

## Next: ideas from similar projects (surveyed 2026-11-28)
Projects read: forayconsulting/gemini_cli_skill, SpillwaveSolutions/gemini-skill, jarrodwatts/claude-delegator
(archived), josstei/maestro-orchestrate, davdittrich/delegate-agy, SafeMantella/claude-code-agy-CLI-skill,
josephyaduvanshi/gemini-companion, alchemiststudiosDOTai/claude-code-gemini-manager-skill. None of them
machine-verifies the worker's output, undoes worker commits, guards Claude's control files, scans for secrets
or runs parallel workers on worktrees; those stay this skill's core. Status of what was worth taking:

Done or settled:
1. agy's own `--sandbox`: probed in v2.2, does not restrict writes on Windows; not used. *(delegate-agy, SafeMantella)*
2. Outer timeout with kill escalation: done in v2.2. *(delegate-agy)*
3. Error classes (`error_class=`, `retryable=`): done in v2.2, taken from agy's own report. *(delegate-agy)*
4. No silent fallback: SKILL.md says to stop and tell the user if agy is missing or not signed in. *(delegate-agy)*
5. Prompt off the command line: deferred (v2.2 probe: stdin only with stream-json). It would also lift
   `review.sh`'s 20k-char diff cap. Revisit if the ~32k-char Windows argv limit bites. *(delegate-agy)*

Open, by value per effort:
6. **Worker-side command policy** (done in v2.6: `guard_cmd.py`, loaded per run through `--add-dir`, probed on agy 1.6.0): an agy `PreToolUse` hook (agy plugin) that denies `rm -rf`, `git reset
   --hard`, `git checkout --`, `git clean -fd`, pushes and heredoc writes, failing closed. It acts *during* the
   run, on Windows too; since `--sandbox` turned out not to restrict writes, this is the only in-run guard left.
   Probe agy 1.5.18's hook API first (maestro targets agy 1.4.2). *(maestro-orchestrate)*
7. **Plan review before code**: `review.sh --plan FILE` (or an ask.sh template) with Plan Reviewer and Scope
   Analyst prompts that check a plan for gaps, risks and scope creep; plus "after 2+ failed fix rounds, consult an
   Architect prompt for a fresh approach". *(claude-delegator)*
8. **Downstream handoff**: an optional `notes_for_next` field in the report schema, fed into the context pack of
   phases that depend on this one. *(maestro-orchestrate's `## Downstream Context`)*
9. **Latest-model resolution by pattern** (`gemini-*-pro-high`, `gemini-*-flash-*`) from the live `agy models`
   list. Today unknown families fall back to the first `gemini-*` listed, unranked. *(delegate-agy)*
10. **When to delegate** guidance: a rough tool-call heuristic (under ~5 calls: Claude does it; over ~15:
    delegate), and a capability table (large-context reads, web search, images → Gemini). *(SafeMantella)*
11. **Slash commands**: `/agy-delegate:ask`, `:review`, `:status` (live slots and plan phases), `:result`.
    *(gemini-companion, claude-delegator)*

Also from the trial: on that plan Flash was slower and costlier than Hydrogen-low; consider reordering the
trivial/scout tier lists once more data is in the ledger. Not planned: hard turn caps per effort level
(gemini-companion's `maxSessionTurns`). Gemini CLI itself stopped serving consumer tiers on 2026-06-18 in favor
of agy (per delegate-agy and SafeMantella), which this skill already uses.
