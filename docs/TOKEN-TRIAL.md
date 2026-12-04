# Token trial: does agy-delegate save Claude tokens?

Date: 2026-12-04 · Windows 11 · Claude Code 2.1.332, `claude-opus-5-5` · agy 1.5.23 · plugin agy-delegate 2.3.0 (installed copy).
Each scenario ran twice from the same starting repo with `claude -p --output-format json`:
**A** = Claude does it alone; **B** = the same prompt, plus "use Gemini / agy-delegate".
Both arms load the same plugins and hooks. Each scenario ran **once per arm (n = 1)**, and all runs went in parallel.
Harness, prompts and raw numbers: [token-trial/](token-trial/).

## Scenarios
| | Task | Starting repo |
|---|---|---|
| S1 | Moderate feature: `shop/orders.py` (discount codes, split tax, all-or-nothing stock, cancel) plus tests | small `shop` library, ~100 lines |
| S2 | Trivial fix: off-by-one in the bulk discount (`>` instead of `>=`) | same, failing test |
| S3 | Read: "what does delegate.sh do when a worker touches `.agy/verify*.cmd`?" (`ask.sh`) | copy of `skills/` (~2,800 lines of scripts) |
| S4 | Review: new `shop/report.py` with 3 planted bugs (`eval`, page off-by-one, divide by zero) (`review.sh`) | same `shop` |

## Results (Claude side, from the CLI's own `total_cost_usd` and `modelUsage`)
| | Arm | Claude cost | Output tok | Cache read | Cache write | Turns | Time | Gemini tok | Result |
|---|---|---|---|---|---|---|---|---|---|
| S1 | A | $0.543 | 9,310 | 203k | 40k | 5 | 96 s | – | own + hidden tests OK |
| S1 | B | $0.530 | 4,256 | 528k | 42k | 10 | 172 s | 61.6k | own + hidden tests OK, 1 round |
| S2 | A | $0.313 | 1,179 | 246k | 30k | 8 | 19 s | – | OK |
| S2 | B | $0.407 | 2,229 | 389k | 36k | 8 | 85 s | 28.3k | OK, plus 1 extra test |
| S3 | A | $0.483 | 3,303 | 282k | 45k | 6 | 50 s | – | correct, cited lines |
| S3 | B | $0.475 | 3,111 | 459k | 40k | 9 | 89 s | 26.3k | correct; Claude checked each cited line and added 2 details Gemini missed |
| S4 | A | $0.316 | 1,503 | 199k | 31k | 4 | 36 s | – | 3/3 planted bugs (+ KeyError) |
| S4 | B | $0.384 | 2,083 | 266k | 36k | 7 | 105 s | 41.7k | 3/3 planted bugs + 2 real extras (bulk discount ignored in the average, generator input) |
| **Σ** | A | **$1.655** | | | | | 201 s | – | |
| **Σ** | B | **$1.796 (+8.5%)** | | | | | 451 s | 158k | |

## What the numbers say
- **Claude's cost did not go down.** S1 and S3 broke even (−2%). S2 and S4 cost more (+30%, +22%). In total B cost 8.5% more, plus ~158k Gemini tokens and about 2.2× the wall time.
- **Output tokens did drop where Gemini writes the code.** In S1 Claude's output fell 54% (9.3k → 4.3k), because Gemini wrote the ~290 lines.
- **More turns ate that saving.** B needs more turns: load the skill, write the brief, run the script, run verify, read the diff. Every turn re-reads the cached context, so cache reads went up 1.6–2.6×. Cache reads are cheap per token, but at this volume they cancel the output saving.
- **The overhead is roughly fixed and the saving grows with code size.** It is about 3–5 extra turns and ~150–300k cache reads per delegation. That suggests delegation pays off only when Gemini writes much more than ~300 lines per brief. This is an inference from one point (S1), not measured.
- **Small fixes and reviews never save Claude tokens.** Claude still reads and checks everything, which is by design. In S4, B bought better coverage (2 extra real findings) for +$0.07, not lower cost.
- **The default verify step stumbled.** It tried `pytest` here (not installed) and Claude had to write `.agy/verify.cmd` (S1, S2). That is an avoidable extra turn.

