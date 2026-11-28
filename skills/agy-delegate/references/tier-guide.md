# Picking the tier

Claude rates the task; `pick-model.sh` turns the tier into the most fitting (model, effort) this plan offers.
Goal: the cheapest, fastest pair that will get it right — not the strongest model.

| Tier | Typical task | Signals |
|---|---|---|
| `scout` | read-only mapping of a codebase | no edits at all |
| `trivial` | rename, copy/text change, config value, version bump | 1 file, no logic change, obvious diff |
| `simple` | small clear bug or feature with a known spot | 1–2 files, one code path, existing pattern to copy |
| `moderate` | ordinary feature or bug | 2–5 files, some logic, tests to add, follows existing structure |
| `complex` | cross-cutting feature, unclear bug, UI with motion/state | many files or modules, data-flow understanding, needs reproduction first |
| `hard` | architecture change, tricky algorithm, concurrency, large refactor | design decisions, subtle correctness, wide blast radius |

Rules:
- Rate the brief you are sending, not the user's whole request: a big task split into phases usually gives several `simple`/`moderate` phases.
- When torn between two tiers, pick the lower one; escalating is cheap.
- Same brief fails 2 review rounds → next round one tier up (same `--resume` ID, new `--tier`).
- History: a tier whose first rounds passed review less than half the time on this repo (≥ 3 tasks with a verdict, `AGY_ADVICE_MIN`) starts one tier up automatically. Rate the brief honestly anyway; the advice corrects for this repo, not for you.
- `hard` still failing after round 3 → stop and report instead.
- Bug that must be reproduced first (flaky, race, perf) → at least `complex`.
- `--model <id>` only when the user asks for a specific model.

On this plan, see what each tier resolves to: `bash SKILL_DIR/scripts/pick-model.sh --list`.
