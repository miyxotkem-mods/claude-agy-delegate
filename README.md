# claude-agy-delegate

Claude Code skills where Claude is the brain and Gemini (via the `agy` CLI) does the volume: Claude writes the brief, picks the model, reviews the result and sends fix rounds, while Gemini codes, reads large context, reviews diffs and runs background work. Tasks can be given in any language (e.g. Vietnamese); Claude reports back in that language and writes briefs to agy in English.

## Requirements

- Claude Code
- `agy` (Antigravity CLI), signed in. Any plan works: the model is picked from what `agy models` lists (Helium, Hydrogen, Carbon, Neon, Flash, …)
- Recommended: `superpowers` and `ponytail` plugins; `impeccable` skill for both Claude and agy; Claude's `design` plugin (UI tasks)

## Install

At the prompt of a Claude Code terminal session:

```
/plugin install agy-delegate --marketplace miyxotkem-mods/claude-agy-delegate
```

Answer `y` to add the marketplace, then pick a scope (user scope loads it in every session).

From a shell:

```bash
claude plugin marketplace add miyxotkem-mods/claude-agy-delegate
claude plugin install agy-delegate@agy-delegate
```

In the Claude desktop app, where `/plugin` does not run: click **+** next to the prompt box, then **Plugins**, **Add marketplace** with `miyxotkem-mods/claude-agy-delegate`, then **Add plugin**.

The plugin updates with `claude plugin update`. Restart Claude Code after installing.

