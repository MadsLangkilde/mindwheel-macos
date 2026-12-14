"""`kb doctor`: whether everything MindWheel needs is in place, with the fix for what isn't, and `--bundle`, a redacted
diagnostics file for the user to look over and attach to an issue themselves. Nothing is sent anywhere."""
from __future__ import annotations

import datetime as dt
import getpass
import json
import os
import platform
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import zipfile
from dataclasses import asdict, dataclass
from pathlib import Path

import kb

# The newest Claude Code the contract fixtures were recorded with; ClaudeCapabilities.tested in KBCore says the same.
TESTED_CLAUDE = "2.1.346"
REQUIRED_OPTIONS = ["--print", "--input-format", "--output-format", "--verbose", "--session-id", "--resume",
                    "--append-system-prompt", "--allowedTools"]
OPTIONAL_OPTIONS = ["--plugin-dir", "--include-partial-messages", "--no-session-persistence", "--fork-session",
                    "--add-dir", "--mcp-config", "--permission-mode", "--disallowedTools", "--name"]
INSTALL_CLAUDE = ("irm https://claude.ai/install.ps1 | iex" if kb.WINDOWS
                  else "curl -fsSL https://claude.ai/install.sh | bash")


@dataclass
class Check:
    id: str
    title: str
    status: str  # ok, warn, fail
    detail: str = ""
    fix: str = ""


def run_cmd(args: list[str], timeout: float = 20, env: dict | None = None, cwd: str | None = None) -> tuple[int, str, str]:
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=timeout, env=env, cwd=cwd,
                           stdin=subprocess.DEVNULL)
        return r.returncode, r.stdout, r.stderr
    except FileNotFoundError:
        return 127, "", "not found"
    except subprocess.TimeoutExpired:
        return 124, "", f"timed out after {int(timeout)} s"
    except OSError as e:
        return 126, "", str(e)


def version_tuple(text: str) -> tuple[int, ...] | None:
    m = re.match(r"\s*(\d+(?:\.\d+)*)", text or "")
    return tuple(int(x) for x in m.group(1).split(".")) if m else None


def find_claude() -> str | None:
    override = os.environ.get("MINDWHEEL_CLAUDE", "").strip()
    if override:
        return os.path.expanduser(override)
    found = shutil.which("claude")
    if found:
        return found
    home = Path.home()
    candidates = ([home / ".local" / "bin" / "claude.exe"] if kb.WINDOWS else
                  [home / ".local/bin/claude", home / ".claude/local/claude", Path("/opt/homebrew/bin/claude"),
                   Path("/usr/local/bin/claude")])
    return next((str(c) for c in candidates if c.exists()), None)


# ---------------------------------------------------------------- checks


def check_python() -> Check:
    v = sys.version_info
    where = sys.executable
    bundled = ".app/Contents/Resources/python" in where
    detail = f"{platform.python_version()} ({'bundled with MindWheel' if bundled else where})"
    if v < (3, 9):
        return Check("python", "Python", "fail", detail,
                     "MindWheel needs Python 3.9 or later. On a Mac: `xcode-select --install`, or install it from python.org.")
    return Check("python", "Python", "ok", detail)


