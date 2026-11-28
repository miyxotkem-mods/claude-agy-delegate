"""Scan a change for secrets: added lines of `git diff BASE` plus untracked (not ignored) files.

  python3 secrets.py REPO [--base REV]

Built-in rules, no install needed. Findings print as `SECRET path:line rule value` with the value masked.
A line containing `agy-secret-ok` is skipped; REPO/.agy/secrets-allow lists regexes of values to allow.
Exit: 0 clean · 1 findings · 2 not a git repo / bad base
"""
import math, os, re, subprocess, sys

[s.reconfigure(newline="\n") for s in (sys.stdout, sys.stderr) if hasattr(s, "reconfigure")]

RULES = [
    ("private-key", re.compile(r"-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY(?: BLOCK)?-----")),
    ("aws-access-key", re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b")),
    ("github-token", re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{50,})\b")),
    ("gitlab-token", re.compile(r"\bglpat-[A-Za-z0-9_-]{20,}\b")),
    ("slack-token", re.compile(r"\bxox[abprs]-[A-Za-z0-9-]{10,}\b")),
    ("slack-webhook", re.compile(r"https://hooks\.slack\.com/services/[A-Za-z0-9/]{20,}")),
    ("google-api-key", re.compile(r"\bAIza[0-9A-Za-z_-]{35}\b")),
    ("stripe-key", re.compile(r"\b[rs]k_live_[0-9A-Za-z]{20,}\b")),
    ("anthropic-key", re.compile(r"\bsk-ant-[A-Za-z0-9_-]{20,}")),
    ("openai-key", re.compile(r"\bsk-(?:proj-|svcacct-)?[A-Za-z0-9_-]{32,}")),
    ("jwt", re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}")),
    ("url-credentials", re.compile(r"\b[a-z][a-z0-9+.-]*://[^\s:/@'\"]+:([^\s:/@'\"]{6,})@[^\s'\"]+", re.I)),
]
# key = "value" style assignments; the value must look random, not like a placeholder
ASSIGN = re.compile(r"""(?i)\b[\w.-]*(?:password|passwd|pwd|secret|api[_-]?key|access[_-]?key|private[_-]?key|token|auth[_-]?key|client[_-]?secret)[\w.-]*["']?\s*(?:=|:|=>)\s*["']([^"'\s]{12,})["']""")
PLACEHOLDER = re.compile(r"(?i)(x{4,}|\*{3,}|change[_-]?me|example|placeholder|dummy|sample|your[_-]|<[^>]*>|\$\{|\{\{|%\(|process\.env|os\.environ|getenv|redacted|test|fake|todo)")


def entropy(s):
    n = len(s)
    return -sum(c / n * math.log2(c / n) for c in (s.count(ch) for ch in set(s))) if n else 0.0


def git(repo, *a):
    r = subprocess.run(["git", "-C", repo, *a], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return r.returncode, r.stdout.decode("utf-8", "replace")


def added_lines(repo, base):
    """(path, line_no, text) for every added line vs base, staged or not, plus untracked files."""
    rc, out = git(repo, "diff", "--no-color", "--unified=0", "--no-ext-diff", base)
    path, ln = None, 0
    for l in out.splitlines():
        if l.startswith("+++ "):
            path = l[6:] if l.startswith("+++ b/") else None
        elif l.startswith("@@"):
            m = re.search(r"\+(\d+)", l)
            ln = int(m.group(1)) if m else 0
        elif l.startswith("+") and path:
            yield path, ln, l[1:]
            ln += 1
    rc, out = git(repo, "ls-files", "--others", "--exclude-standard", "-z")
    for p in filter(None, out.split("\0")):
        f = os.path.join(repo, p)
        try:
            if os.path.getsize(f) > 2_000_000:
                continue
            data = open(f, "rb").read()
        except OSError:
            continue
        if b"\0" in data[:8000]:
            continue  # binary
        for i, t in enumerate(data.decode("utf-8", "replace").splitlines(), 1):
            yield p, i, t


def mask(v):
    return v[:4] + "..." + f"({len(v)} chars)" if len(v) > 8 else "..."  # ASCII: Windows consoles


def scan(repo, base):
    allow = []
    af = os.path.join(repo, ".agy", "secrets-allow")
    if os.path.isfile(af):
        allow = [re.compile(l.strip()) for l in open(af, encoding="utf-8") if l.strip() and not l.startswith("#")]
    found = []
    for path, ln, text in added_lines(repo, base):
        if "agy-secret-ok" in text or path.startswith(".agy/"):
            continue
        hits = []
        for name, rx in RULES:
            for m in rx.finditer(text):
                hits.append((name, m.group(m.lastindex or 0)))
        for m in ASSIGN.finditer(text):
            v = m.group(1)
            if not PLACEHOLDER.search(v) and entropy(v) >= 3.5 and re.search(r"\d", v) and re.search(r"[A-Za-z]", v):
                hits.append(("assigned-secret", v))
        for name, v in hits:
            if not any(a.search(v) for a in allow):
                found.append((path, ln, name, v))
    return found


if __name__ == "__main__":
    a = sys.argv[1:]
    if not a:
        sys.exit(__doc__.strip())
    repo = a[0]
    base = a[a.index("--base") + 1] if "--base" in a else "HEAD"
    if git(repo, "rev-parse", "--git-dir")[0] != 0:
        print(f"not a git repo: {repo}", file=sys.stderr); sys.exit(2)
    if git(repo, "rev-parse", "-q", "--verify", base + "^{commit}")[0] != 0:
        print(f"bad base: {base}", file=sys.stderr); sys.exit(2)
    found = scan(repo, base)
    seen = set()
    for path, ln, name, v in found:
        if (path, ln, name) in seen:
            continue
        seen.add((path, ln, name))
        print(f"SECRET {path}:{ln} {name} {mask(v)}")
    if found:
        print("remove it (and rotate it if it was real); a false positive: add `agy-secret-ok` to the line "
              "or a regex to .agy/secrets-allow")
    sys.exit(1 if found else 0)
