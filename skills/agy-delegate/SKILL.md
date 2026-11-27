---
name: agy-delegate
description: Use ONLY when the user explicitly asks to hand work to Gemini / agy, or for Claude to orchestrate while Gemini executes — then Claude plans, delegates via the `agy` CLI, reviews and requests fixes until it passes. Triggers - "/agy-delegate", "delegate to agy", "let Gemini do it", "giao agy", "giao cho Gemini", "để Gemini làm". Do NOT use for ordinary coding requests that don't mention agy or Gemini; Claude does those itself.
---

# Claude commands, Gemini (agy) executes

Claude does NOT write the main code. Claude: scope → brief → `delegate.sh` → `verify.sh` + review → fix rounds → report.
Exception: a leftover bug after the last round (≤ 5 lines) Claude fixes itself and says so.

- Language: report to the user in the user's language; write briefs and fix requests to agy in English.
- `SKILL_DIR` below = this skill's base directory (shown when the skill loads). Run scripts with the Bash tool.
- Execution goes through agy, NOT subagents (`subagent-driven-development`, `executing-plans`). Use `brainstorming` only when the task is genuinely ambiguous.
- Repo has `graphify-out/` → use `graphify query` in Step 1, `graphify update .` after the review passes.

## Step 1 — Scope
- Read the relevant code. List files to touch and callers affected.
- Write verifiable acceptance criteria.
- Ambiguous on a point that changes the outcome → ask the user once, briefly. Otherwise decide.
- Large task → split into small independent briefs, run them one after another.
- UI task → settle the design direction with `impeccable` first.

## Step 2 — Tier (→ model + effort)
Rate the brief with `SKILL_DIR/references/tier-guide.md`: `scout | trivial | simple | moderate | complex | hard` (when torn: the lower one).
`delegate.sh` turns the tier into the most fitting (model, effort) the user's plan offers — cheapest pair that is enough, not the strongest: `pick-model.sh` reads `agy models` (cached 1h) and takes the first pair from that tier's list in `SKILL_DIR/config/models.json` (e.g. Flash for trivial work, Hydrogen-high for complex). Users can retune tiers in `~/.agy-delegate.json`; `--model <id>` forces a model only if the user asks. `pick-model.sh --list` shows what each tier resolves to on this plan.

## Step 3 — Checkpoint and delegate
1. Clean `git status`, or `git stash` / WIP commit, so the diff is separable. Ensure `.agy/` is in `.gitignore`.
2. Copy the matching template from `SKILL_DIR/references/briefs/` (`feature`, `bugfix`, `refactor`, `ui`), fill it in, save as `<repo>/.agy/brief-<name>.md`.
   Need a skill only Claude has → add `Read and follow: <absolute path>/SKILL.md` to the brief.
3. Run (use `run_in_background: true`; you are notified when it finishes):
   ```bash
   bash "SKILL_DIR/scripts/delegate.sh" --repo "<repo>" --name <name> \
     --brief "<repo>/.agy/brief-<name>.md" --tier <tier>
   ```
   Prints `model=…`, `conversation_id=…`, `agy_status=…`, and `report={json}` (status, files_changed, commands_run, out_of_scope_edits, unsure, summary).
   Exit 2 = agy failed or timed out, 3 = no structured report: read `.agy/run-<name>-<n>.err`/`.json`, retry once, then report to the user.
   Add `--edits-only` when Gemini must not run commands.
   Unfamiliar codebase → first a read-only scout run: `--tier scout --edits-only` with `SKILL_DIR/references/briefs/scout.md`, then write the build brief from its map.

## Parallel mode (big tasks with independent phases)
Several workers at once, each in its own git worktree, Claude reviews each phase as soon as it finishes and merges them one by one. Follow `SKILL_DIR/references/parallel.md` (plan.json, file ownership, `scripts/worktree.sh add|commit|merge|remove`). Use it only when ≥ 2 phases can truly run at the same time without touching the same files.

## Step 4 — Review (never trust the report alone)
```bash
bash "SKILL_DIR/scripts/verify.sh" "<repo>"
```
Exit 0 all PASS · 1 a FAIL (output tail included) · 4 nothing detected → write the project's check commands to `<repo>/.agy/verify.cmd`, one per line, and re-run.
Then follow `SKILL_DIR/references/review-checklist.md` (diff vs `files_changed`, scope, tests, UI design + accessibility review).

## Step 5 — Fix rounds (max 3 per brief)
Write `<repo>/.agy/fix-<name>-<n>.md` from `SKILL_DIR/references/fix-request.md` — specific, with evidence. Then:
```bash
bash "SKILL_DIR/scripts/delegate.sh" --repo "<repo>" --name <name> --round <n+1> \
  --resume <conversation_id> --brief "<repo>/.agy/fix-<name>-<n>.md" --tier <tier>
```
Failed 2 rounds → one tier up. Still failing after 3 → stop, keep the diff, tell the user what is wrong and propose: Claude fixes it / higher tier / different approach.

## Step 6 — Report to the user
- PASSED / NOT PASSED; tier → model; rounds; tokens from the `agy_status` lines (per phase in parallel mode).
- Changes: file + one line each.
- Evidence: `verify.sh` output.
- What Claude fixed itself; remaining risks.
- Do not commit unless the user asks.
