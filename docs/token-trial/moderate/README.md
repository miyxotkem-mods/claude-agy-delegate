# Moderate tier: Helium vs Neon (2026-12-19)

Gemini alone, agy 1.6.0, Windows, Google AI Pro. The three models ran the same task side by side, 2 rounds each.
Cost is the agy token usage at API list prices (per Mtok in / out / cached: Neon $3 / $15 / $0.15, Helium
$1.50 / $7.50 / $0.075).

| Task (mean of 2) | helium-low | helium-medium | neon-medium | Check |
|---|---|---|---|---|
| m1: cron `next_run` | 51 s, $0.14 | 60 s, $0.17 | 146 s, $0.45 | hidden 11/11, all runs |
| m2: refund ledger | 40 s, $0.12 | 49 s, $0.14 | 132 s, $0.36 | hidden 8/8, all runs |
| r1: `review.sh`, 9 planted bugs | 14 s, $0.06 | 27 s, $0.09 | 68 s, $0.15 | 9/9, all runs |

- `moderate` (and so `review.sh`) moved from neon-medium to helium-medium: same result, ~60% less time and cost.
- helium-low passed everything too. Medium was chosen as a margin, because these tasks still do not separate the models.
- `complex` and `hard` were not measured and keep Neon and Carbon.

Run: `RUNS=/some/dir bash run.sh m1|m2|r1 <model> <n>`, then `python score.py /some/dir`.
