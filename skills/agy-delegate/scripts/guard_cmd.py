"""agy PreToolUse hook: deny shell commands that destroy work or leave the machine.

delegate.sh loads it for each run through a throwaway --add-dir (probed on agy 1.6.0), so neither the user's
agy config nor the repo changes. Denied commands go to the log file named in argv[1]; delegate.sh prints them.
shortcut: a pattern check against accidents, not a sandbox (a script file can still do anything); replace it
when agy can restrict writes on Windows.
"""
import json, re, sys

GIT = r"(?:\"(?:[^\"]*[\\/])?git(?:\.exe)?\"|(?:\S*[\\/])?git(?:\.exe)?)(?:\s+-[cC]\s+(?:\"[^\"]*\"|'[^']*'|\S+)|\s+--?[\w-]+(?:=\S+)?)*\s+"
RULES = [(re.compile(p, re.I if i else 0), why) for p, i, why in (
    (GIT + r"push\b", 0, "pushing is Claude's job"),
    (GIT + r"reset\b.*\s--hard\b", 0, "git reset --hard throws away work"),
    (GIT + r"clean\b.*\s(?:-\w*f|--force)", 0, "git clean -f deletes untracked work"),
    (GIT + r"checkout\b.*\s(?:--|\.|-\w*f|--force)(?:\s|$)", 0, "this checkout throws away uncommitted work"),
    (GIT + r"restore\b(?=(?:.*\s(?:--worktree|-W)\b|(?!.*\s(?:--staged|-S)\b)))", 0, "git restore throws away uncommitted work"),
    (GIT + r"stash\s+(?:drop|clear)\b", 0, "dropping a stash throws away work"),
    (r"rm\b.*\s(?:-\w*[rR]|--recursive\b)", 0, "recursive delete; delete the files you created by name"),
    (r"(?:Remove-Item|rm|ri|del|erase|rd|rmdir)\b.*\s-r(?:e(?:c\w*)?)?\b", 1, "recursive delete; delete the files you created by name"),
    (r"(?:rd|rmdir|del|erase)\b.*\s/s\b", 1, "recursive delete; delete the files you created by name"),
)]
SHELL = re.compile(r"(?:\S*[\\/])?(?:bash|sh|zsh|cmd|powershell|pwsh)(?:\.exe)?\s+(.*)", re.I | re.S)
PREFIX = re.compile(r"(?:(?:sudo|env|command|exec|time|then|do|else|xargs)\s+|\w+=\S*\s+|[&({!]\s*)+")
# separators outside quotes; a quoted "git push" (echo, grep, a commit message) is text, not a command
SPLIT = re.compile(r"""((?:"(?:\\.|[^"\\])*"|'[^']*'|[^;&|\n"'])+)""")


def denied(command, depth=0):
    """Reason to deny command, or None."""
    for part in SPLIT.findall(command):
        part = PREFIX.sub("", part.strip(), count=1) if PREFIX.match(part.strip()) else part.strip()
        for rule, why in RULES:
            if rule.match(part):
                return why
        inner = SHELL.match(part)
        if inner and depth < 3:  # bash -c "...", cmd /c ..., powershell -Command "..."
            arg = inner.group(1)
            m = re.search(r"(?:^|\s)(?:-[a-z]*c|/c|-comm\w*)\s+(.*)", arg, re.I | re.S) if arg[:1] in "-/" else None
            text = (m.group(1) if m else re.sub(r"^(?:(?:--?|/)[\w-]+\s+)+", "", arg)).strip()
            if text[:1] in "\"'" and text[-1:] == text[:1]:
                text = text[1:-1]
            why = denied(text, depth + 1)
            if why:
                return why
    return None


def main():
    try:
        args = json.loads(sys.stdin.buffer.read().decode("utf-8"))["toolCall"]["args"]
        command = args["CommandLine"]
        why = denied(command)
    except Exception as e:  # agy lets the command run if a hook crashes, so a broken check must answer "deny"
        command, why = "?", f"guard could not read the command ({type(e).__name__})"
    if why:
        try:
            with open(sys.argv[1], "a", encoding="utf-8", newline="\n") as f:
                f.write(f"{' '.join(command.split())[:200]}  ({why})\n")
        except (OSError, IndexError):
            pass
        print(json.dumps({"decision": "deny", "reason": f"agy-delegate guard: {why}. Do not work around it; list it in `unsure`."}))
    else:
        print("{}")


if __name__ == "__main__":
    main()
