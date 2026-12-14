"""Governance for teams that self-host MindWheel: an append-only audit log of what Claude, factories and the kb CLI
did outside the knowledge base, and the policy file that says what needs the user's confirmation.

The audit log is `<KB root>/audit/<YYYY-MM>-<machine>.jsonl`: one JSON object per line, each carrying the SHA-256 of
the line before it in that file (`prev`), so `kb audit verify` notices a line changed or taken out. Nothing is ever rewritten.

The policy is `mindwheel-policy.json`, in the KB root (the instance's) and in a repository's `knowledgebase/` folder
(the team's, committed with the code). Both count, and the stricter value wins. See docs/format.md.
"""
from __future__ import annotations

import datetime as dt
import hashlib
import json
import os
import re
import shlex
import subprocess
from pathlib import Path

POLICY_FILE = "mindwheel-policy.json"

# The actions the audit log and the policy's `confirm` list name.
ACTIONS = {
    "git.push": "push to a git remote",
    "git.merge": "merge branches",
    "git.branch.delete": "delete a branch",
    "pr.vote": "vote on a pull request",
    "pr.comment": "comment on a pull request",
    "pr.complete": "complete (merge) a pull request",
    "pr.close": "close or abandon a pull request",
    "tracker.write": "change the work-item tracker",
}

# kb commands that change something outside the KB, as (command, action) → audit action.
KB_ACTIONS = {
    ("pr", "vote"): "pr.vote", ("pr", "reply"): "pr.comment", ("pr", "comment"): "pr.comment",
    ("pr", "thread"): "pr.comment", ("pr", "complete"): "pr.complete", ("pr", "cleanup"): "git.branch.delete",
    ("tracker", "note"): "tracker.write", ("tracker", "task-state"): "tracker.write", ("tracker", "state"): "tracker.write",
    ("tracker", "tag"): "tracker.write", ("tracker", "start"): "tracker.write", ("tracker", "resolve"): "tracker.write",
    ("tracker", "assign"): "tracker.write", ("tracker", "move"): "tracker.write",
    ("backlog", "create"): "tracker.write", ("backlog", "link"): "tracker.write",
}

# ---------------------------------------------------------------- classifying shell commands

_SEPARATORS = re.compile(r"\s*(?:&&|\|\||;|\||\n)\s*")
_ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")


def _segments(command: str) -> list[list[str]]:
    out = []
    for part in _SEPARATORS.split(command or ""):
        try:
            words = shlex.split(part, comments=True)
        except ValueError:
            words = part.split()
        while words and (_ASSIGNMENT.match(words[0]) or words[0] in ("sudo", "command", "exec", "time", "env")):
            words = words[1:]
        if words:
            out.append(words)
    return out


def _git_words(words: list[str]) -> list[str]:
    """`git -C dir --no-pager push …` → `push …`."""
    rest = words[1:]
    while rest and rest[0].startswith("-"):
        rest = rest[2:] if rest[0] in ("-C", "-c", "--git-dir", "--work-tree") else rest[1:]
    return rest


def classify(command: str) -> list[dict]:
    """The outside actions a shell command takes, each `{"action", "target", "via"}`. `via` is "kb" for the kb CLI's
    own commands, which log themselves."""
    found = []
    for words in _segments(command):
        tool = os.path.basename(words[0])
        if tool == "git":
            rest = _git_words(words)
            sub = rest[0] if rest else ""
            args = rest[1:]
            if sub == "push":
                deleting = "--delete" in args or "-d" in args or any(a.startswith(":") and len(a) > 1 for a in args)
                found.append({"action": "git.branch.delete" if deleting else "git.push", "target": _target(args), "via": "git"})
            elif sub == "merge" and not any(a in ("--abort", "--continue", "--quit") for a in args):
                found.append({"action": "git.merge", "target": _target(args), "via": "git"})
            elif sub == "branch" and any(a in ("-d", "-D", "--delete") for a in args):
                found.append({"action": "git.branch.delete", "target": _target(args), "via": "git"})
        elif tool == "gh" and len(words) >= 3:
            area, verb = words[1], words[2]
            if area == "pr":
                action = {"merge": "pr.complete", "review": "pr.vote", "comment": "pr.comment", "close": "pr.close"}.get(verb)
                if action:
                    found.append({"action": action, "target": _target(words[3:]), "via": "gh"})
            elif area == "issue" and verb in ("create", "edit", "close", "reopen", "comment", "delete", "transfer"):
                found.append({"action": "tracker.write", "target": _target(words[3:]), "via": "gh"})
        elif tool == "glab" and len(words) >= 3 and words[1] == "mr":
            action = {"merge": "pr.complete", "approve": "pr.vote", "note": "pr.comment", "close": "pr.close"}.get(words[2])
            if action:
                found.append({"action": action, "target": _target(words[3:]), "via": "glab"})
        elif tool == "az" and len(words) >= 4:
            joined = " ".join(words[1:4])
            if joined.startswith("repos pr set-vote"):
                found.append({"action": "pr.vote", "target": _flag(words, "--id"), "via": "az"})
            elif joined.startswith("repos pr update"):
                status = _flag(words, "--status")
                action = {"completed": "pr.complete", "abandoned": "pr.close"}.get(status)
                if action or _flag(words, "--auto-complete") == "true":
                    found.append({"action": action or "pr.complete", "target": _flag(words, "--id"), "via": "az"})
            elif joined.startswith("boards work-item create") or joined.startswith("boards work-item update") \
                    or joined.startswith("boards work-item delete"):
                found.append({"action": "tracker.write", "target": _flag(words, "--id"), "via": "az"})
        elif tool in ("kb", "kb.py") or (tool.startswith("python") and len(words) > 1 and words[1].endswith("kb.py")):
            rest = words[1:] if tool in ("kb", "kb.py") else words[2:]
            if len(rest) >= 2 and (action := KB_ACTIONS.get((rest[0], rest[1]))):
                found.append({"action": action, "target": _target(rest[2:]), "via": "kb"})
    return found


