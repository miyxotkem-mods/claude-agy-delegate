# Field trial: does each feature earn its place?

Goal: before adding anything new, use every existing feature once on a small real task with the real agy,
and record whether it worked, what it cost, and whether it was worth it. The output decides what to keep,
simplify, park or remove. selftest/livetest prove the scripts behave; this proves they are useful.

Run it in a Claude Code session on the machine where `agy` is installed and signed in. Budget: roughly 25–40
small agy requests in total. Keep every task tiny; the point is the workflow, not the code.

## Prompt for the local session

```text
Run the agy-delegate field trial and report the results. Work on a throwaway sample project, never on a real repo.

Setup:
1. Clone https://github.com/miyxotkem/claude-agy-delegate, branch `claude/zen-volta-7habmq`, into a scratch folder.
   Read skills/agy-delegate/SKILL.md fully and follow it as if the skill were loaded (SKILL_DIR = that folder).
2. Create a sample project in a separate scratch folder: a tiny Python package `shop/` with `cart.py`
   (add_item, remove_item, total with a 10% discount over 100), `tests/test_cart.py` (3 passing tests), a README,
   `.agy/` in .gitignore, `git init` + one commit. Write `.agy/verify.cmd` with `python -m pytest -q`.
3. For each scenario below record: worked yes/no, wall time, agy rounds, tokens (from the agy_status lines),
   anything that broke or confused you, and a verdict: KEEP / SIMPLIFY / PARK / REMOVE, with one sentence why.
   Before each scenario, note how you would have done it WITHOUT the skill and roughly what that would cost
   in your own context/time, so the verdict compares against doing it directly.

Scenarios:
S1 Delegate (core): "add apply_coupon(code) to cart.py with tests" through delegate.sh → verify.sh → review
   checklist → fix rounds if needed. Note whether verify or your review caught anything the report missed.
S2 Read for Claude: generate a 30,000-line log with ~40 ERROR lines of 3 kinds (a quick script), then
   ask.sh --include it: "group the ERRORs by cause with first/last timestamp". Check the answer against the
   log yourself. Was it right? Was it cheaper than reading/grepping it yourself?
S3 Second opinion: write (yourself) a small function in shop/ with one planted bug and one planted security
   issue (e.g. eval on input), uncommitted. Run review.sh --focus all. Did it find both? False positives?
S4 Background helper: start delegate.sh --worktree (brief from references/briefs/coverage.md: more tests for
   cart.py) in the background while you make an unrelated small edit in the main checkout. Review it in the
   worktree, then worktree.sh land. Did anything collide?
S5 Parallel team: plan.json with 2 independent phases (e.g. `pricing` owns shop/pricing/**, `docs` owns docs/**)
   + an integrate phase for you. team.sh validate → next → launch both in the background → check → merge →
   report. Was the bookkeeping worth it versus two S4-style runs?
S6 Race: team.sh race on one small phase (two models). Did the two variants differ meaningfully? Worth 2x cost?
S7 Ledger and tier advice: after S1–S6, run ledger.sh stats on the sample project. Would tier advice ever kick
   in for how you work (it needs ≥3 tasks with verdicts per tier per repo)?
S8 Secret scan: put a fake key (AKIA + 16 caps/digits) in an uncommitted file; run verify.sh. Then run verify.sh
   on a normal change in a real project of yours (read-only, just verify.sh) and count false positives.
S9 Stop hook: only if the plugin is installed (`claude plugin install` from this branch's marketplace). While an
   S4-style background run is alive, end a turn: did the reminder appear once, and was it useful or noise?
   If not installed, say "not tested".
S10 Sandbox: run `AGY_SANDBOX=auto bash skills/agy-delegate/scripts/sandbox.sh --probe`. On Windows expect "off".
    Also paste `agy --help` (needed for agy's own --sandbox and read-only modes).

Report (in Vietnamese), with all command output in fenced code blocks:
- A table: scenario | worked | time | rounds | tokens | verdict | why.
- The 3 things that helped most and the 3 that were friction or never needed.
- Anything in SKILL.md you had to read but never used (it costs context every time the skill loads).
Do not change any code in the skill repo.
```

## Feature inventory (for the verdicts)

| Feature | Code | Verified with real agy | Needed for |
|---|---|---|---|
| Core round: delegate.sh, pick-model.sh, verify.sh, fix rounds, report schema | ~630 lines | yes (livetest, Windows) | everything |
| Guards: undo worker commits, restore control files, read-only throwaway copy | in delegate.sh | read-only yes; others stub only | trusting results |
| ask.sh (read for Claude) | 111 | yes | big reads |
| review.sh (second opinion, any author) | 106 | yes | reviewing Claude's code |
| --worktree + worktree.sh land (background helpers) | ~150 | no | side work in parallel |
| team.sh / team.py (plan, launch, fix, check, merge, report) | 787 | no | multi-phase projects |
| context pack, race/pick, second-opinion (in team.py) | (in team.py) | no | multi-phase projects |
| ledger + tier advice | 162 | no | long-term cost tuning |
| worker slots + quota backoff | in delegate.sh | no | parallel runs |
| verify baseline | in verify.sh | no | repos with failing tests |
| secret scan | 117 | n/a (local) | every review |
| Stop hook | 104 | n/a (needs Claude Code) | not forgetting work |
| sandbox.sh | 83 | no (no Windows backend) | Linux/macOS only |
| timeout.py, Windows fixes | 78 | yes (selftest on Windows) | Windows / macOS |

## Results: 2026-11-28 (Windows 11, agy 1.5.18; 8 agy requests, ~294k Gemini tokens)

| Scenario | Worked | Tokens | Verdict | Why |
|---|---|---|---|---|
| S1 delegate | yes, 1 round | 31k | KEEP | passed first round; diff matched the report |
| S2 ask (30k-line log) | right answer, false exit 7 | 29k | SIMPLIFY | correct, but 3 greps (~400 tokens) did the same |
| S3 review | yes | 35k | KEEP | found both planted bugs (eval, off-by-one), no false positives |
| S4 --worktree helper | yes | 32k | KEEP | no collision with a parallel edit; landed cleanly |
| S5 team (2 phases) | yes | 82k | SIMPLIFY | ~15 commands vs ~6 for two S4-style runs |
| S6 race | Windows bug | 84k | PARK | both variants the same algorithm; 2x cost, no gain |
| S7 ledger / tier advice | yes | – | SIMPLIFY | per-model table useful; advice would never trigger |
| S8 secret scan | yes | – | KEEP | caught the fake key; 0 false positives on ~3,000 real lines |
| S9 Stop hook | not tested | – | – | plugin not installed |
| S10 sandbox | off | – | PARK | no backend on Windows |

Bugs found and fixed in v2.1: read-only runs flagged other workers' edits in the real checkout (false exit 7);
`verify.sh` treated `C:/…` baseline paths as relative (race failed every variant on Windows); no secret scan
when a repo had no checks; `team.sh validate` blocked phases overlapping an already-merged one; `PLAN_CHANGED`
alarmed on team.sh's own writes; `…` in masked secrets printed as `�` on Windows.

What changed: race/pick, tier advice and review verdicts, `sandbox.sh`, and the `PLAN_CHANGED` /
`CONTROL_FILE_NEW` warnings were removed; team.sh moved to its own `agy-team` skill; the core SKILL.md went
from ~125 to ~50 lines, with mode details in `references/modes.md` and exit codes in `references/outputs.md`.
