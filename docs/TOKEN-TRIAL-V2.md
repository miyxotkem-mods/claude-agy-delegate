# Token trial v2: 8 scenarios, Claude alone vs Claude + skill vs Gemini alone

Date: 2026-12-04 · Windows 11 · Claude Code 2.1.332, `claude-opus-5-5` at `--effort high` · agy 1.5.24 ·
plugin agy-delegate 2.4.0 · Google AI Pro plan (models: gemini-4-hydrogen, -neon, -carbon).
Harness, prompts, hidden tests and raw numbers: [token-trial/v2/](token-trial/v2/) (`run.sh`, `score.py`, `results.json`).

Three arms per scenario, same starting repo and the same task text:
- **A**: Claude alone (`claude -p`).
- **B**: Claude + agy-delegate skill (the prompt adds "giao cho Gemini…"). Claude picks the tier; the skill picks
  the model. Both sides are counted.
- **C**: Gemini alone (`agy -p`, no Claude), on the model the skill maps the scenario's tier to. S1 and S8 also ran on
  all three families to see what model and effort change.

Each cell ran once (n = 1), 6 runs in parallel. Quality was checked by script, not by the agents: hidden tests the
agents never saw (S1, S5, S8), mutation testing (S6), required facts in the answer (S3, S4), API coverage (S7).

## Scenarios
| | Task | Kind | Size of the result |
|---|---|---|---|
| S1 | `orders.py`: discount codes, split tax, all-or-nothing stock, cancel + tests | moderate feature | ~230–280 lines |
| S2 | off-by-one in the bulk discount (`>` vs `>=`) | trivial fix | 1 line |
| S3 | question about `delegate.sh` over ~2,800 lines of scripts | codebase read | answer |
| S4 | review `report.py` with 3 planted bugs (eval, pagination, divide by zero) | review | findings |
| S5 | `promotions.py` + `storage.py` + `cli.py` (rules engine, JSON store, argparse CLI) + 3 test files | large multi-file feature | ~700 lines |
| S6 | thorough unit tests for existing code, no code changes | bulk tests | ~300–500 lines |
| S7 | `docs/API.md` for the whole package | docs | ~350–500 lines |
| S8 | exact min-cost bin packing (`shipping.py`), ≤ 12 items in < 3 s | hard algorithm | ~250 lines |

## Results: Claude side (A vs B) and Gemini tokens
Claude cost is the CLI's own `total_cost_usd` (API prices). Gemini tokens are agy's `total_tokens` (input + output,
thinking included in output; cache reads not counted in the total). Every run passed its check unless noted.

| | A: Claude alone | B: Claude + skill | Δ Claude cost | B: Claude output tok (A → B) | B: tier → model (chosen by Claude/skill) | B: Gemini tok | Time A → B |
|---|---|---|---|---|---|---|---|
| S1 | $0.495 | $0.440 | **−11%** | 6,443 → 3,027 | moderate → neon-medium | 49.5k | 69 → 152 s |
| S2 | $0.325 | $0.404 | +24% | 1,054 → 2,344 | trivial → hydrogen-low | 25.8k | 26 → 57 s |
| S3 | $0.423 | $0.413 | −2% | 2,491 → 2,606 | scout → hydrogen-low | 33.5k | 36 → 69 s |
| S4 | $0.336 | $0.389 | +16% | 1,900 → 1,881 | moderate → neon-medium | 56.5k | 32 → 99 s |
| S5 | $0.756 | $0.543 | **−28%** | 14,989 → 4,418 | moderate → neon-medium | 67.5k | 133 → 244 s |
| S6 | $0.567 | $0.483 | **−15%** | 9,759 → 4,005 | simple → hydrogen-low | 35.7k | 100 → 112 s |
| S7 | $0.522 | $0.492 | −6% | 7,664 → 3,765 | simple → hydrogen-low | 35.9k | 72 → 96 s |
| S8 | $0.427 | $0.475 | +11% | 5,429 → 3,732 | moderate → neon-medium | 45.2k | 51 → 201 s |
| **Σ** | **$3.851** | **$3.639** | **−5.5%** | 49.7k → 25.8k (−48%) | | 350k | 519 → 1,030 s |

Cache reads (the cost that eats the saving): A 2.19M, B 2.64M tokens in total. B needs more turns in 5 of 8 scenarios
(load the skill, write the brief, run the script, verify, read the diff), and every turn re-reads the context.

Quality A vs B: all 16 runs passed. Differences: Claude alone wrote more tests of its own (S5: 41 vs 26, S6: 79 vs
36; S6 mutation score 14/14 vs 13/14). The B run of S6 missed one mutant (`self.stock = dict(stock)` aliasing).

