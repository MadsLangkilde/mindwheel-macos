"""`kb mirror`: one person's knowledge base on several Macs, kept in step through a git remote they own.

Nothing runs unless they set it up (`kb mirror setup --remote <url>`), and nothing goes anywhere but that remote. A sync
commits what changed on this Mac, fetches, merges and pushes. Whatever is on this Mac's disk is the truth: when both
Macs changed the same lines, this Mac's file is kept as it is, and the other Mac's version is saved under
`.mirror-conflicts/<time>/` (outside the sections, so it never shows up as an entry) and reported, so nothing is lost.
"""
from __future__ import annotations

import datetime as dt
import json
import os
import socket
import subprocess
from pathlib import Path

REMOTE = "mindwheel"
CONFLICTS = ".mirror-conflicts"
# Machine-local files that never travel: git's own, editor droppings, and what each Mac rebuilds itself.
IGNORE = [".DS_Store", "*.swp", "__pycache__/", ".kb-cache/", ".mirror-conflicts/"]


class MirrorError(Exception):
    pass


def git(root: Path, *args: str, check: bool = True, env: dict | None = None) -> subprocess.CompletedProcess:
    e = {**os.environ, "GIT_TERMINAL_PROMPT": "0", **(env or {})}
    r = subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True, env=e, timeout=300)
    if check and r.returncode != 0:
        raise MirrorError((r.stderr or r.stdout).strip() or f"git {' '.join(args)} failed")
    return r


def machine() -> str:
    return (socket.gethostname().split(".")[0] or "this Mac")[:40]


def is_repo(root: Path) -> bool:
    return (root / ".git").exists()


def remote_url(root: Path) -> str | None:
    if not is_repo(root):
        return None
    r = git(root, "remote", "get-url", REMOTE, check=False)
    return r.stdout.strip() or None if r.returncode == 0 else None


def branch(root: Path) -> str:
    r = git(root, "symbolic-ref", "--short", "HEAD", check=False)
    return r.stdout.strip() or "main"


def setup(root: Path, url: str, join: bool = False, now: dt.datetime | None = None) -> str:
    """Makes the KB root a git repository if it isn't one, and points the mirror remote at `url`. With `join` (a Mac
    joining the others), what the remote has comes first: this Mac's own copies of those files that differ go to
    .mirror-conflicts/, and files only this Mac has stay and go out with the next sync."""
    if not url.strip():
        raise MirrorError("Give the address of a git repository you own, e.g. git@github.com:you/my-kb.git.")
    fresh = not is_repo(root)
    if fresh:
        git(root, "init", "-q", "-b", "main")
    ignore = root / ".gitignore"
    lines = ignore.read_text(encoding="utf-8").splitlines() if ignore.exists() else []
    missing = [p for p in IGNORE if p not in lines]
    if missing:
        ignore.write_text("\n".join(lines + missing) + "\n", encoding="utf-8")
    if remote_url(root):
        git(root, "remote", "set-url", REMOTE, url.strip())
    else:
        git(root, "remote", "add", REMOTE, url.strip())
    if join:
        return take_remote(root, now or dt.datetime.now())
    return "Set up. `kb mirror sync` sends this Mac's knowledge base there and takes what the others sent." if fresh \
        else "The mirror remote is set. `kb mirror sync` keeps this Mac and the others in step."


def take_remote(root: Path, now: dt.datetime) -> str:
    if git(root, "rev-parse", "--verify", "-q", "HEAD", check=False).returncode == 0:
        raise MirrorError("This knowledge base already has its own history; use `kb mirror sync` instead of joining.")
    git(root, "fetch", "-q", REMOTE)
    remote_branches = [l.strip().split("/", 1)[1] for l in git(root, "branch", "-r").stdout.splitlines()
                       if l.strip().startswith(REMOTE + "/") and "->" not in l]
    if not remote_branches:
        return "The remote is empty: `kb mirror sync` sends this Mac's knowledge base there first."
    name = "main" if "main" in remote_branches else remote_branches[0]
    stamp = now.strftime("%Y-%m-%d-%H%M%S")
    kept = []
    for path in git(root, "ls-tree", "-r", "--name-only", f"{REMOTE}/{name}").stdout.splitlines():
        mine = root / path
        if mine.is_file():
            theirs = git(root, "show", f"{REMOTE}/{name}:{path}", check=False).stdout
            if mine.read_text(encoding="utf-8", errors="replace") != theirs:
                copy = root / CONFLICTS / stamp / path
                copy.parent.mkdir(parents=True, exist_ok=True)
                copy.write_bytes(mine.read_bytes())
                kept.append(path)
    git(root, "checkout", "-q", "-B", name, f"{REMOTE}/{name}", "--force")
    text = "Joined: this Mac now has the knowledge base from the other Macs."
    if kept:
        text += f" Its own different copies of {len(kept)} file{'s' if len(kept) != 1 else ''} are in {CONFLICTS}/{stamp}/."
    return text


def commit_local(root: Path) -> int:
    git(root, "add", "-A")
    changed = [l for l in git(root, "status", "--porcelain").stdout.splitlines() if l.strip()]
    if not changed:
        return 0
    git(root, "commit", "-q", "-m", f"MindWheel on {machine()}: {len(changed)} file{'s' if len(changed) != 1 else ''}",
        env=identity(root))
    return len(changed)


