# "Worth delegating?" check Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Before delegating, Claude checks a size/kind table and does small work itself, saying so in one line.

**Architecture:** Prose rule only (no script: a script costs one Claude call per delegation). A Step 0 in the
agy-delegate skill, one matching line in agy-team's phase planning, one README line. Verified by re-running two
scenarios of the v2 token-trial harness.

**Tech Stack:** Markdown skill files; bash + Python trial harness (`docs/token-trial/v2/`).

**Spec:** `docs/superpowers/specs/2026-12-04-delegation-estimate-design.md`

## Global Constraints
- Threshold ~200 lines Gemini would write, for every kind of code work (algorithms included).
- The check runs only after the user involves Gemini; the skill description (trigger) is unchanged.
- Exceptions that delegate anyway: user insists ("vẫn giao", "anyway", "Gemini must"); Background helpers;
  Second opinion (say it costs more).
- Keep SKILL.md short: it is loaded on every trigger.

## Review Focus
- User insists on Gemini for a 1-line fix → must still delegate (exception honoured).
- `review.sh` request → still runs, with one line that it costs more (not refused).
- `ask.sh` on a huge log outside the repo → delegate (reading it would cost Claude more).
- A big task split into small phases (agy-team) → judge the whole phase list, not each 50-line phase alone
  inside a team plan already approved; only phases < ~200 lines become `tier: "claude"`.
- Unclear size → estimate from the files to touch; when torn, delegate (the user asked for Gemini).

---

### Task 1: Step 0 in agy-delegate

**Files:** Modify `skills/agy-delegate/SKILL.md` (replace the "**Worth it only for volume.**" paragraph).

- [ ] Replace the paragraph with "## Step 0 — Worth it?": the 5-row table from the spec (kind, delegate when,
      measured v2), the one-line message format, the three exceptions, pointer to `docs/TOKEN-TRIAL-V2.md`.
- [ ] Keep the existing "Keep calls few" sentence.
- [ ] Check: `grep -n "Step 0" skills/agy-delegate/SKILL.md` finds it; file grows by < 1,200 bytes.

### Task 2: agy-team and README

**Files:** Modify `skills/agy-team/SKILL.md` (§1 bullet list), `README.md` (Workflow list).

- [ ] agy-team §1: add bullet "A phase that writes under ~200 lines: `tier: "claude"`; delegation would cost
      Claude more (agy-delegate Step 0)."
- [ ] README Workflow: insert step "0. Worth it? small work (< ~200 lines), reviews and short algorithms are
      cheaper for Claude directly; see docs/TOKEN-TRIAL-V2.md".

### Task 3: Verify with the trial harness

- [ ] Run `RUNS=<scratch>/verify bash docs/token-trial/v2/run.sh s2 B` and `... s5 B` in parallel.
      The harness uses the installed plugin, so run with `--plugin-dir` pointing to this worktree's plugin root,
      or confirm the installed copy is this checkout.
- [ ] Expected: s2 B has no `.agy/ledger.jsonl` and the result mentions doing it directly; Claude cost close to
      s2 A ($0.325). s5 B has a ledger row (delegated) and passes hidden tests.
- [ ] Add a "Step 0 check" section with both numbers to `docs/TOKEN-TRIAL-V2.md`; commit.
