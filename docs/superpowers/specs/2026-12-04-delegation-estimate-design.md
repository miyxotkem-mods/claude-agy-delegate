# Design: "worth delegating?" check before a delegation

## Intent
When the user asks Gemini to do something, Claude first estimates whether delegating is cheaper for Claude than
doing it directly, using the numbers from `docs/TOKEN-TRIAL-V2.md`. If it is not, Claude says so in one line and
does the work itself. Goal: stop paying the fixed delegation overhead on work too small to earn it back.

## Goals / non-goals
- Goal: a concrete rule by kind of work and expected size, with the estimated Claude-cost difference to quote.
- Goal: the check runs only after the user has involved Gemini (the skill's trigger is unchanged).
- Non-goal: proactive suggestions on tasks that do not mention Gemini (option 3, rejected: the skill would load in
  every session).
- Anti-goal: a check that itself costs Claude a call. Each call re-reads the whole context (~$0.05 here), about
  half the overhead it is meant to avoid.

## Approaches
1. **Rule inside the skill, used when the user asks Gemini** (picked by the user).
2. A standalone command the user runs to ask (not picked).
3. Claude suggests on every task, Gemini mentioned or not (not picked: always-loaded cost).

Within approach 1, my call: a lookup table in `SKILL.md`, not a script. A script would add a Bash call per
delegation; the table costs nothing extra to apply.

## Design
- Replace the "Worth it only for volume" paragraph in `skills/agy-delegate/SKILL.md` with a **Step 0 — Worth it?**
  and a short table (kind × expected lines Gemini would write → delegate or do it directly, with the measured
  Claude-cost difference):
  | Kind | Delegate when | Measured (v2) |
  |---|---|---|
  | feature, bulk tests, docs | ≥ ~200 lines to write | 250–700 lines: −6% to −28% |
  | fix or change | ≥ ~200 lines; smaller → directly | 1 line: +24% |
  | short but hard (algorithm, concurrency) | ≥ ~200 lines, like the rest | ~250 lines: no saving (+11%, within noise) |
  | read a lot (`ask.sh`) | material Claude would otherwise read in full | break-even (−2%) |
  | review (`review.sh`) | only as a second opinion: costs more | +16% |
- When the table says "directly": one line in the user's language with the size estimate and the expected
  difference, then Claude does it itself. Example: "Việc này ~10 dòng; Claude tự làm rẻ hơn ~25%, nên tôi làm luôn
  (nói 'vẫn giao' nếu muốn Gemini làm)."
- Exceptions, delegate anyway: the user insists ("vẫn giao", "Gemini must", "anyway"); Background helpers, where
  the point is parallel time, not cost; Second opinion, where the point is a second model (say it costs more).
- Same short rule in `skills/agy-team/SKILL.md` if it has a matching paragraph (phases under ~200 lines: Claude
  does them inline).
- `README.md`: one line under Workflow pointing to the check and `docs/TOKEN-TRIAL-V2.md`.

## Verification
Re-run the v2 harness for S2 B (1-line fix: expect Claude does it directly, no `.agy/ledger.jsonl`) and S5 B
(~700 lines: expect it still delegates). Compare Claude cost with the v2 numbers.

## Left to the builder
Exact wording in SKILL.md, kept short (the skill is loaded every time it triggers).