def _target(args: list[str]) -> str:
    plain = [a for a in args if not a.startswith("-")]
    return " ".join(plain[:3])[:200]


def _flag(words: list[str], name: str) -> str:
    for i, w in enumerate(words):
        if w == name and i + 1 < len(words):
            return words[i + 1]
        if w.startswith(name + "="):
            return w.split("=", 1)[1]
    return ""


# ---------------------------------------------------------------- the audit log

def audit_dir(root: Path) -> Path:
    return root / "audit"


def _line_hash(line: str) -> str:
    return hashlib.sha256(line.encode("utf-8")).hexdigest()


def _last_line(path: Path) -> str | None:
    try:
        with path.open("rb") as f:
            f.seek(0, os.SEEK_END)
            size = f.tell()
            f.seek(max(0, size - 65536))
            lines = [l for l in f.read().decode("utf-8", "replace").splitlines() if l.strip()]
            return lines[-1] if lines else None
    except OSError:
        return None


def _months(root: Path) -> list[Path]:
    d = audit_dir(root)
    return sorted(d.glob("*.jsonl")) if d.is_dir() else []


def append(root: Path, action: str, target: str = "", *, via: str = "", ok: bool = True, detail: str = "",
           session: str | None = None, now: dt.datetime | None = None) -> dict | None:
    """Adds one record. Never raises: the audit log must not stop the work it records."""
    try:
        now = now or dt.datetime.now(dt.timezone.utc)
        path = audit_dir(root) / f"{now:%Y-%m}-{_machine()}.jsonl"
        prev_line = _last_line(path) if path.exists() else None
        record = {
            "at": now.isoformat(timespec="seconds").replace("+00:00", "Z"),
            "action": action,
            "target": target,
            "via": via,
            "ok": ok,
            "session": session if session is not None else os.environ.get("KB_SESSION_ID", "").strip(),
            "scope": os.environ.get("KB_SCOPE", "").strip(),
            "detail": detail[:300],
            "prev": _line_hash(prev_line) if prev_line else "",
        }
        record = {k: v for k, v in record.items() if v not in ("", None) or k in ("prev", "ok")}
        path.parent.mkdir(parents=True, exist_ok=True)
        line = json.dumps(record, ensure_ascii=False, sort_keys=True)
        with path.open("a", encoding="utf-8") as f:
            f.write(line + "\n")
        return record
    except OSError:
        return None


def _machine() -> str:
    """Each Mac writes its own file, so a knowledge base synced between Macs (`kb mirror`) never conflicts on it."""
    import socket
    return re.sub(r"[^A-Za-z0-9-]+", "-", socket.gethostname().split(".")[0]).strip("-").lower()[:40] or "mac"


def records(root: Path) -> list[dict]:
    out = []
    for path in _months(root):
        for line in path.read_text(encoding="utf-8").splitlines():
            if line.strip():
                try:
                    out.append(json.loads(line))
                except ValueError:
                    out.append({"action": "?", "detail": "unreadable line"})
    return sorted(out, key=lambda r: str(r.get("at", "")))


def verify(root: Path) -> list[str]:
    """Where a file's chain breaks: a line changed, taken out or put in. Empty when the log is whole."""
    problems = []
    for path in _months(root):
        prev = None
        for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if not line.strip():
                continue
            try:
                record = json.loads(line)
            except ValueError:
                problems.append(f"{path.name}:{n}: not JSON")
                prev = line
                continue
            want = _line_hash(prev) if prev is not None else ""
            if record.get("prev", "") != want:
                problems.append(f"{path.name}:{n}: doesn't follow the line before it (changed, removed or added)")
            prev = line
    return problems


