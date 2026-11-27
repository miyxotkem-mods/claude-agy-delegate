# claude-agy-delegate

A Claude Code skill where Claude is the brain: it writes the brief, delegates to **Gemini 4 Hydrogen** via the `agy` CLI, picks the effort (low → xhigh) itself, reviews the result (diff, tests, design review) and sends fix rounds until it passes.

Tasks can be given in any language (e.g. Vietnamese); Claude reports back in that language and writes briefs to agy in English.

## Requirements
- Claude Code
- `agy` (Antigravity CLI), signed in, with `gemini-4-hydrogen-*` models (`agy models`)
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

## Workflow
1. Scope + acceptance criteria
2. Pick effort (`gemini-4-hydrogen-low|medium|high|xhigh`), escalate after 2 failed rounds
3. Git checkpoint → fill a brief template → `scripts/delegate.sh` (agy with a JSON-schema report)
4. Review: `scripts/verify.sh` (auto-detected or `.agy/verify.cmd` checks) + diff checklist; UI tasks add design critique + accessibility review
5. Up to 3 fix rounds (`delegate.sh --resume <conversation_id>`), then stop and report
6. Report: passed/not, effort, rounds, tokens, evidence

## Layout
```
skills/agy-delegate/
  SKILL.md                      the workflow Claude follows
  scripts/delegate.sh           one agy round → conversation_id + structured report
  scripts/verify.sh             runs the project's checks (npm/pnpm/yarn/bun, pytest/ruff, cargo, go, make)
  scripts/selftest.sh           self-check with a stub agy: bash scripts/selftest.sh
  schemas/report.schema.json    report Gemini must return
  references/                   effort guide, brief templates (feature/bugfix/refactor/ui), fix request, review checklist
```
Scripts need bash (Git Bash on Windows) and Python 3.

Details: [skills/agy-delegate/SKILL.md](skills/agy-delegate/SKILL.md)
