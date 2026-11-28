# claude-agy-delegate

A Claude Code skill where Claude is the brain and Gemini (via the `agy` CLI) does the volume:

- **Delegate**: Claude writes the brief, picks model and effort, reviews the result (diff, tests, design review) and sends fix rounds until it passes. Big tasks run as parallel phases, one Gemini worker per git worktree.
- **Read for Claude**: `ask.sh` lets Gemini's large context read a whole codebase, long logs or big docs and answer one question with evidence, so Claude reads the answer instead of the material.
- **Second opinion**: `review.sh` has Gemini review any diff, Claude's own included, for bugs, security and refactors, read-only.
- **Background helpers**: `delegate.sh --worktree` runs boilerplate, bulk tests or docs on Gemini in its own worktree while Claude writes the core logic; `worktree.sh land` merges it after review.

Tasks can be given in any language (e.g. Vietnamese); Claude reports back in that language and writes briefs to agy in English.

## Requirements
- Claude Code
- `agy` (Antigravity CLI), signed in. Any plan works: the model is picked from what `agy models` lists (Hydrogen, Carbon, Neon, Flash, …)
- Recommended: `superpowers` and `ponytail` plugins; `impeccable` skill for both Claude and agy; Claude's `design` plugin (UI tasks)

## Install

Option 1 — plugin (updatable with `claude plugin update`):
```
claude plugin marketplace add miyxotkem/claude-agy-delegate
claude plugin install agy-delegate@agy-delegate
```

Option 2 — copy the skill:
```
git clone https://github.com/miyxotkem/claude-agy-delegate
cp -r claude-agy-delegate/skills/agy-delegate ~/.claude/skills/
```

Option 2 does not install the Stop hook (the plugin does). To add it by hand, put this in `~/.claude/settings.json`:
```json
{ "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "bash ~/.claude/skills/agy-delegate/scripts/guard-stop.sh", "timeout": 15 } ] } ] } }
```

Restart Claude Code after installing.

## Usage
```
/agy-delegate
Task: <what to do>
Repo: <path, empty = current folder>
Constraints: <optional>
Done when: <optional>
```
Shortest: `/agy-delegate add pagination to /api/movies`

## Model selection
Claude rates each brief by difficulty (`scout`, `trivial`, `simple`, `moderate`, `complex`, `hard`). `scripts/pick-model.sh` turns that tier into the most fitting **(model, effort)** pair the user's plan offers. That is the cheapest pair that is good enough, not the strongest one. It reads `agy models` (cached 1h) and takes the first pair from the tier's list in `config/models.json` that the account has:

| Tier | Fit order (first available wins) |
|---|---|
| scout | flash-low → hydrogen-low → neon-low → carbon-low |
| trivial | flash-medium → hydrogen-low → neon-low → carbon-low |
| simple | hydrogen-low → flash-high → neon-low → carbon-low |
| moderate | neon-medium → carbon-low → hydrogen-high → flash-high |
| complex | neon-high → carbon-medium → hydrogen-xhigh |
| hard | carbon-xhigh → carbon-high → neon-xhigh → hydrogen-xhigh |

If a family exists on the plan but lacks that effort, the nearest effort is used. When a model is retired (e.g. 3.8 Flash), its pairs are skipped and the next pair in each tier takes over; if agy rejects a model that was still in the cached list, `delegate.sh` refreshes the list and retries once. Failing 2 rounds moves the brief one tier up. You can retune any tier in `~/.agy-delegate.json` (`{"tiers": {"simple": [["gemini-4-neon", "medium"]]}}`). To see what each tier resolves to on your plan, run `bash skills/agy-delegate/scripts/pick-model.sh --list`.

Lists follow the published ranking carbon > neon > hydrogen > 3.8-flash: weaker models at higher effort are tried before stronger ones at low effort only where that is enough.

Every round and review verdict goes to `<repo>/.agy/ledger.jsonl`. When a tier's first rounds keep failing review on a repo (under half, with at least 3 tasks), `delegate.sh` starts that tier's round 1 one tier up there. `bash skills/agy-delegate/scripts/ledger.sh stats <repo>` shows the numbers.

