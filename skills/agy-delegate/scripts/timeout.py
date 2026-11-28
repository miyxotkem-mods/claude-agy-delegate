"""Portable `timeout` for systems without GNU coreutils (macOS): python3 timeout.py DURATION CMD [ARGS...]
DURATION: 90, 30s, 20m, 1h, 1d. Kills the whole process group (test runners fork workers that would
otherwise keep the output pipe open). Exit: the command's exit code, or 124 on timeout (like GNU timeout)."""
import os, re, signal, subprocess, sys

def seconds(v):
    m = re.fullmatch(r"(\d+(?:\.\d+)?)([smhd]?)", v.strip())
    if not m:
        sys.exit(f"timeout.py: bad duration {v!r}")
    return float(m.group(1)) * {"": 1, "s": 1, "m": 60, "h": 3600, "d": 86400}[m.group(2)]

def kill(p, sig):
    try:
        if os.name == "nt":
            # Windows has no process groups to signal: kill the whole tree (bash -c and the test runner it
            # started keep the output pipe open otherwise)
            r = subprocess.run(["taskkill", "/T", "/F", "/PID", str(p.pid)],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if r.returncode != 0:
                p.kill()
        else:
            os.killpg(p.pid, sig)
    except (ProcessLookupError, PermissionError, OSError):
        pass

if len(sys.argv) < 3:
    sys.exit("usage: timeout.py DURATION CMD [ARGS...]")
limit = seconds(sys.argv[1])
flags = getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0) if os.name == "nt" else 0
p = subprocess.Popen(sys.argv[2:], start_new_session=(os.name != "nt"), creationflags=flags)
try:
    sys.exit(p.wait(timeout=limit))
except subprocess.TimeoutExpired:
    kill(p, signal.SIGTERM)
    try:
        p.wait(timeout=10)
    except subprocess.TimeoutExpired:
        kill(p, signal.SIGKILL)
        p.wait()
    sys.exit(124)
except KeyboardInterrupt:
    kill(p, signal.SIGTERM)
    sys.exit(130)
