---
name: agy-delegate
description: Use when the user hands over a coding task and wants Claude as the brain — plan, delegate execution to Gemini 4 Hydrogen via the `agy` CLI, then review and request fixes until it passes. Triggers - "/agy-delegate", "delegate to agy", "let Gemini do it", "giao agy", "giao cho Gemini", "để Gemini làm".
---

# Claude orchestrates, Gemini (agy) executes

Claude does NOT write the main code. Claude: understand the task → write the brief → delegate to agy → review → send fixes → report.
Exception: a small leftover bug after the last fix round (≤ 5 lines) Claude fixes itself and says so in the report.

Language: report to the user in the user's language; write briefs and fix requests to agy in English.

Working with other skills:
- When this skill is invoked, execution goes through agy, NOT through subagents (`superpowers:subagent-driven-development`, `executing-plans`). Use `superpowers:brainstorming` only when the task is genuinely ambiguous; a clear task goes straight to Step 1.
- Repo has `graphify-out/` → in Step 1 use `graphify query` to find relevant files; after the review passes run `graphify update .`.
- Ponytail/verification still apply to the review (minimal diff, evidence before claiming a pass).

UI tasks (pages, components, styles, animation):
- Step 1: Claude uses `impeccable` to settle the design direction and writes it into the brief's "Context" section.
- Step 3: the brief always includes `Use the impeccable skill when writing UI code.` (Gemini has this skill). If a skill only Claude has is needed → write `Read and follow: $HOME/.claude/skills/<name>/SKILL.md` (expanded to an absolute path) and add `--add-dir "$HOME/.claude/skills"`.
- Step 4: besides tests/diff, Claude runs `design:design-critique` and `design:accessibility-review` on the result (view the real page with Claude Browser/Playwright, mobile and desktop). Critical/high findings from these = NOT PASSED, go into the fix round.

## Step 1 — Understand and fix scope
- Read the relevant code. List files to be touched and the project's test/build/lint commands.
- Write **acceptance criteria** that can be verified (which command gives which result, what behavior).
- Ambiguous on a point that changes the outcome → ask the user once, briefly. Otherwise decide with sensible defaults.
- Large task → split into small, independent briefs and delegate them in order.

## Step 2 — Pick effort (Claude decides)
| Effort | Model | When |
|---|---|---|
| low | `gemini-4-hydrogen-low` | renames, text/config edits, boilerplate, one simple file |
| medium | `gemini-4-hydrogen-medium` | one clear feature/bug, 1–3 files |
| high | `gemini-4-hydrogen-high` | multi-file feature, hard-to-reproduce bug, needs data-flow understanding |
| xhigh | `gemini-4-hydrogen-xhigh` | architecture design, hard algorithms, large refactors |

Escalation: the same brief fails 2 fix rounds → raise effort one level for the next round.

## Step 3 — Checkpoint, then delegate
Before delegating: clean `git status`, or `git stash`/WIP commit so the diff stays separate (not a git repo: copy the folder to the scratchpad).

Write the brief to `.agy/brief-<name>.md` (don't put a long brief in a shell argument), using this template:

```
# Task
<1–3 sentences: what and why>

# Context
- Root directory: <path>
- Relevant files: <list + role of each>
- Conventions to follow: <style, existing patterns, helpers to reuse>

# Requirements
1. ...
2. ...

# Do NOT
- Edit files outside the list above unless required (if so, explain why in the report)
- Add dependencies, change public APIs, delete tests
- Commit or push

# Acceptance criteria
- [ ] `<test command>` passes
- [ ] <specific behavior>

# Report when done
List: files changed, commands run + results, anything you are unsure about.
```

Run (in Bash, `run_in_background: true` if it may take > 2 minutes):

```bash
agy -p "$(cat .agy/brief-<name>.md)" \
  --model gemini-4-hydrogen-<effort> \
  --mode auto \
  --output-format json \
  --print-timeout 30m \
  --add-dir "<repo path>" \
  > .agy/run-<name>-1.json
```

- Take the conversation ID from the JSON output (if present) to send fix rounds to the same conversation.
- `--mode auto` lets agy run tests itself; for stricter control use `--mode accept-edits` (file edits only).
- Do not use `--dangerously-skip-permissions` unless the user explicitly allows it.
- Add `.agy/` to `.gitignore` if missing.

## Step 4 — Review (Claude does it, does NOT trust Gemini's report)
1. `git diff --stat` + read the whole diff.
2. Re-run the project's test/build/lint yourself.
3. Check each acceptance criterion: pass / fail + evidence.
4. Look for: out-of-scope edits, unneeded code, new dependencies, deleted/skipped tests, secrets, dropped error handling, edge cases.
5. Gemini says "tests pass" but Claude's run fails → treat as a serious defect and call it out.

## Step 5 — Fix rounds (max 3 per brief)
Send to the same conversation:

```bash
agy -r <conversation-id> -p "$(cat .agy/fix-<name>-<n>.md)" \
  --model gemini-4-hydrogen-<effort> --mode auto --output-format json \
  --add-dir "<repo path>" > .agy/run-<name>-<n+1>.json
```
(No ID available and no other agy run in progress → use `-c` instead of `-r <id>`.)

Fix request template — specific, with evidence, never vague:
```
Review round <n>: NOT PASSED.
Must fix:
1. <file:line> — <what is wrong> — evidence: <command output / diff excerpt>
   Expected: <what correct looks like>
2. ...
Keep as is: <parts that are correct, do not touch>
After fixing, re-run: <command> and report the result.
```

Still failing after 3 rounds → stop, save the `git diff`, tell the user: what is still wrong, and a proposal (Claude fixes it / raise effort / change approach).

## Step 6 — Report to the user
- Result: PASSED / NOT PASSED.
- Effort used, number of fix rounds.
- Summary of changes (file + one line each).
- Review evidence: commands run + results.
- Anything Claude fixed itself, and remaining risks.
- Do not commit unless the user asks.
