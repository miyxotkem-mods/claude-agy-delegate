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

Still open: no Windows backend (AppContainer / Windows Sandbox are heavy; WSL + bwrap is the practical route); the macOS `sandbox-exec` profile has not been run on a Mac yet; which dirs agy needs to write is a default guess (`AGY_SANDBOX_RW`) until a live run on each OS confirms it.