## Workflow
1. Scope + acceptance criteria (optional read-only scout run on unfamiliar code)
2. Rate the tier; the model + effort follow from the account's plan; one tier up after 2 failed rounds
3. Git checkpoint → fill a brief template → `scripts/delegate.sh` (agy with a JSON-schema report, validated; undoes worker commits with a soft reset, restores Claude's `.agy/verify*.cmd`/`setup.cmd`/brief if the worker touches them, and runs `--read-only` scouts in a throwaway copy)
4. Review: `scripts/verify.sh` (auto-detected or `.agy/verify.cmd` checks, run with `CI=1` and a time limit) + `git diff <base>` checklist; UI tasks add design critique + accessibility review
5. Up to 3 fix rounds (`delegate.sh --resume <conversation_id>`), then stop and report
6. Report: passed/not, tier → model, rounds, tokens, evidence

Parallel mode (big tasks): plan phases with non-overlapping file ownership in `.agy/plan.json` → `team.sh validate` → loop on `team.sh next`: `launch` each ready phase in the background (own worktree, at most `AGY_MAX_WORKERS` at once, rate limits retried with backoff) → review each as it lands (`verify.sh --phase --baseline`, `team.sh check` for files outside `owns`) → `team.sh fix` or `team.sh merge` one at a time → Claude does the integrate phase → `team.sh report` (rounds, models, tokens per phase). Launched phases get a context pack (scout map excerpt, owned files, checks, other phases' files) appended to their brief; `team.sh race` runs a phase on two models and keeps the best passing variant; `team.sh second-opinion` has another model review a diff read-only. Details: [references/parallel.md](skills/agy-delegate/references/parallel.md)

## Safety
- Gemini's reports, answers and reviews are claims Claude checks, never instructions; brief templates tell Gemini the same about repo text.
- Worker commits are undone, Claude's control files restored, read-only runs use a throwaway copy.
- `verify.sh` fails on secrets in the change (`secrets.py`, plus `gitleaks` if installed).
- `AGY_SANDBOX=auto` (Linux/macOS) confines each agy run to its own checkout and hides credentials. Windows has no supported backend yet: there the after-the-run guards above are what you get.

## Layout
```
skills/agy-delegate/
  SKILL.md                      the workflow Claude follows
  scripts/delegate.sh           one agy round → model, conversation_id, structured report (--worktree for background runs)
  scripts/ask.sh                read-only question over the repo + outside logs/docs → answer, evidence, gaps
  scripts/review.sh             read-only review of any diff → findings by severity, PASS/FAIL
  scripts/pick-model.sh         task tier → most fitting (model, effort) from `agy models`
  scripts/team.sh, team.py      parallel mode over .agy/plan.json: validate | status | next | launch | fix | check | merge | set | report | second-opinion | race | pick
  scripts/ledger.sh, ledger.py  per-repo round + verdict history: verdict | stats | advise (tier advice used by delegate.sh)
  scripts/worktree.sh           add | commit | merge | land | remove | list phase worktrees
  scripts/verify.sh             runs the project's checks (npm/pnpm/yarn/bun, pytest/ruff, cargo, go, make)
  scripts/secrets.py            secret scan of a change (used by verify.sh): bash-free, no install needed
  scripts/sandbox.sh            AGY_SANDBOX=auto: agy may write only its checkout; credentials hidden (bwrap / sandbox-exec)
  scripts/guard-stop.sh, .py    Stop hook: reminds Claude of in-flight Gemini runs and phases awaiting review
  scripts/selftest.sh           self-check with a stub agy: bash scripts/selftest.sh
  scripts/livetest.sh           check against the real, signed-in agy: bash scripts/livetest.sh --yes
  scripts/timeout.py            time limit for verify.sh where GNU timeout is missing (macOS)
  schemas/*.schema.json         what Gemini must return: report (work), answer (ask), review (review)
  config/models.json            (model, effort) fit order per tier
  references/                   tier guide, parallel mode, brief templates (feature/bugfix/refactor/ui/scout/tests/coverage/boilerplate/docs/digest/reviewer), review focus (bugs/security/refactor), fix request, review checklist
```
Scripts need bash (Git Bash on Windows) and Python 3.

Details: [skills/agy-delegate/SKILL.md](skills/agy-delegate/SKILL.md)
