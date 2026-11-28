"""Claude Code Stop hook for agy-delegate: before Claude ends its turn, remind it (once) of Gemini work
in this repo that it has not dealt with: delegate/ask/review runs still in flight, and plan.json phases
that are running or waiting for Claude's review. Silent (exit 0, no output) when there is nothing.

Reads the hook's JSON on stdin (cwd, stop_hook_active). Blocks at most once in a row: when Claude is
already continuing because of a Stop hook, it lets the turn end, so this can never loop.
Off with AGY_STOP_GUARD=0.
"""
import json, os, subprocess, sys

[s.reconfigure(newline="\n") for s in (sys.stdout, sys.stderr) if hasattr(s, "reconfigure")]


def alive(slot):
    try:
        if os.name == "nt":
            wp = open(os.path.join(slot, "winpid")).read().strip()
            import ctypes
            k = ctypes.windll.kernel32
            h = k.OpenProcess(0x1000, False, int(wp))  # PROCESS_QUERY_LIMITED_INFORMATION
            if not h:
                return False
            code = ctypes.c_ulong()
            ok = k.GetExitCodeProcess(h, ctypes.byref(code))
            k.CloseHandle(h)
            return bool(ok) and code.value == 259  # STILL_ACTIVE
        os.kill(int(open(os.path.join(slot, "pid")).read().strip()), 0)
        return True
    except (OSError, ValueError, AttributeError):
        return False


def native(path):
    """Git Bash on Windows may hand out /c/… or /tmp/… paths; native Python and git need C:/…."""
    if os.name == "nt" and path and path.startswith("/"):
        try:
            return subprocess.run(["cygpath", "-ml", path], text=True, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL).stdout.strip() or path
        except OSError:
            pass
    return path


def main_repo(cwd):
    def git(*a):
        r = subprocess.run(["git", "-C", cwd, *a], text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        return r.stdout.strip() if r.returncode == 0 else ""
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir")
    return os.path.dirname(common) if common else ""


def same(a, b):
    # realpath also expands Windows 8.3 short names (THINHP~1 -> Thinh Phat), so both spellings match
    n = lambda p: os.path.normcase(os.path.realpath(native(p)))
    return n(a) == n(b)


def main():
    if os.environ.get("AGY_STOP_GUARD", "1") == "0":
        return
    try:
        hook = json.load(sys.stdin)
    except ValueError:
        hook = {}
    if hook.get("stop_hook_active"):
        return
    cwd = native(hook.get("cwd") or os.getcwd())
    repo = main_repo(cwd)
    if not repo:
        return
    agy = os.path.join(repo, ".agy")
    if not os.path.isdir(agy):
        return
    notes = []
    slots = os.path.join(os.environ.get("AGY_DELEGATE_CACHE") or os.path.expanduser("~/.cache/agy-delegate"), "slots")
    running = []
    if os.path.isdir(slots):
        for s in sorted(os.listdir(slots)):
            d = os.path.join(slots, s)
            try:
                ld = open(os.path.join(d, "logdir"), encoding="utf-8").read().strip()
                what = open(os.path.join(d, "what"), encoding="utf-8").read().strip()
            except OSError:
                continue
            if same(ld, agy) and alive(d):
                running.append(what)
    if running:
        notes.append("Gemini runs still in flight in this repo: " + "; ".join(running) +
                     ". You will be notified when each finishes; tell the user what is running and what you will do with the result.")
    plan = os.path.join(agy, "plan.json")
    if os.path.isfile(plan):
        try:
            ph = json.load(open(plan, encoding="utf-8")).get("phases", [])
        except ValueError:
            ph = []
        review = [p.get("id") for p in ph if p.get("status") == "review"]
        busy = [p.get("id") for p in ph if p.get("status") in ("running", "fixing")]
        if review:
            notes.append("plan.json phases waiting for your review: " + ", ".join(map(str, review)) +
                         " (verify, check, then fix or merge them; or tell the user why not).")
        if busy and not running:
            notes.append("plan.json says these phases are running but no worker is alive: " + ", ".join(map(str, busy)) +
                         " (check `team.sh status`; relaunch or mark them failed).")
    if notes:
        print(json.dumps({"decision": "block", "reason": "agy-delegate: " + " ".join(notes)}))


if __name__ == "__main__":
    main()