## Results: Gemini alone (C), and what model and effort change
| | Model (effort) | Gemini tok (in / out / of which thinking) | Cache read | Time | Check |
|---|---|---|---|---|---|
| S1 | hydrogen-low | 39.7k (35.1k / 4.6k / 1.4k) | 102k | 35 s | hidden 8/8 |
| S1 | **neon-medium** (skill's pick) | 77.4k (67.4k / 10.0k / 6.2k) | 136k | 103 s | hidden 8/8 |
| S1 | carbon-high | 112.0k (79.5k / 32.5k / 25.7k) | 543k | 486 s | hidden 8/8 |
| S2 | hydrogen-low | 32.2k (31.4k / 0.8k / 0.2k) | 92k | 23 s | 4/4 |
| S3 | hydrogen-low | 28.8k (27.5k / 1.3k / 0.2k) | 55k | 17 s | facts 3/3 |
| S4 | neon-medium | 43.9k (37.4k / 6.5k / 3.3k) | 152k | 92 s | bugs 3/3 |
| S5 | neon-high | 69.8k (50.2k / 19.7k / 10.7k) | 190k | 187 s | hidden 12/12 |
| S6 | hydrogen-low | 30.3k (26.8k / 3.5k / 0.9k) | 61k | 26 s | mutants 14/14 |
| S7 | hydrogen-low | 31.4k (28.0k / 3.4k / 0.4k) | 57k | 23 s | names 14/14 |
| S8 | hydrogen-low | 34.5k (30.2k / 4.4k / 1.8k) | 80k | 32 s | hidden 5/5 |
| S8 | neon-high | 76.2k (56.7k / 19.5k / 14.8k) | 298k | 230 s | hidden 5/5 |
| S8 | **carbon-high** (skill's pick for `hard`) | 132.0k (97.2k / 34.8k / 26.9k) | 760k | 521 s | hidden 5/5 |

Gemini alone passed every check and used about as many Gemini tokens as the B arm's worker did, with no Claude cost.

## What the numbers say
- **Overall the skill saved 5.5% of Claude's cost** across these 8 tasks. That is within run-to-run noise at n = 1.
  Claude's output tokens halved (−48%), but more turns and cache reads ate most of that.
- **It saves on tasks where Gemini writes a lot of text**: S5 (~700 lines, −28%), S6 (bulk tests, −15%), S1 (−11%),
  S7 (docs, −6%). The saving grows with the size of the output, as the first trial predicted.
- **It costs more on small or think-heavy tasks**: S2 trivial fix (+24%), S4 review (+16%), S8 (+11%: short code,
  hard thinking, and Claude still checks it). S3 (read) broke even.
- **B is about 2× slower** (1,030 s vs 519 s over all 8).
- **Model choice changed Gemini's cost, not the result.** On S1 and S8, hydrogen-low, neon and carbon-high all
  passed the hidden tests. Carbon-high used 3–4× the tokens (most of it thinking) and 14–16× the time of
  hydrogen-low. On these tasks the cheapest model was enough; the tests did not separate the models.
- **Claude rated low**: it sent S5 and S8 as `moderate` (neon-medium), not `complex`/`hard`. The tier guide says
  "when torn, pick the lower", and here that was right: lower tiers passed.

## Limits
n = 1 per cell; differences under ~20% are noise. The tasks are small to medium (largest ~700 lines); the earlier
sprint estimate (~1,460 lines, −15–45%) is not re-measured here. Claude cost is at API prices; on a subscription
the comparable figure is the usage-limit share. Gemini tokens are free on a flat agy plan but count against its
quota. The checks show pass/fail; they do not rate code style or test depth beyond the mutation score.

## Follow-up: the "Step 0 — Worth it?" check
After this trial, `skills/agy-delegate/SKILL.md` got a Step 0: estimate the lines Gemini would write and do work
under ~200 lines directly, saying so in one line. Re-runs with this checkout of the plugin (`PLUGIN_DIR=…`):

| Run | Prompt | Delegated? | Claude cost | Check |
|---|---|---|---|---|
| S2 B, first wording | names the skill and its scripts | yes ("small, but you asked for Gemini") | $0.399 | 5/5 |
| S2 B, clarified wording | same | yes, again | $0.405 | 4/4 |
| **S2 N** | only "Giao cho Gemini làm việc này." | **no: fixed it directly, said why** | **$0.352** (B: $0.404, A: $0.325) | 4/4 |
| **S5 N** | same | yes (moderate → neon-medium) | $0.680 (A: $0.756) | hidden 12/12 |

- A prompt that tells Claude to use the skill and run its scripts is a direct instruction, and Claude follows it
  over the skill's own advice. That is the right order: the check only applies to a plain request for Gemini.
- With a plain request the check works both ways: the 1-line fix stayed with Claude (−13% vs delegating), the
  ~700-line feature was still delegated.
- S5 N cost more than S5 B ($0.68 vs $0.54): without the "foreground" line Claude ran `delegate.sh` in the
  background as SKILL.md says, and the waiting and notification turns re-read the context (617k cache reads vs
  270k). n = 1, but worth watching.

## How to re-run
```bash
cd docs/token-trial/v2
export RUNS=/some/scratch/dir
xargs -P 6 -L 1 bash run.sh < jobs.txt      # 28 runs; watch: powershell -File watch.ps1 $RUNS
python score.py "$RUNS"                     # table + $RUNS/results.json
```
