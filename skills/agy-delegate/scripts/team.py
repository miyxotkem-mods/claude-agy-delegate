"""Team bookkeeping for parallel mode, driven by <repo>/.agy/plan.json. Claude decides; this keeps state.

  team.sh validate REPO                 check plan.json (ids, deps, cycles, overlapping `owns` of phases that can run together)
  team.sh status   REPO                 table of phases + what is ready
  team.sh next     REPO                 one line per action: `launch ID`, `claude ID` (tier claude), `wait`, `ALL_DONE`
  team.sh launch   REPO ID [-- ARGS]    worktree + first delegate.sh round for a pending phase (run it in the background)
  team.sh fix      REPO ID [--tier T] [-- ARGS]   next round: resumes the conversation with .agy/fix-ID-<round>.md
  team.sh check    REPO ID              files the phase changed vs its `owns` (exit 9 lists offenders)
  team.sh merge    REPO ID [--message MSG]  check, commit, merge into integration_branch, remove the worktree
  team.sh set      REPO ID key=value... edit a phase (e.g. status=done, tier=complex)
  team.sh report   REPO                 rounds, models, tokens and time per phase, from .agy/ledger.jsonl

Exit: 0 ok · 1 usage/plan error · 5 merge conflict · 9 phase edited files outside `owns`
      launch/fix pass through delegate.sh's exit code (2, 3, 6, 7, 8).
"""
import json, os, re, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
TIERS = {"scout", "trivial", "simple", "moderate", "complex", "hard", "claude"}
STATUSES = ["pending", "running", "review", "fixing", "merged", "done", "failed"]
COMPLETE = {"merged", "done"}
BUSY = {"running", "fixing"}             # an agy process is working on it
HOLDS_FILES = BUSY | {"review"}          # its worktree still has unmerged changes
ID_RE = re.compile(r"^[A-Za-z0-9._-]+$")


def die(msg, code=1):
    print(msg, file=sys.stderr)
    sys.exit(code)


# ---------- plan file: locked read-modify-write, atomic replace ----------
class Plan:
    def __init__(self, repo):
        self.repo = os.path.abspath(repo)
        self.dir = os.path.join(self.repo, ".agy")
        self.path = os.path.join(self.dir, "plan.json")
        self.lock = os.path.join(self.dir, "plan.lock")
        if not os.path.isfile(self.path):
            die(f"no plan: {self.path} (write it first, see references/parallel.md)")

    def load(self):
        try:
            with open(self.path, encoding="utf-8") as f:
                d = json.load(f)
        except Exception as e:
            die(f"{self.path}: invalid JSON: {e}")
        if not isinstance(d, dict) or not isinstance(d.get("phases"), list):
            die(f"{self.path}: needs an object with a 'phases' list")
        return d

    def _acquire(self):
        t0 = time.time()
        while True:
            try:
                os.mkdir(self.lock)
                return
            except FileExistsError:
                try:
                    if time.time() - os.path.getmtime(self.lock) > 120:  # holder died
                        os.rmdir(self.lock)
                        continue
                except OSError:
                    continue
                if time.time() - t0 > 60:
                    die(f"plan is locked: {self.lock} (remove it if no team.sh is running)")
                time.sleep(0.05)

    def update(self, fn):
        """Apply fn(plan) under the lock and save. Returns fn's result."""
        self._acquire()
        try:
            d = self.load()
            res = fn(d)
            tmp = f"{self.path}.{os.getpid()}.tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(d, f, indent=2, ensure_ascii=False)
                f.write("\n")
            os.replace(tmp, self.path)
            return res
        finally:
            try:
                os.rmdir(self.lock)
            except OSError:
                pass

    def set_phase(self, pid, **kv):
        def fn(d):
            p = phase_of(d, pid)
            for k, v in kv.items():
                if v is None:
                    p.pop(k, None)
                else:
                    p[k] = v
        self.update(fn)

    def ledger(self, entry):
        with open(os.path.join(self.dir, "ledger.jsonl"), "a", encoding="utf-8") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")


def phase_of(d, pid):
    for p in d["phases"]:
        if p.get("id") == pid:
            return p
    die(f"no phase '{pid}' in plan.json")


# ---------- globs ----------
def glob_re(g):
    out, i = "", 0
    while i < len(g):
        if g.startswith("**/", i):
            out += "(?:.*/)?"; i += 3
        elif g.startswith("**", i):
            out += ".*"; i += 2
        elif g[i] == "*":
            out += "[^/]*"; i += 1
        elif g[i] == "?":
            out += "[^/]"; i += 1
        else:
            out += re.escape(g[i]); i += 1
    return re.compile(out + r"\Z")