def check_claude(claude: str | None) -> list[Check]:
    if not claude:
        return [Check("claude", "Claude Code", "fail", "not found on PATH or in the usual install folders",
                      f"Install Claude Code: `{INSTALL_CLAUDE}`, then open a new terminal (or MindWheel) again.")]
    code, out, err = run_cmd([claude, "--version"], timeout=20)
    version = version_tuple(out)
    if code != 0 or not version:
        return [Check("claude", "Claude Code", "fail", f"{claude} doesn't answer --version: {(err or out).strip()[:200]}",
                      f"Reinstall Claude Code: `{INSTALL_CLAUDE}`.")]
    label = ".".join(map(str, version))
    tested = version_tuple(TESTED_CLAUDE)
    checks = []
    if version < tested:
        checks.append(Check("claude", "Claude Code", "warn", f"{label} at {claude}",
                            f"MindWheel was tested with {TESTED_CLAUDE}. Update with `claude update`."))
    else:
        newer = f" (newer than the {TESTED_CLAUDE} MindWheel was tested with)" if version > tested else ""
        checks.append(Check("claude", "Claude Code", "ok", f"{label} at {claude}{newer}"))
    code, help_text, _ = run_cmd([claude, "--help"], timeout=20)
    offered = set(re.findall(r"(?<![\w-])--[A-Za-z][A-Za-z-]*", help_text))
    if code == 0 and len(offered) >= 15:
        missing = [o for o in REQUIRED_OPTIONS if o not in offered]
        optional = [o for o in OPTIONAL_OPTIONS if o not in offered]
        if missing:
            checks.append(Check("claude.options", "Claude Code options", "fail", "missing " + ", ".join(missing),
                                f"MindWheel can't run sessions with this version. Install {TESTED_CLAUDE} or update MindWheel."))
        elif optional:
            checks.append(Check("claude.options", "Claude Code options", "warn", "missing " + ", ".join(optional),
                                "Some features are off with this version (the app says which). Update MindWheel when a newer one is out."))
        else:
            checks.append(Check("claude.options", "Claude Code options", "ok", "every option MindWheel uses is there"))
    code, out, err = run_cmd([claude, "auth", "status", "--json"], timeout=20)
    try:
        status = json.loads(out)
    except ValueError:
        status = None
    if status is None:
        checks.append(Check("claude.auth", "Signed in to Claude", "warn", "couldn't read `claude auth status`",
                            "Run `claude auth status` in Terminal to see whether you're signed in."))
    elif not status.get("loggedIn"):
        checks.append(Check("claude.auth", "Signed in to Claude", "fail", "not signed in",
                            "Run `claude auth login` in Terminal (it opens the browser), or Sign In in MindWheel's setup."))
    else:
        how = " · ".join(x for x in (status.get("authMethod"), status.get("subscriptionType")) if x)
        checks.append(Check("claude.auth", "Signed in to Claude", "ok", how or "signed in"))
    return checks


def check_plugin(claude: str | None, deep: bool) -> list[Check]:
    root = kb.PLUGIN_ROOT
    manifest = root / ".claude-plugin" / "plugin.json"
    try:
        meta = json.loads(manifest.read_text())
    except (OSError, ValueError) as e:
        return [Check("plugin", "MindWheel plugin", "fail", f"{manifest} can't be read: {e}",
                      "Reinstall MindWheel, or point Settings → AI → Plugin folder at a complete checkout.")]
    skills = sorted(p.parent.name for p in (root / "skills").glob("*/SKILL.md"))
    problems = []
    try:
        json.loads((root / "hooks" / "hooks.json").read_text())
    except (OSError, ValueError) as e:
        problems.append(f"hooks/hooks.json: {e}")
    if not os.access(root / "bin" / "kb", os.X_OK) and not kb.WINDOWS:
        problems.append("bin/kb isn't executable")
    detail = f"{meta.get('name')} {meta.get('version', '')} at {root}, {len(skills)} skills".replace("  ", " ")
    if problems:
        return [Check("plugin", "MindWheel plugin", "fail", detail + "; " + "; ".join(problems),
                      "Reinstall MindWheel, or point Settings → AI → Plugin folder at a complete checkout.")]
    checks = [Check("plugin", "MindWheel plugin", "ok", detail)]
    if claude:
        _, listed, _ = run_cmd([claude, "plugin", "list"], timeout=20)
        name = meta.get("name", "mindwheel")
        if f"{name}@" in listed:
            checks.append(Check("plugin.installed", "/mindwheel in Terminal", "ok", "the plugin is installed in Claude Code"))
        else:
            checks.append(Check("plugin.installed", "/mindwheel in Terminal", "warn",
                                "MindWheel's own sessions load the plugin, but Claude Code in Terminal doesn't have it",
                                "MindWheel → Settings → AI → Add to Claude Code, or `/plugin install mindwheel@mindwheel`."))
    if deep and claude:
        checks.append(check_plugin_loads(claude, root, meta.get("name", "mindwheel")))
    return checks


