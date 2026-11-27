# Parallel mode: several Gemini workers, Claude reviews each phase

Use when a task splits into phases that can run at the same time (e.g. "analyze the site, then add effects to hero, sections and components"). For 1 phase, or phases that each need the previous one's output, use the normal sequential flow.

## 1. Plan the phases
Write `<repo>/.agy/plan.json` and keep it current; it is how you resume after an interruption.

```json
{
  "goal": "Add motion to the marketing site",
  "integration_branch": "main",
  "phases": [
    { "id": "scout",   "tier": "scout",    "depends_on": [],          "owns": [],                 "status": "pending" },
    { "id": "hero",    "tier": "moderate", "depends_on": ["scout"],   "owns": ["src/hero/**"],    "status": "pending" },
    { "id": "reveal",  "tier": "moderate", "depends_on": ["scout"],   "owns": ["src/sections/**"],"status": "pending" },
    { "id": "integrate", "tier": "claude", "depends_on": ["hero", "reveal"], "owns": ["src/styles/global.css", "package.json"], "status": "pending" }
  ]
}
```
Rate each phase on its own with `tier-guide.md`. Per phase also record `conversation_id`, `model`, `round`, and the result line once known.
`status`: pending → running → review → fixing → merged | failed.

Rules for splitting:
- **`owns` never overlap** between phases that run at the same time. A file two phases need goes to one owner, or to the `integrate` phase that Claude does itself.
- Shared hot spots (global CSS, `package.json`, lockfiles, routes index, design tokens) belong to `integrate` unless one phase clearly owns them.
- Briefs say: "Only edit files matching: <owns>. Anything else you think must change → list it in out_of_scope_edits instead of editing."
- At most 3 workers at once (agy quota and rate limits).

## 2. Scout first (cheap, read-only)
```bash
bash "SKILL_DIR/scripts/delegate.sh" --repo "<repo>" --name scout --tier scout \
  --read-only --brief "<repo>/.agy/brief-scout.md"
```
The scout brief asks for a map: pages/components, styling approach, existing animation libraries, file paths, risks. It must not edit files (say so in the brief; `--read-only` exits 7 if it did). Claude uses the map to write the build briefs.

## 3. Launch workers, one worktree each
Commit or stash first: workers branch from HEAD.
```bash
WT=$(bash "SKILL_DIR/scripts/worktree.sh" add "<repo>" hero)   # prints the worktree path
bash "SKILL_DIR/scripts/delegate.sh" --repo "$WT" --log-dir "<repo>/.agy" --name hero \
  --tier moderate --brief "<repo>/.agy/brief-hero.md"
```
Run each `delegate.sh` with `run_in_background: true`, all ready phases in the same message. An interrupted run: `worktree.sh add` again prints the existing worktree (its work is kept). You are notified as each finishes — review that one right away; don't wait for the others.
Projects that need dependencies in a fresh checkout: put the install command in `<repo>/.agy/setup.cmd` (e.g. `pnpm install --frozen-lockfile`); `worktree.sh add` runs it.

## 4. Review each phase as it lands
A phase branch still contains the *other* phases' unfinished work, so the full suite can fail there for reasons that are not this phase's fault. Before launching, write `<repo>/.agy/verify-<phase>.cmd` with the checks this phase must make pass (its tests, plus build/lint), and run the full `verify.sh "<repo>"` once to record which failures already exist.
Don't edit an existing `.agy/verify*.cmd` or `setup.cmd` while any worker runs: each run restores those files to how they were when it started (that is what stops a worker from weakening its own checks), so your edit would be reverted and the run would exit 6. Adding a new `verify-<other>.cmd` is fine; it is only reported.
In the phase's worktree:
1. `verify.sh "$WT" --phase <phase>` (reads `verify-<phase>.cmd` from the main checkout) and the normal review checklist.
2. `git -C "$WT" diff --name-only` must only match the phase's `owns`. Anything else → fix round, or revert those files if the change belongs to `integrate`.
3. Fix rounds as usual (`--resume <conversation_id>`, same `--repo "$WT"`).
4. Passed → `worktree.sh commit "<repo>" hero "Phase hero: <summary>"`.

## 5. Merge one at a time
```bash
bash "SKILL_DIR/scripts/worktree.sh" merge "<repo>" hero --into <integration_branch>   # 0 MERGED · 5 CONFLICT (aborted, files listed) · 1 dirty tree / wrong branch
bash "SKILL_DIR/scripts/verify.sh" "<repo>"                 # after every merge
```
- Conflict, small → Claude resolves it in `<repo>` by hand, re-runs verify.
- Conflict, large → the `owns` split was wrong: send the worker a fix round asking it to rebase its branch on the integration branch (`git -C "$WT" rebase <integration_branch>`), or redo the phase after the other merged.
- verify fails after a merge that was green alone → the phases interact; Claude fixes in `integrate` or sends a fix round to the phase that caused it.
Then `worktree.sh remove "<repo>" hero` (refuses unmerged work unless `--force`).

## 6. Integrate and final review
Claude does the `integrate` phase itself (shared files), runs `verify.sh`, and for UI work the full design + accessibility review on the real pages. Report per phase: tier → model, rounds, tokens, result.
