"""Portable `timeout` for systems without GNU coreutils (macOS): python3 timeout.py DURATION CMD [ARGS...]
DURATION: 90, 30s, 20m, 1h, 1d. Kills the whole process group (test runners fork workers that would
otherwise keep the output pipe open). Exit: the command's exit code, or 124 on timeout (like GNU timeout)."""
import os, re, shutil, signal, subprocess, sys

def seconds(v):
    m = re.fullmatch(r"(\d+(?:\.\d+)?)([smhd]?)", v.strip())
    if not m:
        sys.exit(f"timeout.py: bad duration {v!r}")
    return float(m.group(1)) * {"": 1, "s": 1, "m": 60, "h": 3600, "d": 86400}[m.group(2)]

_pgid = []  # remembered: by the second (KILL) pass the shell itself is gone and ps can't map it any more


def msys_group_kill(p, name):
    """Git Bash / MSYS2 on Windows: the shell's children (fork emulation) are not its children in the
    Windows process tree, so taskkill /T misses them, but they share its MSYS process group. Find that group
    with MSYS's own `ps -W` and signal it with MSYS's `kill`, like GNU timeout does. True if it worked."""
    exe = shutil.which(sys.argv[2]) or sys.argv[2]
    tools = os.path.dirname(os.path.abspath(exe))
    ps, kl = os.path.join(tools, "ps.exe"), os.path.join(tools, "kill.exe")
    if not (os.path.isfile(ps) and os.path.isfile(kl)):
        return False
    if _pgid:
        return subprocess.run([kl, f"-{name}", "--", f"-{_pgid[0]}"], stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL).returncode == 0
    try:
        out = subprocess.run([ps, "-W"], text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return False
    for line in out.splitlines():
        t = line.split()
        if t and not t[0].isdigit():  # a status letter (I, S, O) may lead the row
            t = t[1:]
        if len(t) >= 4 and t[3] == str(p.pid) and t[2].isdigit():
            _pgid.append(t[2])
            r = subprocess.run([kl, f"-{name}", "--", f"-{t[2]}"], stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL)
            return r.returncode == 0
    return False


def kill(p, name):
    """name: "TERM" or "KILL" (Windows' signal module has no SIGKILL, so no signal constants here)."""
    try:
        if os.name == "nt":
            msys_group_kill(p, name)
            # native children, and anything the group kill missed: kill the Windows process tree
            r = subprocess.run(["taskkill", "/T", "/F", "/PID", str(p.pid)],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if r.returncode != 0 and p.poll() is None:
                p.kill()  # TerminateProcess on Windows
        else:
            os.killpg(p.pid, getattr(signal, "SIG" + name))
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
    kill(p, "TERM")
    try:
        p.wait(timeout=10)
        if os.name == "nt":
            kill(p, "KILL")  # MSYS group members that ignored TERM still hold the output pipe
    except subprocess.TimeoutExpired:
        kill(p, "KILL")
        p.wait()
    sys.exit(124)
except KeyboardInterrupt:
    kill(p, "TERM")
    sys.exit(130)