def check_plugin_loads(claude: str, root: Path, name: str) -> Check:
    """One haiku turn with the plugin, in an empty folder against an empty knowledge base."""
    with tempfile.TemporaryDirectory(prefix="kb-doctor-") as tmp:
        env = dict(os.environ, KB_ROOT=str(Path(tmp) / "kb"))
        env.pop("KB_SESSION_ID", None)
        (Path(tmp) / "kb").mkdir()
        code, out, err = run_cmd([claude, "-p", "Reply OK.", "--output-format", "stream-json", "--verbose",
                                  "--no-session-persistence", "--plugin-dir", str(root), "--model", "haiku",
                                  "--allowedTools", "Read"], timeout=120, env=env, cwd=tmp)
    init, result = None, None
    for line in out.splitlines():
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if d.get("type") == "system" and d.get("subtype") == "init" and init is None:
            init = d
        if d.get("type") == "result":
            result = d
    if init is None or result is None:
        return Check("plugin.loads", "The plugin loads in a session", "fail",
                     f"the session didn't start: {(err or out).strip()[:300]}",
                     "Run `claude -p \"Reply OK.\"` in Terminal to see what Claude Code says.")
    skills = [c for c in init.get("slash_commands", []) if str(c).startswith(f"{name}:")]
    if not skills:
        return Check("plugin.loads", "The plugin loads in a session", "fail", "the session started without MindWheel's skills",
                     "Claude Code didn't load --plugin-dir. Update Claude Code with `claude update`.")
    if result.get("is_error"):
        return Check("plugin.loads", "The plugin loads in a session", "fail", str(result.get("result"))[:300],
                     "Sign in again with `claude auth login`.")
    return Check("plugin.loads", "The plugin loads in a session", "ok", f"{len(skills)} skills loaded, the turn answered")


MCP_LINE = re.compile(r"^(.+?): (.+?)(?: \((?:HTTP|SSE|stdio)\))? - (.*)$")


def check_mcp(claude: str | None) -> list[Check]:
    if not claude:
        return []
    code, out, err = run_cmd([claude, "mcp", "list"], timeout=90)
    if code != 0:
        return [Check("mcp", "Tools (MCP)", "warn", f"`claude mcp list` failed: {(err or out).strip()[:200]}",
                      "Run `claude mcp list` in Terminal to see why.")]
    checks = []
    servers = [m for m in (MCP_LINE.match(l.strip()) for l in out.splitlines()) if m]
    if not servers:
        return [Check("mcp", "Tools (MCP)", "ok", "no MCP servers or connectors")]
    bad = []
    for m in servers:
        name, state = m.group(1), m.group(3).lower()
        if "connected" in state and "fail" not in state:
            continue
        how = "needs signing in" if "auth" in state else "failed to connect"
        fix = ("Reconnect it at claude.ai → Settings → Connectors" if name.startswith("claude.ai ")
               else f"Run `claude /mcp`, choose {name}, then Authenticate")
        bad.append(Check(f"mcp.{name}", name, "warn", how, fix + ", or use Troubleshoot with Claude in MindWheel."))
    ok = len(servers) - len(bad)
    checks.append(Check("mcp", "Tools (MCP)", "ok" if not bad else "warn", f"{ok} of {len(servers)} connected"))
    return checks + bad