def owned(path, globs):
    """path matches a glob; a glob without wildcards also owns everything under it as a directory."""
    for g in globs:
        if literal_prefix(g) == g:
            d = g.rstrip("/")
            if path == d or path.startswith(d + "/"):
                return True
        elif glob_re(g).match(path):
            return True
    return False


def literal_prefix(g):
    m = re.search(r"[*?\[]", g)
    return g if m is None else g[:m.start()]


def globs_overlap(a, b):
    """Conservative: may report an overlap that real files never hit, never misses one."""
    wa, wb = literal_prefix(a) != a, literal_prefix(b) != b
    if not wa and not wb:  # two plain paths: same, or one is a directory holding the other
        x, y = a.rstrip("/"), b.rstrip("/")
        return x == y or x.startswith(y + "/") or y.startswith(x + "/")
    if not wa or not wb:   # plain path (file or directory) vs glob
        lit, g = (a, b) if not wa else (b, a)
        d = lit.rstrip("/")
        return owned(d, [g]) or literal_prefix(g).startswith(d + "/") or literal_prefix(g) == d
    pa, pb = literal_prefix(a), literal_prefix(b)
    return pa.startswith(pb) or pb.startswith(pa)


def owns_overlap(p, q):
    return [(a, b) for a in p.get("owns", []) for b in q.get("owns", []) if globs_overlap(a, b)]


# ---------- graph ----------
def ancestors(d):
    deps = {p["id"]: set(p.get("depends_on", [])) for p in d["phases"]}
    memo = {}

    def up(x, seen=()):
        if x in memo:
            return memo[x]
        if x in seen:
            return set()  # cycle; validate reports it
        r = set()
        for y in deps.get(x, ()):
            r |= {y} | up(y, seen + (x,))
        memo[x] = r
        return r
    return {x: up(x) for x in deps}


def validate(d):
    errs, warns = [], []
    ids = [p.get("id") for p in d["phases"]]
    for p in d["phases"]:
        pid = p.get("id")
        if not isinstance(pid, str) or not ID_RE.match(pid):
            errs.append(f"phase id {pid!r} must match [A-Za-z0-9._-]+"); continue
        if ids.count(pid) > 1:
            errs.append(f"duplicate phase id '{pid}'")
        if p.get("tier") not in TIERS:
            errs.append(f"{pid}: tier {p.get('tier')!r} not in {sorted(TIERS)}")
        if p.get("status", "pending") not in STATUSES:
            errs.append(f"{pid}: status {p.get('status')!r} not in {STATUSES}")
        for k in ("depends_on", "owns"):
            v = p.get(k, [])
            if not isinstance(v, list) or not all(isinstance(x, str) for x in v):
                errs.append(f"{pid}: {k} must be a list of strings")
        for dep in p.get("depends_on", []):
            if dep not in ids:
                errs.append(f"{pid}: depends_on unknown phase '{dep}'")
        if p.get("tier") == "scout" and p.get("owns"):
            warns.append(f"{pid}: scout phases are read-only; 'owns' is ignored")
    if errs:
        return errs, warns
    anc = ancestors(d)
    for x in anc:
        if x in anc[x]:
            errs.append(f"dependency cycle through '{x}'")
    ph = d["phases"]
    for i in range(len(ph)):
        for j in range(i + 1, len(ph)):
            a, b = ph[i], ph[j]
            if a["id"] in anc[b["id"]] or b["id"] in anc[a["id"]]:
                continue  # never run at the same time
            for ga, gb in owns_overlap(a, b):
                errs.append(f"'{a['id']}' and '{b['id']}' can run together but both own {ga} / {gb}")
    return errs, warns


def require_valid(d):
    errs, warns = validate(d)
    for w in warns:
        print(f"warning: {w}", file=sys.stderr)
    if errs:
        die("plan.json is not valid:\n" + "\n".join(f"  - {e}" for e in errs))


def ready(d):
    """Pending phases whose deps are complete and whose owns don't clash with phases holding files."""
    st = {p["id"]: p.get("status", "pending") for p in d["phases"]}
    holding = [p for p in d["phases"] if st[p["id"]] in HOLDS_FILES]
    out = []
    for p in d["phases"]:
        if st[p["id"]] != "pending":
            continue
        if not all(st.get(x) in COMPLETE for x in p.get("depends_on", [])):
            continue
        if any(owns_overlap(p, h) for h in holding):
            continue
        out.append(p)
    return out