## Limits
n = 1 per cell. LLM runs vary run to run, so differences under ~20% are noise. The tasks are small (the largest wrote ~300 lines). The runs were parallel, so times are rough. Costs are what the CLI reports at API prices; on a subscription the comparable figure is the usage-limit share, which these numbers track only roughly.

## Field data: a real project sprint (claudie, Sprint 2, agy-team)
A real session rather than a synthetic one. Sprint 2 of the `claudie` iOS camera app (Swift, built through WSL with
`swift test` + `xtool dev build`) ran as an agy-team plan with 7 phases (T-12 … T-18). Six phases went to Gemini
workers, one LUT-generation phase Claude did itself, and there was 1 fix round (T-13). Measured from the session
transcript (`transcript_cost.py`; the price per token class is fitted from this trial's own CLI costs with 0% error:
$4 input, $20 output, $0.20 cache read, $8 cache write per Mtok) and from `.agy/ledger.jsonl`.

| Measured | Value |
|---|---|
| Code merged from workers | ~1,460 lines added in 21 files (excluding 72k lines of generated LUT data) |
| Claude | **$9.58**: 121 API calls, 91.6k output, 23.1M cache read, 0.39M cache write; average context ~194k tokens per call |
| Claude, cost by part | cache read $4.63 · cache write $3.12 · output $1.83 |
| Gemini | 810k tokens in 7 runs, ~35 min of worker time (T-13 and T-14 ran in parallel) |
| Time | active ~1.3 h (gaps over 5 min not counted); wall 12.3 h with the user away overnight |

Where Claude's $9.58 went (`transcript_split.py`, by the tools each call used):

| Activity | Calls | Cost | Share |
|---|---|---|---|
| Delegation bookkeeping: plan, briefs (~33 KB ≈ 8k tok), `team.sh`, fixes, merges | 40 | $4.33 | 45% |
| Reading, building, git, other | 43 | $2.84 | 30% |
| Answers and summaries (text only) | 29 | $1.58 | 17% |
| Claude's own edits (T-17 LUT phase, small fixes) | 8 | $0.79 | 8% |

### Estimate: the same sprint with Claude alone (not measured)
- Keep the $5.25 of non-delegation work.
- Keep ~10 of the 40 bookkeeping calls as plain planning (~$1.1).
- Add 50–90 calls to write ~1,460 lines in 21 files and run the Swift build/test loop. That is ~1 call per file plus 2–4 build or test runs per task with fixes; T-13 needed a fix round even with Gemini. At $0.09–0.12 per call the context is larger than now, because Claude would hold the code and the build logs that stayed inside Gemini. Add ~30k output tokens for the code (~$0.6).
- Result: **≈ $11–17 for Claude alone vs $9.58 measured**. Delegation probably saved roughly **$1.5–7 (≈15–45%) of Claude cost**, paid for with 810k Gemini tokens. Those are free on a flat agy plan and not priced here.
- **Time: about even.** Claude alone saves the ~35 min of worker runs and the 40 bookkeeping calls. It adds 50–90 calls at the session's average of ~38 s each (tool time included). That gives ≈ 1.0–1.5 h vs ~1.3 h measured. Parallel workers saved little, because only T-13 and T-14 overlapped.

This agrees with the synthetic trial. At ~300 lines (S1) delegation broke even; at ~1,460 lines across 7 phases it likely saves Claude cost. The biggest lever left is the bookkeeping itself: 45% of Claude's spend, mostly because each of those 40 calls re-reads a ~194k-token context. Fewer, batched `team.sh` steps or a compaction before the phase loop would cut it.

Limits: one sprint, no Claude-alone run of the same work. The counterfactual rests on assumed call counts and per-call cost. A real check would replay Sprint 2 from commit `0dd4b6b` with Claude alone, using the same briefs as the spec.

## Verdict
For token savings alone: **not promising at this task size**. The skill is break-even on a moderate feature and on a big read, and more expensive on small fixes and reviews. Its real value in this trial was quality (an independent review found 2 more real issues), not cost. On a real multi-phase sprint (~1,460 lines, Sprint 2 above) the estimate points to a ~15–45% Claude-cost saving at about the same time. That is an estimate, not a measured A/B; replaying the sprint with Claude alone would settle it.