def check_kb() -> list[Check]:
    root = kb.kb_root()
    if not root.is_dir():
        return [Check("kb", "Knowledge base", "fail", f"{root} doesn't exist",
                      "Open MindWheel and pick or create the knowledge base in setup, or set `root` in ~/.config/kb/config.json.")]
    registry = kb.home(root) / "kb.json"
    try:
        if registry.exists():
            json.loads(registry.read_text(encoding="utf-8"))
        projects = kb.load_projects(root)
    except Exception as e:  # a broken kb.json is what this is here to find
        return [Check("kb", "Knowledge base", "fail", f"kb.json can't be read: {e}",
                      "Fix kb.json by hand (it's JSON), or restore it from the knowledge base's git history.")]
    scopes = sum(len(p["scopes"]) for p in projects)
    layout = "split layout" if kb.is_split(root) else "single folder"
    checks = [Check("kb", "Knowledge base", "ok" if projects else "warn",
                    f"{root}, {layout}, {len(projects)} projects, {scopes} scopes",
                    "" if projects else "Add a project in MindWheel (New Project…) or with `kb project add`.")]
    try:
        problems = kb.lint_problems(root)
    except Exception as e:
        problems = [f"lint failed: {e}"]
    if problems:
        shown = "; ".join(problems[:5]) + (f"; and {len(problems) - 5} more" if len(problems) > 5 else "")
        checks.append(Check("kb.lint", "Knowledge base entries", "warn", f"{len(problems)} problems: {shown}",
                            "Run `kb lint` for the full list, and fix the entries it names."))
    else:
        checks.append(Check("kb.lint", "Knowledge base entries", "ok", "no problems"))
    return checks


def git_repos() -> list[tuple[str, Path]]:
    """The knowledge base and every scope's folders that are git repositories, each once."""
    root = kb.kb_root()
    seen: dict[Path, str] = {}
    if (root / ".git").exists():
        seen[root.resolve()] = "the knowledge base"
    try:
        scopes = kb.load_registry(root)
    except Exception:
        scopes = []
    for sc in scopes:
        for raw in sc.get("paths") or []:
            p = Path(os.path.expanduser(raw))
            seen.setdefault(p.resolve() if p.exists() else p, f"scope {sc['id']}")
    return [(label, path) for path, label in seen.items()]


def check_git(offline: bool) -> list[Check]:
    if not shutil.which("git"):
        return [Check("git", "Git", "fail", "git isn't installed",
                      "On a Mac: `xcode-select --install`. On Windows: install Git for Windows.")]
    checks = []
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GIT_ASKPASS="echo", SSH_ASKPASS="echo")
    for label, path in git_repos():
        if not path.exists():
            checks.append(Check(f"git.{path.name}", f"{path.name} ({label})", "warn", f"{path} isn't on this computer",
                                "Clone it there, or in MindWheel use Project → Locate… to point the scope at its checkout."))
            continue
        if not (path / ".git").exists():
            continue
        _, remotes, _ = run_cmd(["git", "-C", str(path), "remote"], timeout=10)
        names = remotes.split()
        if not names:
            checks.append(Check(f"git.{path.name}", f"{path.name} ({label})", "ok", "a git repository without a remote"))
            continue
        if offline:
            checks.append(Check(f"git.{path.name}", f"{path.name} ({label})", "ok", f"remotes: {', '.join(names)} (not contacted)"))
            continue
        failed = []
        for name in names:
            code, _, err = run_cmd(["git", "-C", str(path), "ls-remote", "--heads", name], timeout=20, env=env)
            if code != 0:
                failed.append(f"{name}: {err.strip().splitlines()[-1] if err.strip() else 'no answer'}")
        if failed:
            checks.append(Check(f"git.{path.name}", f"{path.name} ({label})", "warn", "; ".join(failed),
                                f"Check your network or VPN, and run `git fetch` in {path} to see whether it asks you to sign in."))
        else:
            checks.append(Check(f"git.{path.name}", f"{path.name} ({label})", "ok", f"{', '.join(names)} reachable"))
    return checks


def check_bridge() -> list[Check]:
    """What MindWheel's sessions found that the installed Claude Code no longer does (claude-bridge.json)."""
    f = kb.app_data_dir() / "claude-bridge.json"
    try:
        state = json.loads(f.read_text())
    except (OSError, ValueError):
        return []
    return [Check(f"bridge.{p.get('kind')}", "Claude Code changed", "warn", p.get("text", ""),
                  "Update MindWheel. Until then the feature named stays off.") for p in state.get("problems", [])]


def checks(deep: bool = False, offline: bool = False) -> list[Check]:
    claude = find_claude()
    out = [check_python()]
    out += check_claude(claude)
    out += check_plugin(claude, deep)
    out += check_mcp(claude)
    out += check_kb()
    out += check_git(offline)
    out += check_bridge()
    return out


MARK = {"ok": "✔", "warn": "!", "fail": "✘"}


