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
  team.sh second-opinion REPO ID [--tier T]   read-only Gemini review of the phase's diff, on a different
                                        model than the worker; findings in .agy/map-review-ID.md. Claude decides.
  team.sh race     REPO ID [--models M1,M2 | --tiers T1,T2]   run a pending phase on 2+ models in separate
                                        worktrees; keeps the variant that passes verify + owns with the smallest diff
  team.sh pick     REPO ID VARIANT      choose a race variant by hand (e.g. when none passed)

launch builds a context pack: the brief + the scout map excerpt for the files this phase owns, the owned
files, the checks it must pass, and the files other phases own (.agy/brief-ID.pack.md).

Exit: 0 ok · 1 usage/plan error · 5 merge conflict · 9 phase edited files outside `owns`
      launch/fix/race pass through delegate.sh's exit code (2, 3, 6, 7, 8).
"""
import json, os, re, shutil, subprocess, sys, tempfile, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ledger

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

    @property
    def ledger_path(self):
        return os.path.join(self.dir, "ledger.jsonl")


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


def sh(script, *args, env=None):
    r = subprocess.run([BASH, os.path.join(HERE, script), *args], text=True, encoding="utf-8",
                       errors="replace", stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                       env=dict(os.environ, **(env or {})))
    return r.returncode, (r.stdout or ""), (r.stderr or "")


def git(wt, *a, env=None):
    r = subprocess.run(["git", "-C", wt, *a], text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                       env=dict(os.environ, **(env or {})))
    return r.stdout


def add_worktree(plan, wt_name):
    rc, out, err = sh("worktree.sh", "add", plan.repo, wt_name)
    if rc != 0:
        die(f"worktree add failed for {wt_name}:\n{err}{out}")
    return out.strip().splitlines()[-1]


def start_delegate(args, env=None, prefix=""):
    """Start delegate.sh; returns (proc, lines, thread) and echoes its output (prefixed) as it comes."""
    proc = subprocess.Popen([BASH, os.path.join(HERE, "delegate.sh"), *args], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                            env=dict(os.environ, **(env or {})))
    lines = []

    def pump():
        for line in proc.stdout:
            print(prefix + line, end="", flush=True)
            lines.append(line.rstrip("\n"))
    th = threading.Thread(target=pump, daemon=True)
    th.start()
    return proc, lines, th


def parse(lines):
    def grab(key):
        vals = [l[len(key) + 1:] for l in lines if l.startswith(key + "=")]
        return vals[-1] if vals else None
    report = None
    try:
        report = json.loads(grab("report") or "null")
    except ValueError:
        pass
    return dict(model=grab("model"), base=grab("base"), conversation_id=grab("conversation_id"),
                tier=grab("tier"), report=report if isinstance(report, dict) else None)


def result_line(report):
    return f"{report.get('status')}: {str(report.get('summary', ''))[:200]}" if report else None


def run_round(plan, p, round_no, brief, tier, resume, extra, busy_status):
    pid = p["id"]
    run_name = p.get("run_name") or pid
    read_only = tier == "scout"
    workdir = plan.repo if read_only else add_worktree(plan, p.get("wt_name") or pid)
    plan.set_phase(pid, status=busy_status, round=round_no, tier=tier,
                   worktree=None if read_only else workdir, started=time.strftime("%Y-%m-%dT%H:%M:%S"))
    args = ["--repo", workdir, "--log-dir", plan.dir, "--name", run_name, "--brief", brief,
            "--tier", tier, "--round", str(round_no)]
    if read_only:
        args.append("--read-only")
    if resume:
        args += ["--resume", resume]
    proc, lines, th = start_delegate(args + extra)
    rc = proc.wait(); th.join()
    r = parse(lines)
    upd = dict(status="review" if rc in (0, 6, 7) else "failed", last_exit=rc,
               model=r["model"] or p.get("model"), conversation_id=r["conversation_id"] or resume,
               tier=r["tier"] or tier)
    if r["base"] and not p.get("base"):
        upd["base"] = r["base"]
    if r["report"]:
        upd["result"] = result_line(r["report"])
    plan.set_phase(pid, **upd)
    print(f"TEAM {pid} round {round_no}: exit {rc} -> status {upd['status']}")
    return rc


def split_extra(argv):
    if "--" in argv:
        i = argv.index("--")
        return argv[:i], argv[i + 1:]
    return argv, []


def take_opt(rest, name):
    if name in rest:
        i = rest.index(name)
        if i + 1 >= len(rest):
            die(f"{name} needs a value")
        v = rest[i + 1]
        del rest[i:i + 2]
        return v
    return None


# ---------- context pack ----------
def scout_map(plan, d):
    path = os.path.join(plan.dir, "map.md")
    if os.path.isfile(path):
        return open(path, encoding="utf-8", errors="replace").read()
    parts = []
    for q in d["phases"]:
        f = os.path.join(plan.dir, f"map-{q['id']}.md")
        if q.get("tier") == "scout" and os.path.isfile(f):
            parts.append(open(f, encoding="utf-8", errors="replace").read())
    return "\n".join(parts)


def context_pack(plan, d, p, brief):
    owns = p.get("owns", [])
    files = [f for f in git(plan.repo, "ls-files").splitlines() if owns and owned(f, owns)]
    keys = {literal_prefix(g).rstrip("/") for g in owns} - {""}
    keys |= {os.path.basename(k) for k in keys if len(os.path.basename(k)) > 3}
    m = scout_map(plan, d).splitlines()
    excerpt = m[:12] + [l for l in m[12:] if any(k in l for k in keys)]
    excerpt = excerpt[:80]
    checks = []
    for n in (f"verify-{p['id']}.cmd", "verify.cmd"):
        f = os.path.join(plan.dir, n)
        if os.path.isfile(f):
            checks = [l.strip() for l in open(f, encoding="utf-8") if l.strip() and not l.startswith("#")]
            break
    others = [f"{g}  ({q['id']})" for q in d["phases"] if q is not p and q.get("status") not in ("merged", "done")
              for g in q.get("owns", [])]
    out = [open(brief, encoding="utf-8", errors="replace").read().rstrip(), "", "---",
           "# Context pack (generated from the plan; trust the code over it if they disagree)"]
    if owns:
        out += ["", "## Scope", f"Only edit files matching: {', '.join(owns)}. Anything else you think must "
                "change: list it in out_of_scope_edits instead of editing it."]
    if files:
        out += ["", f"## Files you own ({len(files)})"] + [f"- {f}" for f in files[:60]]
        if len(files) > 60:
            out.append(f"- … and {len(files) - 60} more")
    if excerpt:
        out += ["", "## From the scout's map"] + excerpt
    if checks:
        out += ["", "## Checks Claude will run (they must pass)"] + [f"- `{c}`" for c in checks]
    if others:
        out += ["", "## Owned by other phases: do not edit"] + [f"- {o}" for o in others]
    path = os.path.join(plan.dir, f"brief-{p['id']}.pack.md")
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")
    return path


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
    rows = []
    for p in d["phases"]:
        r = []
        for c in cols:
            v = p.get(c)
            r.append(",".join(v) if isinstance(v, list) else ("" if v is None else str(v)))
        r[2] = r[2] or "pending"
        rows.append(r)
    w = [max([len(c)] + [len(r[i]) for r in rows]) for i, c in enumerate(cols)]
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


def launchable(plan, d, pid):
    require_valid(d)
    p = phase_of(d, pid)
    status = p.get("status", "pending")
    if p["tier"] == "claude":
        die(f"{pid} is a Claude phase: do it yourself, then `team.sh set REPO {pid} status=done`")
    if status not in ("pending", "failed"):
        die(f"{pid} is {status}; needs pending or failed (use `fix` for another round)")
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
    if p["tier"] != "scout":
        brief = context_pack(plan, d, p, brief)
    return p, brief


def cmd_launch(plan, args):
    rest, extra = split_extra(args)
    if len(rest) != 1:
        die("usage: team.sh launch REPO ID [-- delegate args]")
    p, brief = launchable(plan, plan.load(), rest[0])
    sys.exit(run_round(plan, p, 1, brief, p["tier"], None, extra, "running"))


def cmd_fix(plan, args):
    rest, extra = split_extra(args)
    tier = take_opt(rest, "--tier")
    if len(rest) != 1:
        die("usage: team.sh fix REPO ID [--tier T] [-- delegate args]")
    p = phase_of(plan.load(), rest[0])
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
    files = set(git(wt, "diff", "--name-only", base).split()) | set(git(wt, "diff", "--name-only", "--cached", base).split())
    files |= set(git(wt, "ls-files", "--others", "--exclude-standard").split())
    return sorted(f for f in files if f)


def phase_base(plan, p, wt):
    return p.get("base") or git(wt, "merge-base", "HEAD", plan.load().get("integration_branch", "HEAD")).strip() or "HEAD"


def ownership(plan, p, wt=None, base=None):
    wt = wt or p.get("worktree")
    if not wt or not os.path.isdir(wt):
        return None, f"{p['id']} has no worktree (scout or not launched)"
    files = changed_files(wt, base or phase_base(plan, p, wt))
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
    msg = take_opt(args, "--message")
    if len(args) != 1:
        die("usage: team.sh merge REPO ID [--message MSG]")
    d = plan.load()
    p = phase_of(d, args[0])
    pid, wt_name = p["id"], p.get("wt_name") or p["id"]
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
    if git(p["worktree"], "status", "--porcelain").strip():
        rc, out, err = sh("worktree.sh", "commit", plan.repo, wt_name, msg or f"Phase {pid}: {p.get('result') or 'done'}")
        if rc != 0:
            die(f"commit failed:\n{err}{out}")
        print(out.strip())
    target = d.get("integration_branch")
    rc, out, err = sh("worktree.sh", "merge", plan.repo, wt_name, *(["--into", target] if target else []))
    print((out + err).strip())
    if rc != 0:
        sys.exit(rc)
    plan.set_phase(pid, status="merged", worktree=None)
    try:
        ledger.verdict(plan.ledger_path, p.get("run_name") or pid, "pass", p.get("round"))
    except SystemExit:
        pass  # no rounds logged (e.g. phase done by hand)
    rc, out, err = sh("worktree.sh", "remove", plan.repo, wt_name)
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
    rows = [r for r in ledger.read(plan.ledger_path) if r["type"] == "round"]

    def mine(pid, name):
        return name in (pid, f"review-{pid}") or str(name).startswith(pid + "--")
    tot = dict(rounds=0, tokens=0, seconds=0)
    print("phase\ttier\tstatus\trounds\ttokens\tseconds\tmodels")
    for p in d["phases"]:
        rs = [r for r in rows if mine(p["id"], r.get("name"))]
        models = []
        for r in rs:
            if r.get("model") and r["model"] not in models:
                models.append(r["model"])
        n, tok, sec = len(rs), sum(int(r.get("tokens") or 0) for r in rs), sum(int(r.get("seconds") or 0) for r in rs)
        tot["rounds"] += n; tot["tokens"] += tok; tot["seconds"] += sec
        print(f"{p['id']}\t{p.get('tier')}\t{p.get('status', 'pending')}\t{n}\t{tok}\t{sec}\t{' > '.join(models) or '-'}")
    print(f"TOTAL\t\t\t{tot['rounds']}\t{tot['tokens']}\t{tot['seconds']}")


# ---------- second opinion ----------
def snapshot_commit(wt):
    """A commit of the worktree as it is now (tracked + untracked, not ignored), without touching its index."""
    with tempfile.TemporaryDirectory() as tmp:
        env = {"GIT_INDEX_FILE": os.path.join(tmp, "index")}
        git(wt, "read-tree", "HEAD", env=env)
        git(wt, "add", "-A", env=env)
        tree = git(wt, "write-tree", env=env).strip()
    return git(wt, "-c", "user.name=agy-delegate", "-c", "user.email=agy-delegate@localhost",
               "commit-tree", tree, "-p", "HEAD", "-m", "agy-delegate review snapshot").strip()


def cmd_second_opinion(plan, args):
    rest, extra = split_extra(args)
    tier = take_opt(rest, "--tier")
    if len(rest) != 1:
        die("usage: team.sh second-opinion REPO ID [--tier T] [-- delegate args]")
    d = plan.load()
    p = phase_of(d, rest[0])
    pid, wt = p["id"], p.get("worktree")
    if not wt or not os.path.isdir(wt):
        die(f"{pid} has no worktree to review")
    base = phase_base(plan, p, wt)
    snap = snapshot_commit(wt)
    if not snap:
        die("could not snapshot the worktree")
    diff = git(wt, "diff", base, snap)
    limit = int(os.environ.get("AGY_REVIEW_DIFF_CHARS", "20000"))  # the brief goes in argv
    if len(diff) > limit:
        diff = diff[:limit] + f"\n… diff truncated at {limit} chars; read the files for the rest\n"
    task = os.path.join(plan.dir, p.get("brief") or f"brief-{pid}.md")
    task_text = open(task, encoding="utf-8", errors="replace").read() if os.path.isfile(task) else "(brief not found)"
    tpl = open(os.path.join(HERE, "..", "references", "briefs", "reviewer.md"), encoding="utf-8").read()
    brief_text = (tpl.replace("{{TASK}}", task_text.strip()).replace("{{OWNS}}", ", ".join(p.get("owns", [])) or "-")
                  .replace("{{DIFF}}", diff.strip() or "(empty diff)"))
    n = int(p.get("round", 1))
    brief = os.path.join(plan.dir, f"review-{pid}-{n}.md")
    with open(brief, "w", encoding="utf-8") as f:
        f.write(brief_text)
    env = {"AGY_PICK_EXCLUDE": p["model"]} if p.get("model") else {}
    args = ["--repo", wt, "--log-dir", plan.dir, "--name", f"review-{pid}", "--round", "1", "--brief", brief,
            "--tier", tier or (p["tier"] if p["tier"] in TIERS - {"claude", "scout"} else "moderate"),
            "--read-only", "--at", snap, "--no-advice", "--role", "reviewer"]
    proc, lines, th = start_delegate(args + extra, env=env)
    rc = proc.wait(); th.join()
    print(f"TEAM {pid}: second opinion exit {rc}; findings in .agy/map-review-{pid}.md (Claude decides)")
    sys.exit(rc)


# ---------- race (best of N) ----------
def verify_variant(plan, p, wt):
    args = [wt, "--phase", p["id"]]
    bl = os.path.join(plan.dir, "baseline.txt")
    if os.path.isfile(bl):
        args += ["--baseline", bl]
    rc, out, err = sh("verify.sh", *args)
    return rc, out


def diff_lines(wt, base):
    git(wt, "add", "-A", "-N")  # intent-to-add: untracked files show in the diff, nothing is staged
    n = 0
    for l in git(wt, "diff", "--numstat", base).splitlines():
        a, b = (l.split("\t") + ["0", "0"])[:2]
        n += (int(a) if a.isdigit() else 0) + (int(b) if b.isdigit() else 0)
    return n


def apply_pick(plan, pid, vname):
    d = plan.load()
    p = phase_of(d, pid)
    race = p.get("race") or {}
    if vname not in race:
        die(f"{pid} has no race variant '{vname}' (have: {', '.join(race) or 'none'})")
    v = race[vname]
    plan.set_phase(pid, status="review", wt_name=vname, run_name=vname, worktree=v["worktree"], base=v["base"],
                   model=v["model"], conversation_id=v["conversation_id"], round=1, last_exit=v["exit"],
                   result=v.get("result"))
    for other in race:
        if other != vname:
            sh("worktree.sh", "remove", plan.repo, other, "--force")
    print(f"TEAM {pid}: picked {vname} ({v['model']}); other variants removed")


def cmd_race(plan, args):
    rest, extra = split_extra(args)
    models = take_opt(rest, "--models")
    tiers = take_opt(rest, "--tiers")
    if len(rest) != 1:
        die("usage: team.sh race REPO ID [--models M1,M2 | --tiers T1,T2] [-- delegate args]")
    d = plan.load()
    p, brief = launchable(plan, d, rest[0])
    pid = p["id"]
    if p["tier"] == "scout":
        die("race a build phase, not a scout")
    if models:
        specs = [dict(model=m, tier=p["tier"]) for m in models.split(",") if m]
    elif tiers:
        specs = [dict(model=None, tier=t) for t in tiers.split(",") if t]
    else:  # same tier, two different models
        rc, m1, err = sh("pick-model.sh", "--tier", p["tier"])
        if rc != 0:
            die(err)
        rc, m2, err = sh("pick-model.sh", "--tier", p["tier"], env={"AGY_PICK_EXCLUDE": m1.strip()})
        specs = [dict(model=m1.strip(), tier=p["tier"])] + ([dict(model=m2.strip(), tier=p["tier"])]
                                                            if rc == 0 and m2.strip() != m1.strip() else [])
        if len(specs) < 2:
            die(f"only one model fits tier {p['tier']} on this plan; use --models or --tiers")
    if len(specs) < 2:
        die("a race needs at least 2 variants")
    for s_ in specs:
        if s_["tier"] not in TIERS - {"claude", "scout"}:
            die(f"bad tier: {s_['tier']}")
    names = [f"{pid}--{chr(97 + i)}" for i in range(len(specs))]
    plan.set_phase(pid, status="running", round=1, started=time.strftime("%Y-%m-%dT%H:%M:%S"))
    runs = []
    for vname, spec in zip(names, specs):
        wt = add_worktree(plan, vname)
        a = ["--repo", wt, "--log-dir", plan.dir, "--name", vname, "--brief", brief, "--tier", spec["tier"],
             "--round", "1", "--no-advice"] + (["--model", spec["model"]] if spec["model"] else [])
        runs.append((vname, wt, spec) + start_delegate(a + extra, prefix=f"[{vname}] "))
    race, table = {}, []
    for vname, wt, spec, proc, lines, th in runs:
        rc = proc.wait(); th.join()
        r = parse(lines)
        base = r["base"] or phase_base(plan, p, wt)
        vrc, vout = verify_variant(plan, p, wt) if rc in (0, 6, 7) else (None, "")
        bad, _ = ownership(plan, p, wt, base)
        size = diff_lines(wt, base)
        ok = rc == 0 and vrc == 0 and not bad
        race[vname] = dict(worktree=wt, base=base, model=r["model"], conversation_id=r["conversation_id"],
                           exit=rc, verify=vrc, outside_owns=bad or [], lines=size, passed=ok,
                           result=result_line(r["report"]))
        table.append((vname, r["model"] or "-", rc, "-" if vrc is None else vrc, len(bad or []), size, ok))
    plan.set_phase(pid, race=race, status="review")
    print("variant\tmodel\texit\tverify\toutside_owns\tdiff_lines\tpassed")
    for row in table:
        print("\t".join(str(x) for x in row))
    winners = sorted((v for v in race.items() if v[1]["passed"]), key=lambda kv: kv[1]["lines"])
    if not winners:
        plan.set_phase(pid, status="failed")
        print(f"TEAM {pid}: no variant passed; inspect the worktrees, then `team.sh pick REPO {pid} <variant>` or relaunch")
        sys.exit(1)
    apply_pick(plan, pid, winners[0][0])


def cmd_pick(plan, args):
    if len(args) != 2:
        die("usage: team.sh pick REPO ID VARIANT")
    apply_pick(plan, args[0], args[1])


CMDS = {"validate": cmd_validate, "status": cmd_status, "next": cmd_next, "launch": cmd_launch, "fix": cmd_fix,
        "check": cmd_check, "merge": cmd_merge, "set": cmd_set, "report": cmd_report,
        "second-opinion": cmd_second_opinion, "race": cmd_race, "pick": cmd_pick}

if __name__ == "__main__":
    if len(sys.argv) < 3 or sys.argv[1] not in CMDS:
        die(__doc__.strip())
    CMDS[sys.argv[1]](Plan(sys.argv[2]), sys.argv[3:])
