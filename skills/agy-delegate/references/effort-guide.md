# Picking effort

| Effort | Model | When |
|---|---|---|
| low | `gemini-4-hydrogen-low` | renames, text/config edits, boilerplate, one simple file |
| medium | `gemini-4-hydrogen-medium` | one clear feature or bug, 1–3 files |
| high | `gemini-4-hydrogen-high` | multi-file feature, hard-to-reproduce bug, needs data-flow understanding |
| xhigh | `gemini-4-hydrogen-xhigh` | architecture, hard algorithms, large refactors |

Rules:
- When torn between two levels, pick the lower one; escalation is cheap.
- Same brief fails 2 review rounds → next round one level up (pass a new `--effort` with the same `--resume` ID).
- Never go above xhigh; after round 3 stop and report instead.
- Bug that needs reproduction first (flaky, race, perf) → start at high.