def print_checks(found: list[Check]) -> None:
    for c in found:
        print(f"{MARK[c.status]} {c.title}" + (f": {c.detail}" if c.detail else ""))
        if c.fix and c.status != "ok":
            print(f"    Fix: {c.fix}")
    fails = sum(c.status == "fail" for c in found)
    warns = sum(c.status == "warn" for c in found)
    print()
    print("Everything is in place." if not fails and not warns else
          f"{fails} to fix, {warns} to look at." if fails else f"{warns} to look at, nothing blocking.")


def run(a) -> int:
    found = checks(deep=a.deep, offline=a.offline or a.bundle is not None)
    if a.bundle is not None:
        path = write_bundle(found, Path(os.path.expanduser(a.bundle)) if a.bundle else None)
        if a.json:
            print(json.dumps({"bundle": str(path)}))
        else:
            print(f"Wrote {path}")
            print("Look it over before you attach it to an issue. Nothing was sent anywhere.")
        return 0
    if a.json:
        print(json.dumps({"ok": not any(c.status == "fail" for c in found), "checks": [asdict(c) for c in found]},
                         ensure_ascii=False))
    else:
        print_checks(found)
    return 1 if any(c.status == "fail" for c in found) else 0


# ---------------------------------------------------------------- diagnostics bundle


SECRET_PATTERNS = [
    re.compile(r"(?i)\b(bearer|basic|token|pat|password|api[_-]?key|secret)([\"'=:\s]+)[^\s\"',;]+"),
    re.compile(r"\bsk-[A-Za-z0-9_-]{10,}"),
    re.compile(r"\bgh[pousr]_[A-Za-z0-9]{20,}"),
    re.compile(r"\bxox[abprs]-[A-Za-z0-9-]{10,}"),
    re.compile(r"\b[A-Za-z0-9+_-]{40,}={0,2}"),
]
EMAIL = re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+")
URL = re.compile(r"\b[a-z][a-z0-9+.-]*://[^\s\"'<>)]+", re.I)


class Redactor:
    """Takes out what identifies the user, their organisation or their projects: paths under home, emails, URLs, host
    and user names, secrets, and every project, scope and folder name from kb.json."""

    def __init__(self):
        self.names: dict[str, str] = {}
        self.home = str(Path.home())
        self.user = getpass.getuser()
        self.host = socket.gethostname().split(".")[0]
        try:
            root = kb.kb_root()
            for i, sc in enumerate(kb.load_registry(root), 1):
                self.add(sc.get("id"), f"scope-{i}")
                self.add(sc.get("title"), f"Scope {i}")
                for j, raw in enumerate(sc.get("paths") or [], 1):
                    self.add(Path(os.path.expanduser(raw)).name, f"folder-{i}-{j}")
            for i, p in enumerate(kb.load_projects(root), 1):
                self.add(p.get("id"), f"project-{i}")
                self.add(p.get("title"), f"Project {i}")
        except Exception:
            pass

    def add(self, name, placeholder: str) -> None:
        if isinstance(name, str) and len(name) >= 3 and name not in self.names:
            self.names[name] = placeholder

    def text(self, s: str) -> str:
        s = URL.sub("<url>", s)
        s = EMAIL.sub("<email>", s)
        for p in SECRET_PATTERNS:
            s = p.sub(lambda m: (m.group(1) + m.group(2) + "<secret>") if m.re.groups >= 2 else "<secret>", s)
        s = s.replace(self.home, "~")
        for name in sorted(self.names, key=len, reverse=True):
            s = re.sub(rf"(?<![\w-]){re.escape(name)}(?![\w-])", self.names[name], s)
        if len(self.user) >= 3:
            s = re.sub(rf"(?<![\w-]){re.escape(self.user)}(?![\w-])", "<user>", s)
        if len(self.host) >= 3:
            s = re.sub(rf"(?<![\w-]){re.escape(self.host)}(?![\w-])", "<host>", s, flags=re.I)
        return s

    def value(self, v):
        if isinstance(v, dict):
            return {self.text(str(k)): self.value(x) for k, x in v.items()}
        if isinstance(v, list):
            return [self.value(x) for x in v]
        if isinstance(v, str):
            return self.text(v)
        return v


