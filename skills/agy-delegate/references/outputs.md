# delegate.sh output lines and exit codes

| Exit / line | Meaning | What to do |
|---|---|---|
| 0 | report received and schema-valid | review it (Step 4) |
| 1 | usage error | fix the command |
| 2, `AGY_FAILED` | agy failed or timed out | read the `error_class=` line below it; else `.agy/run-<name>-<n>.err` / `.json`; retry once, then tell the user |
| `error_class=print_timeout` | agy stopped the turn at `--timeout` (default 30m) and killed its background tasks | the work may be partial: review it, then resume with `--resume` or a longer `--timeout` |
| `error_class=outer_timeout` | agy hung past `--timeout` + 2 min and was killed from outside | retry once; if it repeats, check agy (sign-in, `agy --version`) |
| `error_class=…` other, `retryable=` | agy's own reason (`agy_error=` has its message) | `retryable=true` → retry later; false → fix the cause or tell the user |
| 3, `NO_STRUCTURED_REPORT` | agy answered without a valid report | same as 2 |
| 6, `CONTROL_FILES_RESTORED` | the worker edited/deleted `.agy/verify*.cmd`, `setup.cmd` or the brief; already restored | treat the round as suspect; say so in the fix request |
| 6, `CONTROL_FILE_REJECTED` | a new `verify.cmd` / `verify-<name>.cmd` appeared; moved aside as `*.rejected-*` | same |
| 7, `READ_ONLY_VIOLATION` | a `--read-only` run changed files in its throwaway copy | the real checkout is untouched; ignore its edits |
| 8 | the worker rewrote history or switched branch; nothing undone | inspect `git reflog` first |
| `GUARD_BLOCKED` | the worker tried destructive commands (push, `reset --hard`, recursive delete, …); they were denied and did not run | check whether the work needed them; run one yourself only if it is right |
| `HEAD_MOVED: worker committed` | its commits were undone with `git reset --soft <base>` | changes are staged; review as usual |
| `QUOTA_EXHAUSTED` | still rate limited after the automatic retries | wait, run the round again |
| `QUOTA_HIT` | rate limited after the worker had started editing | wait, resume with `--resume <conversation_id>` |
| `note: … no longer on this plan` | the cached model was retired; list refreshed, retried once | nothing |

With `--check` (after exit 0 or 6): `== verify.sh` (verify.sh's lines), `== changed files vs <base>` (one line per file;
bulky data marked `[diff not shown]`), `== diff`, then `CHECK verify=PASS|FAIL|NONE files=N shown=N skipped=N`. The
exit code stays delegate.sh's; the verdict is on the CHECK line.

`NEW_MODEL <families>`: agy offers a Gemini family no tier uses. The run is unaffected; tell the user once, and suggest
updating the plugin or adding it to `~/.agy-delegate.json`.

Other lines: `model=`, `tier=`, `base=` (HEAD before the run), `worktree=` (with `--worktree`),
`conversation_id=`, `agy_status=… turns=… seconds=… tokens=…`, `report={json}` (status, files_changed,
commands_run, out_of_scope_edits, unsure, summary).

Every round is logged to `.agy/ledger.jsonl`; `bash SKILL_DIR/scripts/ledger.sh stats "<repo>"` shows rounds,
tokens and time per tier, model and role (the trial used it to see that Flash was slower and costlier than
Hydrogen-low on that plan).

## Setup and safety
- First run on a machine, or after an agy update: `bash SKILL_DIR/scripts/livetest.sh --yes` (a few real
  requests) checks agy against what these scripts expect.
- Retune tiers in `~/.agy-delegate.json` (same shape as `config/models.json`).
- Workers at once: `AGY_MAX_WORKERS` (default 3); rate limits are retried with backoff.
- Stop hook (with the plugin): before a turn ends it reminds you once of Gemini runs still in flight in this
  repo and of `agy-team` phases awaiting review. Deal with them or tell the user what is pending.
- Secret scan false positive: add `agy-secret-ok` to the line or a regex to `.agy/secrets-allow`.
- A brief needs a skill only Claude has → add `Read and follow: <absolute path>/SKILL.md` to it.
- On Windows agy runs shell commands in PowerShell, not bash (`curl` is `Invoke-WebRequest` there). In briefs,
  name the check to run (`pytest -q`, `npm test`) rather than bash one-liners with pipes or redirects.
  `verify.sh` itself runs under bash, so `.agy/verify.cmd` keeps bash syntax.
- The command guard (`scripts/guard_cmd.py`) stops accidents, not a determined worker: a script file it runs can
  still do anything, so the review and the diff against base stay the real check.
- `--mode plan` and `--sandbox` were probed and are not used: plan mode only writes a plan, and `--sandbox` did
  not stop writes outside the repo on Windows (docs/ROADMAP.md, v2.2).
