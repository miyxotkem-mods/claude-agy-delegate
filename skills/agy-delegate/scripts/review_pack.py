"""Everything Claude needs to review a worker's round, in one output: verify.sh, then the diff vs base.

  review_pack.py WORKTREE BASE [--phase ID] [--baseline FILE]

Saves Claude the separate verify / git diff / git status calls of each review (every call re-reads the whole
conversation). Nothing is summarized away: every changed file's full diff is printed, except bulky data
(lockfiles, minified or generated data, binaries, or more than AGY_REVIEW_BULK_LINES changed lines, default
1500), which gets a stat line and the command that shows it.
Last line: CHECK verify=PASS|FAIL|NONE files=N shown=N skipped=N. Exit: verify.sh's exit code (4 = no checks).
"""
import os, re, shutil, subprocess, sys
[s.reconfigure(newline="\n", encoding="utf-8", errors="replace")
 for s in (sys.stdout, sys.stderr) if hasattr(s, "reconfigure")]  # Windows: no CRLF, no cp1252 crash

HERE = os.path.dirname(os.path.abspath(__file__))
BULK_RE = re.compile(r"(^|/)(package-lock\.json|pnpm-lock\.yaml|yarn\.lock|bun\.lockb?|Cargo\.lock|poetry\.lock|"
                     r"uv\.lock|go\.sum|Package\.resolved)$|\.(min\.js|min\.css|map|cube|csv|tsv|snap|svg|"
                     r"pb|bin|png|jpe?g|gif|webp|ico|pdf|zip|ttf|otf|woff2?)$", re.I)
BASH = shutil.which("bash") or "bash"  # as team.py does


def git(wt, *a):
    r = subprocess.run(["git", "-c", "core.quotepath=off", "-C", wt, *a], text=True, encoding="utf-8",
                       errors="replace", stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return r.stdout


def changed(wt, base):
    """{path: (added, removed, binary, untracked)}: tracked changes vs base plus untracked files."""
    out = {}
    for line in git(wt, "diff", "--no-renames", "--numstat", base).splitlines():
        a, r, f = line.split("\t", 2)
        out[f] = (0 if a == "-" else int(a), 0 if r == "-" else int(r), a == "-", False)
    for f in git(wt, "ls-files", "--others", "--exclude-standard").splitlines():
        try:
            with open(os.path.join(wt, f), "rb") as fh:
                data = fh.read()
            out[f] = (data.count(b"\n") + (not data.endswith(b"\n") and bool(data)), 0, b"\0" in data[:8000], True)
        except OSError:
            out[f] = (0, 0, True, True)
    return out


def main(argv):
    if len(argv) < 2:
        sys.exit(__doc__.strip())
    wt, base, extra = argv[0], argv[1], argv[2:]
    limit = int(os.environ.get("AGY_REVIEW_BULK_LINES", "1500"))

    print("== verify.sh", flush=True)
    v = subprocess.run([BASH, os.path.join(HERE, "verify.sh"), wt, "--base", base, *extra], text=True,
                       encoding="utf-8", errors="replace", stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    print(v.stdout.rstrip())
    verdict = {0: "PASS", 4: "NONE"}.get(v.returncode, "FAIL")

    files = changed(wt, base)
    shown, skipped = [], []
    print(f"\n== changed files vs {base[:12]} ({len(files)})")
    for f, (a, r, binary, new) in sorted(files.items()):
        size = a + r
        tag = "binary" if binary else f"new +{a}" if new else f"+{a} -{r}"
        bulky = binary or BULK_RE.search(f) or size > limit
        (skipped if bulky else shown).append(f)
        print(f"  {tag:>14}  {f}" + ("   [diff not shown]" if bulky else ""))

    if shown:
        print("\n== diff")
        tracked = [f for f in shown if not files[f][3]]
        if tracked:
            print(git(wt, "diff", "--no-renames", base, "--", *tracked).rstrip())
        for f in shown:
            if files[f][3]:  # untracked: diff against nothing
                print(git(wt, "diff", "--no-index", "--", "/dev/null", f).rstrip())
    if skipped:
        print(f"\nnot shown (bulky or binary): git -C \"{wt}\" diff {base} -- <file>  (untracked: open the file)")
    print(f"\nCHECK verify={verdict} files={len(files)} shown={len(shown)} skipped={len(skipped)}")
    return v.returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