def connector_names(found: list[Check]) -> list[Check]:
    """MCP servers by number: their names say which services and organisation the user has. Lint problems quote the
    entries, so only their number stays."""
    out, n = [], 0
    for c in found:
        if c.id == "kb.lint" and c.status != "ok":
            c = Check(c.id, c.title, c.status, c.detail.split(":")[0] + " (not included: they quote your entries)", c.fix)
        if c.id.startswith("mcp.") and c.id != "mcp":
            n += 1
            c = Check(f"mcp.connector-{n}", f"Connector {n}", c.status, c.detail, re.sub(r"choose .+?, then", "choose it, then", c.fix))
        out.append(c)
    return out


def versions() -> dict:
    try:
        plugin = json.loads((kb.PLUGIN_ROOT / ".claude-plugin" / "plugin.json").read_text()).get("version")
    except (OSError, ValueError):
        plugin = None
    v = {"mindwheel_plugin": plugin, "python": platform.python_version(), "os": platform.platform(terse=True),
         "machine": platform.machine()}
    if sys.platform == "darwin":
        _, out, _ = run_cmd(["sw_vers", "-productVersion"], timeout=5)
        v["macos"] = out.strip()
    return v


def counts() -> dict:
    """How much there is, without what it is."""
    root = kb.kb_root()
    out = {}
    try:
        out["projects"] = len(kb.load_projects(root))
        out["scopes"] = len(kb.load_registry(root))
        out["entries"] = len(kb.all_entries(root))
    except Exception:
        pass
    data = kb.app_data_dir()
    for name in ("sessions.json", "factories.json"):
        try:
            d = json.loads((data / name).read_text())
            out[name.split(".")[0]] = len(d) if isinstance(d, (list, dict)) else None
        except (OSError, ValueError):
            pass
    return out


README = """MindWheel diagnostics, made {when}

This file was made on your computer by `kb doctor --bundle` and has not been sent anywhere. Look through it before you
attach it to an issue.

What is in it:
- doctor.json: the setup checks and their fixes, as `kb doctor` shows them.
- versions.json: the MindWheel plugin, Python, Claude Code and the operating system.
- claude-bridge.json: what the installed Claude Code offers, and what MindWheel's sessions found it no longer does.
- counts.json: how many projects, scopes, entries, sessions and factories there are (only numbers).

What was taken out: your home folder (shown as ~), email addresses, web addresses, user and computer names, tokens and
keys, the names of your projects, scopes and their folders, and the names of your connectors. Nothing from the
knowledge base's entries, your sessions or your meetings is in it.
"""


def write_bundle(found: list[Check], path: Path | None) -> Path:
    r = Redactor()
    stamp = dt.datetime.now().strftime("%Y-%m-%d-%H%M")
    if path is None:
        desktop = Path.home() / "Desktop"
        path = (desktop if desktop.is_dir() else Path.home()) / f"MindWheel-diagnostics-{stamp}.zip"
    elif path.is_dir():
        path = path / f"MindWheel-diagnostics-{stamp}.zip"
    found = connector_names(found)
    v = versions()
    claude = next((c.detail for c in found if c.id == "claude"), "")
    v["claude_code"] = claude.split(" ")[0] if claude else None
    try:
        bridge = json.loads((kb.app_data_dir() / "claude-bridge.json").read_text())
    except (OSError, ValueError):
        bridge = {}
    files = {
        "README.txt": README.format(when=dt.datetime.now().strftime("%Y-%m-%d %H:%M")),
        "doctor.json": json.dumps(r.value([asdict(c) for c in found]), indent=2, ensure_ascii=False),
        "versions.json": json.dumps(r.value(v), indent=2),
        "claude-bridge.json": json.dumps(r.value(bridge), indent=2, ensure_ascii=False),
        "counts.json": json.dumps(counts(), indent=2),
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        for name, text in files.items():
            z.writestr(f"MindWheel-diagnostics/{name}", text)
    return path
