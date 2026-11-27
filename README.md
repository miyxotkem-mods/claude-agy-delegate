# claude-agy-delegate

A Claude Code skill where Claude is the brain: it writes the brief, delegates to Gemini via the `agy` CLI, picks the model and effort itself, reviews the result (diff, tests, design review) and sends fix rounds until it passes. Big tasks run as parallel phases, one Gemini worker per git worktree, each reviewed by Claude as it lands.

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
`scripts/pick-model.sh` reads `agy models` (cached 1h) and takes the first family in `config/models.json` the account has, at the nearest available effort:

| Role | Default order |
|---|---|
| `build` (writes code) | gemini-4-hydrogen → gemini-4-carbon → gemini-4-neon → gemini-3.8-pro → gemini-3.8-flash |
| `scout` (read-only mapping) | gemini-3.8-flash → gemini-4-neon → gemini-4-carbon → gemini-4-hydrogen |

Override with `~/.agy-delegate.json` (`{"build": [...], "scout": [...]}`) or `AGY_DELEGATE_BUILD` / `AGY_DELEGATE_SCOUT` (comma lists). See what your account has: `bash skills/agy-delegate/scripts/pick-model.sh --list`.

## Workflow
1. Scope + acceptance criteria (optional read-only scout run on unfamiliar code)
2. Pick effort (low → xhigh); the model follows from the account's plan; escalate after 2 failed rounds
3. Git checkpoint → fill a brief template → `scripts/delegate.sh` (agy with a JSON-schema report)
4. Review: `scripts/verify.sh` (auto-detected or `.agy/verify.cmd` checks) + diff checklist; UI tasks add design critique + accessibility review
5. Up to 3 fix rounds (`delegate.sh --resume <conversation_id>`), then stop and report
6. Report: passed/not, model, effort, rounds, tokens, evidence

Parallel mode (big tasks): plan phases with non-overlapping file ownership in `.agy/plan.json` → `worktree.sh add` per phase → run workers in the background → review each with `verify.sh --phase` as it finishes → `worktree.sh commit` + `merge` one at a time (conflicts abort cleanly, exit 5) → full verify → Claude integrates shared files. Details: [references/parallel.md](skills/agy-delegate/references/parallel.md)

## Layout
```
skills/agy-delegate/
  SKILL.md                      the workflow Claude follows
  scripts/delegate.sh           one agy round → model, conversation_id, structured report
  scripts/pick-model.sh         best model for role + effort from `agy models`
  scripts/worktree.sh           add | commit | merge | remove | list phase worktrees
  scripts/verify.sh             runs the project's checks (npm/pnpm/yarn/bun, pytest/ruff, cargo, go, make)
  scripts/selftest.sh           self-check with a stub agy: bash scripts/selftest.sh
  schemas/report.schema.json    report Gemini must return
  config/models.json            default model family order per role
  references/                   effort guide, parallel mode, brief templates (feature/bugfix/refactor/ui/scout), fix request, review checklist
```
Scripts need bash (Git Bash on Windows) and Python 3.

Details: [skills/agy-delegate/SKILL.md](skills/agy-delegate/SKILL.md)