def max_workers():
    try:
        return int(os.environ.get("AGY_MAX_WORKERS", "3"))
    except ValueError:
        return 3


# ---------- running delegate.sh / worktree.sh ----------
BASH = shutil.which("bash") or "bash"


def sh(script, *args, capture=True):
    r = subprocess.run([BASH, os.path.join(HERE, script), *args], text=True, encoding="utf-8",
                       errors="replace", stdout=subprocess.PIPE if capture else None,
                       stderr=subprocess.PIPE if capture else None)
    return r.returncode, (r.stdout or ""), (r.stderr or "")


def run_round(plan, p, round_no, brief, tier, resume, extra, busy_status):
    pid = p["id"]
    read_only = tier == "scout"
    if read_only:
        workdir = plan.repo
    else:
        rc, out, err = sh("worktree.sh", "add", plan.repo, pid)
        if rc != 0:
            die(f"worktree add failed for {pid}:\n{err}{out}")
        workdir = out.strip().splitlines()[-1]
    plan.set_phase(pid, status=busy_status, round=round_no, tier=tier,
                   worktree=None if read_only else workdir, started=time.strftime("%Y-%m-%dT%H:%M:%S"))
    args = ["--repo", workdir, "--log-dir", plan.dir, "--name", pid, "--brief", brief,
            "--tier", tier, "--round", str(round_no)]
    if read_only:
        args.append("--read-only")
    if resume:
        args += ["--resume", resume]
    args += extra
    proc = subprocess.Popen([BASH, os.path.join(HERE, "delegate.sh"), *args], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace")
    lines = []
    for line in proc.stdout:
        print(line, end="", flush=True)
        lines.append(line.rstrip("\n"))
    rc = proc.wait()

    def grab(key):
        vals = [l[len(key) + 1:] for l in lines if l.startswith(key + "=")]
        return vals[-1] if vals else None
    report, status_line = None, grab("agy_status") or ""
    try:
        report = json.loads(grab("report") or "null")
    except ValueError:
        pass
    nums = dict(re.findall(r"(seconds|tokens)=(\d+)", status_line))
    upd = dict(status="review" if rc in (0, 6, 7) else "failed", last_exit=rc,
               model=grab("model") or p.get("model"), conversation_id=grab("conversation_id") or resume)
    if grab("base") and not p.get("base"):
        upd["base"] = grab("base")
    if isinstance(report, dict):
        upd["result"] = f"{report.get('status')}: {str(report.get('summary', ''))[:200]}"
    plan.set_phase(pid, **upd)
    plan.ledger(dict(ts=time.strftime("%Y-%m-%dT%H:%M:%S"), phase=pid, round=round_no, tier=tier,
                     model=upd["model"], exit=rc, seconds=int(nums.get("seconds", 0)),
                     tokens=int(nums.get("tokens", 0)),
                     report_status=report.get("status") if isinstance(report, dict) else None))
    print(f"TEAM {pid} round {round_no}: exit {rc} -> status {upd['status']}")
    return rc


def split_extra(argv):
    if "--" in argv:
        i = argv.index("--")
        return argv[:i], argv[i + 1:]
    return argv, []


# ---------- commands ----------
def cmd_validate(plan, args):
    errs, warns = validate(plan.load())
    for w in warns:
        print(f"warning: {w}")
    for e in errs:
        print(f"error: {e}")
    if errs:
        sys.exit(1)
    print("PLAN_OK")


def cmd_status(plan, args):
    d = plan.load()
    cols = ["id", "tier", "status", "round", "model", "depends_on", "owns"]
    rows = [[str(p.get("id"))] + [
        ",".join(p.get(c, [])) if c in ("depends_on", "owns") else str(p.get(c, "") if p.get(c) is not None else "")
        for c in cols[1:]] for p in d["phases"]]
    rows = [[r[0], r[1], r[2] or "pending", *r[3:]] for r in rows]
    w = [max(len(c), *(len(r[i]) for r in rows)) if rows else len(c) for i, c in enumerate(cols)]
    print("  ".join(c.ljust(w[i]) for i, c in enumerate(cols)))
    for r in rows:
        print("  ".join(x.ljust(w[i]) for i, x in enumerate(r)))
    print()
    print("ready: " + (" ".join(p["id"] for p in ready(d)) or "-"))
    busy = [p["id"] for p in d["phases"] if p.get("status") in BUSY]
    print("busy: " + (" ".join(busy) or "-") + f"  (max {max_workers()} workers)")


def cmd_next(plan, args):
    d = plan.load()
    require_valid(d)
    st = [p.get("status", "pending") for p in d["phases"]]
    if all(s in COMPLETE for s in st):
        print("ALL_DONE"); return
    free = max_workers() - sum(s in BUSY for s in st) if max_workers() > 0 else 10 ** 6
    acts = []
    for p in ready(d):
        if p["tier"] == "claude":
            acts.append(f"claude {p['id']}")
        elif free > 0:
            acts.append(f"launch {p['id']}"); free -= 1
    for p in d["phases"]:
        if p.get("status") == "review":
            acts.append(f"review {p['id']}")
        if p.get("status") == "failed":
            acts.append(f"failed {p['id']}")
    if not acts:
        acts = ["wait"] if any(s in BUSY for s in st) else ["blocked"]
    print("\n".join(acts))


def cmd_launch(plan, args):
    rest, extra = split_extra(args)
    if len(rest) != 1:
        die("usage: team.sh launch REPO ID [-- delegate args]")
    d = plan.load()
    require_valid(d)
    p = phase_of(d, rest[0])
    pid, status = p["id"], p.get("status", "pending")
    if p["tier"] == "claude":
        die(f"{pid} is a Claude phase: do it yourself, then `team.sh set REPO {pid} status=done`")
    if status not in ("pending", "failed"):
        die(f"{pid} is {status}; launch needs pending or failed (use `fix` for another round)")
    st = {q["id"]: q.get("status", "pending") for q in d["phases"]}
    missing = [x for x in p.get("depends_on", []) if st.get(x) not in COMPLETE]
    if missing:
        die(f"{pid} waits for: {', '.join(missing)}")
    clash = [q["id"] for q in d["phases"] if q is not p and st[q["id"]] in HOLDS_FILES and owns_overlap(p, q)]
    if clash:
        die(f"{pid} owns files that {', '.join(clash)} still holds; merge or finish those first")
    brief = os.path.join(plan.dir, p.get("brief") or f"brief-{pid}.md")
    if not os.path.isfile(brief):
        die(f"brief not found: {brief}")
    sys.exit(run_round(plan, p, 1, brief, p["tier"], None, extra, "running"))


def cmd_fix(plan, args):
    rest, extra = split_extra(args)
    tier = None
    if "--tier" in rest:
        i = rest.index("--tier")
        tier = rest[i + 1] if i + 1 < len(rest) else die("--tier needs a value")
        del rest[i:i + 2]
    if len(rest) != 1:
        die("usage: team.sh fix REPO ID [--tier T] [-- delegate args]")
    d = plan.load()
    p = phase_of(d, rest[0])
    pid = p["id"]
    if p.get("status") not in ("review", "failed"):
        die(f"{pid} is {p.get('status')}; fix needs review or failed")
    if not p.get("conversation_id"):
        die(f"{pid} has no conversation_id to resume; use launch")
    tier = tier or p["tier"]
    if tier not in TIERS - {"claude"}:
        die(f"bad tier: {tier}")
    n = int(p.get("round", 1))
    brief = os.path.join(plan.dir, f"fix-{pid}-{n}.md")
    if not os.path.isfile(brief):
        die(f"write the fix request first: {brief}")
    sys.exit(run_round(plan, p, n + 1, brief, tier, p["conversation_id"], extra, "fixing"))


def changed_files(wt, base):
    def git(*a):
        r = subprocess.run(["git", "-C", wt, *a], text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        return [l for l in r.stdout.splitlines() if l]
    files = set(git("diff", "--name-only", base)) | set(git("diff", "--name-only", "--cached", base))
    files |= set(git("ls-files", "--others", "--exclude-standard"))
    return sorted(files)


def ownership(plan, p):
    wt, base = p.get("worktree"), p.get("base")
    if not wt or not os.path.isdir(wt):
        return None, f"{p['id']} has no worktree (scout or not launched)"
    if not base:
        r = subprocess.run(["git", "-C", wt, "merge-base", "HEAD", plan.load().get("integration_branch", "HEAD")],
                           text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        base = r.stdout.strip() or "HEAD"
    files = changed_files(wt, base)
    return [f for f in files if not owned(f, p.get("owns", []))], f"{len(files)} file(s) changed"


def cmd_check(plan, args):
    if len(args) != 1:
        die("usage: team.sh check REPO ID")
    p = phase_of(plan.load(), args[0])
    bad, info = ownership(plan, p)
    if bad is None:
        print(info); return
    if bad:
        print(f"OUTSIDE_OWNS {p['id']} ({info}); not matching {p.get('owns', [])}:")
        for f in bad:
            print(f"    {f}")
        sys.exit(9)
    print(f"OWNS_OK {p['id']} ({info})")


def cmd_merge(plan, args):
    msg = None
    if "--message" in args:
        i = args.index("--message")
        msg = args[i + 1] if i + 1 < len(args) else die("--message needs a value")
        del args[i:i + 2]
    if len(args) != 1:
        die("usage: team.sh merge REPO ID [--message MSG]")
    d = plan.load()
    p = phase_of(d, args[0])
    pid = p["id"]
    if p.get("status") != "review":
        die(f"{pid} is {p.get('status')}; merge needs review (passed Claude's review)")
    bad, info = ownership(plan, p)
    if bad is None:
        die(info)
    if bad:
        print(f"OUTSIDE_OWNS {pid}: revert or move these to the integrate phase first:")
        for f in bad:
            print(f"    {f}")
        sys.exit(9)
    wt = p["worktree"]
    dirty = subprocess.run(["git", "-C", wt, "status", "--porcelain"], text=True, stdout=subprocess.PIPE).stdout.strip()
    if dirty:
        rc, out, err = sh("worktree.sh", "commit", plan.repo, pid, msg or f"Phase {pid}: {p.get('result') or 'done'}")
        if rc != 0:
            die(f"commit failed:\n{err}{out}")
        print(out.strip())
    target = d.get("integration_branch")
    margs = ["merge", plan.repo, pid] + (["--into", target] if target else [])
    rc, out, err = sh(*(["worktree.sh"] + margs))
    print((out + err).strip())
    if rc != 0:
        sys.exit(rc)
    plan.set_phase(pid, status="merged", worktree=None)
    rc, out, err = sh("worktree.sh", "remove", plan.repo, pid)
    if rc != 0:
        print(f"note: worktree not removed: {err.strip()}", file=sys.stderr)
    print(f"TEAM {pid}: merged; run verify.sh on {plan.repo} now")


def cmd_set(plan, args):
    if len(args) < 2:
        die("usage: team.sh set REPO ID key=value ...")
    pid, kv = args[0], {}
    for a in args[1:]:
        if "=" not in a:
            die(f"not key=value: {a}")
        k, v = a.split("=", 1)
        if v == "null":
            v = None
        elif v[:1] in "[{":
            try:
                v = json.loads(v)
            except ValueError:
                die(f"{k}: invalid JSON {v}")
        elif re.fullmatch(r"\d+", v):
            v = int(v)
        if k == "status" and v not in STATUSES:
            die(f"status must be one of {STATUSES}")
        if k == "tier" and v not in TIERS:
            die(f"tier must be one of {sorted(TIERS)}")
        if k == "id":
            die("cannot rename a phase")
        kv[k] = v
    plan.set_phase(pid, **kv)
    print(f"SET {pid} " + " ".join(f"{k}={v}" for k, v in kv.items()))


def cmd_report(plan, args):
    d = plan.load()
    rows = {}
    path = os.path.join(plan.dir, "ledger.jsonl")
    if os.path.isfile(path):
        for line in open(path, encoding="utf-8"):
            try:
                e = json.loads(line)
            except ValueError:
                continue
            r = rows.setdefault(e.get("phase"), dict(rounds=0, tokens=0, seconds=0, models=[]))
            r["rounds"] += 1
            r["tokens"] += int(e.get("tokens") or 0)
            r["seconds"] += int(e.get("seconds") or 0)
            if e.get("model") and e["model"] not in r["models"]:
                r["models"].append(e["model"])
    tot = dict(rounds=0, tokens=0, seconds=0)
    print("phase\ttier\tstatus\trounds\ttokens\tseconds\tmodels")
    for p in d["phases"]:
        r = rows.get(p["id"], dict(rounds=0, tokens=0, seconds=0, models=[]))
        for k in tot:
            tot[k] += r[k]
        print(f"{p['id']}\t{p.get('tier')}\t{p.get('status', 'pending')}\t{r['rounds']}\t{r['tokens']}\t{r['seconds']}\t{' > '.join(r['models']) or '-'}")
    print(f"TOTAL\t\t\t{tot['rounds']}\t{tot['tokens']}\t{tot['seconds']}")


CMDS = dict(validate=cmd_validate, status=cmd_status, next=cmd_next, launch=cmd_launch, fix=cmd_fix,
            check=cmd_check, merge=cmd_merge, set=cmd_set, report=cmd_report)

if __name__ == "__main__":
    if len(sys.argv) < 3 or sys.argv[1] not in CMDS:
        die(__doc__.strip())
    CMDS[sys.argv[1]](Plan(sys.argv[2]), sys.argv[3:])