def identity(root: Path) -> dict:
    """A committer for machines with no git identity set; the user's own when there is one."""
    has = git(root, "config", "user.email", check=False).stdout.strip()
    if has:
        return {}
    who = f"MindWheel on {machine()}"
    return {"GIT_AUTHOR_NAME": who, "GIT_COMMITTER_NAME": who, "GIT_AUTHOR_EMAIL": "mindwheel@localhost",
            "GIT_COMMITTER_EMAIL": "mindwheel@localhost"}


def remote_has(root: Path, name: str) -> bool:
    return git(root, "rev-parse", "--verify", "-q", f"{REMOTE}/{name}", check=False).returncode == 0


def resolve_conflicts(root: Path, now: dt.datetime) -> list[str]:
    """Keeps this Mac's side of every conflict and saves the other side under .mirror-conflicts/<time>/."""
    saved = []
    stamp = now.strftime("%Y-%m-%d-%H%M%S")
    for line in git(root, "status", "--porcelain").stdout.splitlines():
        code, path = line[:2], line[3:].strip().strip('"')
        if code not in ("UU", "AA", "DU", "UD", "AU", "UA", "DD"):
            continue
        theirs = git(root, "show", f"MERGE_HEAD:{path}", check=False)
        if theirs.returncode == 0:
            copy = root / CONFLICTS / stamp / path
            copy.parent.mkdir(parents=True, exist_ok=True)
            copy.write_text(theirs.stdout, encoding="utf-8")
            saved.append(path)
        ours = git(root, "cat-file", "-e", f"HEAD:{path}", check=False).returncode == 0
        if ours:
            git(root, "checkout", "--ours", "--", path)
            git(root, "add", "--", path)
        else:
            git(root, "rm", "-q", "--cached", "--ignore-unmatch", "--", path)
            target = root / path
            if target.exists():
                target.unlink()
    return saved


def sync(root: Path, now: dt.datetime | None = None) -> dict:
    """Commit, fetch, merge (this Mac's disk wins), push. Returns what happened."""
    now = now or dt.datetime.now()
    if not remote_url(root):
        raise MirrorError("This knowledge base has no mirror yet: `kb mirror setup --remote <url>` first.")
    if (root / ".git" / "MERGE_HEAD").exists():
        git(root, "merge", "--abort", check=False)
    committed = commit_local(root)
    name = branch(root)
    git(root, "fetch", "-q", REMOTE)
    out = {"committed": committed, "received": 0, "conflicts": [], "pushed": False, "branch": name}
    if remote_has(root, name):
        has_head = git(root, "rev-parse", "--verify", "-q", "HEAD", check=False).returncode == 0
        if not has_head:
            git(root, "reset", "-q", f"{REMOTE}/{name}")
            git(root, "checkout", "-q", "--", ".")
            out["received"] = int(git(root, "rev-list", "--count", "HEAD").stdout.strip() or 0)
        else:
            behind = int(git(root, "rev-list", "--count", f"HEAD..{REMOTE}/{name}").stdout.strip() or 0)
            out["received"] = behind
            if behind:
                merge = git(root, "merge", "--no-edit", "-q", "--allow-unrelated-histories", f"{REMOTE}/{name}",
                            check=False, env=identity(root))
                if merge.returncode != 0:
                    out["conflicts"] = resolve_conflicts(root, now)
                    git(root, "commit", "-q", "--no-edit", env=identity(root))
    ahead = int(git(root, "rev-list", "--count", f"{REMOTE}/{name}..HEAD").stdout.strip() or 0) if remote_has(root, name) \
        else int(git(root, "rev-list", "--count", "HEAD", check=False).stdout.strip() or 0)
    if ahead:
        git(root, "push", "-q", REMOTE, f"HEAD:{name}")
        out["pushed"] = True
    stamp = root / ".git" / "mindwheel-mirror.json"
    stamp.write_text(json.dumps({"at": now.isoformat(timespec="seconds"), **out}), encoding="utf-8")
    return out


def status(root: Path) -> dict:
    url = remote_url(root)
    if not url:
        return {"set_up": False}
    last = {}
    try:
        last = json.loads((root / ".git" / "mindwheel-mirror.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        pass
    changed = len([l for l in git(root, "status", "--porcelain").stdout.splitlines() if l.strip()])
    conflicts = sorted(p.name for p in (root / CONFLICTS).iterdir()) if (root / CONFLICTS).is_dir() else []
    return {"set_up": True, "remote": url, "branch": branch(root), "uncommitted": changed, "last_sync": last.get("at"),
            "last": last, "conflict_folders": conflicts}


def describe(result: dict) -> str:
    bits = []
    if result["committed"]:
        bits.append(f"sent {result['committed']} changed file{'s' if result['committed'] != 1 else ''}")
    if result["received"]:
        bits.append(f"took {result['received']} change{'s' if result['received'] != 1 else ''} from the other Macs")
    text = ("In step: " + ", ".join(bits) + ".") if bits else "Already in step."
    if result["conflicts"]:
        text += (f" {len(result['conflicts'])} file{'s were' if len(result['conflicts']) != 1 else ' was'} changed on both sides; "
                 f"this Mac's version stays, the other is in {CONFLICTS}/: " + ", ".join(result["conflicts"]))
    return text