# ---------------------------------------------------------------- the policy

DEFAULT_POLICY = {
    "tools": {"allow": [], "deny": []},
    "confirm": [],
    "meetings": {"transcription": True, "screenReading": True},
    "retention": {"transcriptsDays": None, "pastedImagesDays": None},
    "factories": {"budgetUSD": None},
}


def _read(path: Path) -> dict | None:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) else None


def repo_root(cwd: Path) -> Path | None:
    try:
        r = subprocess.run(["git", "-C", str(cwd), "rev-parse", "--show-toplevel"], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return Path(r.stdout.strip()) if r.returncode == 0 and r.stdout.strip() else None


def policy_paths(root: Path, cwd: Path | None) -> list[Path]:
    paths = [root / POLICY_FILE, root / "shared" / POLICY_FILE]
    repo = repo_root(cwd) if cwd else None
    if repo:
        paths.append(repo / "knowledgebase" / POLICY_FILE)
    return [p for p in paths if p.is_file()]


def _min(a, b):
    nums = [x for x in (a, b) if isinstance(x, (int, float)) and not isinstance(x, bool) and x >= 0]
    return min(nums) if nums else None


def merge(policies: list[dict]) -> dict:
    """The stricter of every value: allowed only if every file allows it, the shortest retention, the smallest budget."""
    out = json.loads(json.dumps(DEFAULT_POLICY))
    allow_sets = []
    for p in policies:
        tools = p.get("tools") if isinstance(p.get("tools"), dict) else {}
        if isinstance(tools.get("allow"), list) and tools["allow"]:
            allow_sets.append([str(t) for t in tools["allow"]])
        out["tools"]["deny"] += [str(t) for t in tools.get("deny") or [] if isinstance(t, str)]
        out["confirm"] += [str(c) for c in p.get("confirm") or [] if isinstance(c, str)]
        meetings = p.get("meetings") if isinstance(p.get("meetings"), dict) else {}
        for key in ("transcription", "screenReading"):
            if meetings.get(key) is False:
                out["meetings"][key] = False
        retention = p.get("retention") if isinstance(p.get("retention"), dict) else {}
        for key in ("transcriptsDays", "pastedImagesDays"):
            out["retention"][key] = _min(out["retention"][key], retention.get(key))
        factories = p.get("factories") if isinstance(p.get("factories"), dict) else {}
        out["factories"]["budgetUSD"] = _min(out["factories"]["budgetUSD"], factories.get("budgetUSD"))
    if allow_sets:
        common = set(allow_sets[0])
        for s in allow_sets[1:]:
            common &= set(s)
        out["tools"]["allow"] = sorted(common)
    out["tools"]["deny"] = sorted(set(out["tools"]["deny"]))
    out["confirm"] = sorted({c for c in out["confirm"] if c in ACTIONS or c == "*"})
    return out


def load_policy(root: Path, cwd: Path | None = None) -> tuple[dict, list[Path]]:
    paths = policy_paths(root, cwd)
    return merge([d for d in (_read(p) for p in paths) if d is not None]), paths


def needs_confirmation(policy: dict, action: str) -> bool:
    confirm = policy.get("confirm") or []
    return "*" in confirm or action in confirm


# ---------------------------------------------------------------- one-time grants from the MindWheel app

def grants_file(crew_dir: str | None) -> Path | None:
    return Path(crew_dir) / "policy-grants.json" if crew_dir else None


def take_grant(crew_dir: str | None, session: str, command: str, now: dt.datetime | None = None) -> bool:
    """Whether the user allowed this exact command once in this session (MindWheel's Allow button), using it up."""
    path = grants_file(crew_dir)
    if not path or not session:
        return False
    try:
        grants = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    now = now or dt.datetime.now(dt.timezone.utc)
    kept, used = [], False
    for g in grants if isinstance(grants, list) else []:
        try:
            at = dt.datetime.fromisoformat(str(g.get("at", "")).replace("Z", "+00:00"))
        except ValueError:
            continue
        if now - at > dt.timedelta(minutes=30):
            continue
        if not used and g.get("session") == session and str(g.get("command", "")).strip() == command.strip():
            used = True
            continue
        kept.append(g)
    if used:
        try:
            path.write_text(json.dumps(kept, indent=2), encoding="utf-8")
        except OSError:
            pass
    return used


def confirmation_reason(action: str, paths: list[Path]) -> str:
    where = ", ".join(p.name if p.parent.name != "knowledgebase" else "knowledgebase/" + p.name for p in paths) or POLICY_FILE
    return (f"The policy ({where}) asks the user to confirm before Claude may {ACTIONS.get(action, action)}. "
            "Tell the user what you want to run and why, and wait: in MindWheel they allow it with the button under "
            "this message, and then you run the same command again.")