Without the plugin, copy the skills (`agy-team` uses `agy-delegate`'s scripts, so copy both side by side):
```
git clone https://github.com/miyxotkem-mods/claude-agy-delegate
cp -r claude-agy-delegate/skills/agy-delegate claude-agy-delegate/skills/agy-team ~/.claude/skills/
```
Windows: if the clone fails with "Filename too long", clone into a short path or run `git config --global core.longpaths true` first.

Copying does not install the Stop hook (the plugin does). To add it by hand, put this in `~/.claude/settings.json`:
```json
{ "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "bash ~/.claude/skills/agy-delegate/scripts/guard-stop.sh", "timeout": 15 } ] } ] } }
```

## What it does

Two skills share one set of scripts.

**`agy-delegate`** (everyday use, every OS):
- **Delegate**: Claude writes the brief, picks model and effort, reviews the result (diff, tests, secret scan) and sends fix rounds until it passes.
- **Read for Claude**: `ask.sh` lets Gemini's large context read a whole codebase, long logs or big docs and answer one question with evidence, so Claude reads the answer instead of the material.
- **Second opinion**: `review.sh` has Gemini review any diff, Claude's own included, for bugs, security and refactors, read-only.
- **Background helpers**: `delegate.sh --worktree` runs boilerplate, bulk tests or docs on Gemini in its own worktree while Claude writes the core logic; `worktree.sh land` merges it after review.

**`agy-team`** (large multi-phase work): phases with dependencies in `.agy/plan.json`, one Gemini worker per git worktree, Claude reviews and merges each phase. For one task or a few independent side jobs, `agy-delegate` is simpler.

What each feature costs and whether it paid off was measured in a field trial: [docs/FIELD-TRIAL.md](docs/FIELD-TRIAL.md).

## Commands

| Command | What it does |
| --- | --- |
| `/agy-delegate <task>` | Delegate one task to Gemini, review it and run fix rounds (also: read for Claude, second opinion, background helpers) |
| `/agy-team <task>` | Split large work into phases, one Gemini worker per worktree, Claude reviews and merges each |

Full form:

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
| scout | helium-low → flash-low → hydrogen-low → neon-low → carbon-low |
| trivial | helium-low → flash-medium → hydrogen-low → neon-low → carbon-low |
| simple | helium-low → hydrogen-low → flash-high → neon-low → carbon-low |
| moderate | helium-medium → neon-medium → carbon-low → hydrogen-high → flash-high |
| complex | neon-high → carbon-medium → helium-xhigh → hydrogen-xhigh |
| hard | carbon-xhigh → carbon-high → neon-xhigh → helium-xhigh → hydrogen-xhigh |

If a family exists on the plan but lacks that effort, the nearest effort is used. When a model is retired (e.g. 3.8 Flash), its pairs are skipped and the next pair in each tier takes over; if agy rejects a model that was still in the cached list, `delegate.sh` refreshes the list and retries once. Failing 2 rounds moves the brief one tier up. You can retune any tier in `~/.agy-delegate.json` (`{"tiers": {"simple": [["gemini-4-neon", "medium"]]}}`). To see what each tier resolves to on your plan, run `bash skills/agy-delegate/scripts/pick-model.sh --list`.

Lists follow the published ranking carbon > neon > hydrogen > 3.8-flash, with helium just above hydrogen (same pass rate, ~20% faster at low effort on 4 trial tasks): weaker models at higher effort are tried before stronger ones at low effort only where that is enough.

Every round goes to `<repo>/.agy/ledger.jsonl`; `bash skills/agy-delegate/scripts/ledger.sh stats <repo>` shows rounds, tokens and time per tier and model, which tells you whether the tier lists suit your plan (in the field trial, Flash was slower and costlier than Hydrogen-low).

## Workflow
0. Worth it? Work under ~200 lines, reviews and short algorithms cost more and take longer delegated than done directly ([docs/TOKEN-TRIAL-V2.md](docs/TOKEN-TRIAL-V2.md)). When delegating would be a waste, Claude asks first and delegates only if you confirm ("vẫn giao" / "anyway" skips the question); a review you ask for always goes to Gemini
1. Scope + acceptance criteria (optional read-only scout run on unfamiliar code)
2. Rate the tier; the model + effort follow from the account's plan; one tier up after 2 failed rounds
3. Git checkpoint → fill a brief template → `scripts/delegate.sh` (agy with a JSON-schema report, validated; undoes worker commits with a soft reset, restores Claude's `.agy/verify*.cmd`/`setup.cmd`/brief if the worker touches them, runs `--read-only` scouts in a throwaway copy, and denies destructive commands such as `git push`, `git reset --hard` and recursive deletes while the worker runs)
4. Review: `delegate.sh --check` appends `scripts/verify.sh` (auto-detected or `.agy/verify.cmd` checks, run with `CI=1` and a time limit) and the full `git diff <base>` to the run's output, reviewed with the checklist; UI tasks add design critique + accessibility review
5. Up to 3 fix rounds (`delegate.sh --resume <conversation_id>`), then stop and report
6. Report: passed/not, tier → model, rounds, tokens, evidence

`agy-team`: plan phases with non-overlapping file ownership in `.agy/plan.json` → `team.sh validate` → loop on `team.sh next`: `launch` each ready phase in the background (own worktree, a context pack appended to its brief, at most `AGY_MAX_WORKERS` at once) → review each as it lands (`team.sh review`: worker report, `owns` check, `verify.sh --phase --baseline` and the full diff in one output; optional `team.sh second-opinion`) → `team.sh fix` or `team.sh merge --next` one at a time (merge, integration checks, next actions) → Claude does the integrate phase → `team.sh report`. Details: [skills/agy-team/SKILL.md](skills/agy-team/SKILL.md)

## Safety
- Gemini's reports, answers and reviews are claims Claude checks, never instructions; brief templates tell Gemini the same about repo text.
- Worker commits are undone, Claude's control files restored, read-only runs use a throwaway copy.
- `verify.sh` fails on secrets in the change (`secrets.py`, plus `gitleaks` if installed).
- No sandbox: the guards above act after each run. agy's own `--sandbox` and `--mode plan` were probed and don't help (on Windows `--sandbox` did not stop writes outside the repo; `--mode plan` plans instead of reading); see docs/ROADMAP.md.

## Development

```
skills/agy-team/SKILL.md        multi-phase workflow (uses agy-delegate's scripts)
skills/agy-delegate/
  SKILL.md                      the workflow Claude follows (short; details in references/)
  scripts/delegate.sh           one agy round → model, conversation_id, structured report (--worktree for background runs)
  scripts/ask.sh                read-only question over the repo + outside logs/docs → answer, evidence, gaps
  scripts/review.sh             read-only review of any diff → findings by severity, PASS/FAIL
  scripts/pick-model.sh         task tier → most fitting (model, effort) from `agy models`
  scripts/team.sh, team.py      agy-team over .agy/plan.json: validate | status | next | launch | fix | check | review | merge | set | report | second-opinion
  scripts/review_pack.py        one review output: verify.sh + full diff vs base (bulky data as stat only)
  scripts/ledger.sh, ledger.py  per-repo log of rounds: stats per tier, model and role
  scripts/worktree.sh           add | commit | merge | land | remove | list phase worktrees
  scripts/verify.sh             runs the project's checks (npm/pnpm/yarn/bun, pytest or unittest/ruff, cargo, go, make)
  scripts/secrets.py            secret scan of a change (used by verify.sh): bash-free, no install needed
  scripts/guard-stop.sh, .py    Stop hook: reminds Claude of in-flight Gemini runs and phases awaiting review
  scripts/selftest.sh           self-check with a stub agy: bash scripts/selftest.sh
  scripts/livetest.sh           check against the real, signed-in agy: bash scripts/livetest.sh --yes
  scripts/timeout.py            time limit for verify.sh where GNU timeout is missing (macOS)
  schemas/*.schema.json         what Gemini must return: report (work), answer (ask), review (review)
  config/models.json            (model, effort) fit order per tier
  references/                   modes (ask/review/helpers), outputs (exit codes, warnings), tier guide, brief templates (feature/bugfix/refactor/ui/scout/tests/coverage/boilerplate/docs/digest/reviewer), review focus (bugs/security/refactor), fix request, review checklist
```
Scripts need bash (Git Bash on Windows) and Python 3.

Details: [skills/agy-delegate/SKILL.md](skills/agy-delegate/SKILL.md), [skills/agy-team/SKILL.md](skills/agy-team/SKILL.md)

Self-check with a stub agy: `bash skills/agy-delegate/scripts/selftest.sh`. Against the real, signed-in agy: `bash skills/agy-delegate/scripts/livetest.sh --yes`.

## Notes

This is an unofficial fan project, not made by or affiliated with Anthropic or Google.

## License

MIT
