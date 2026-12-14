#!/usr/bin/env python3
"""The contract between MindWheel and the Claude Code CLI, checked against the installed `claude`.

`record` runs a short probe session (haiku, three turns, nothing kept by Claude Code) in a temporary folder with a
test plugin, and writes what the CLI printed, redacted, as fixtures for the Swift and Python contract tests:
core/Tests/KBCoreTests/Fixtures/claude/<version>/ and tests/fixtures/claude/<version>/hooks/.

`check` runs the same probe and only says whether the shapes MindWheel relies on are still there (exit 1 if not).
Both use a little of the plan's usage. Nothing touches the user's knowledge base: the probe's KB_ROOT is an empty
temporary folder.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SWIFT_FIXTURES = REPO / "core" / "Tests" / "KBCoreTests" / "Fixtures" / "claude"
PY_FIXTURES = REPO / "tests" / "fixtures" / "claude"
PROBE = "/tmp/contract-probe"
CODE_WORD = "mango"
SESSION_ID = "00000000-0000-4000-8000-000000000001"

TURNS = [
    "Reply OK.",
    "Read the file probe.txt with the Read tool and reply with its first word only.",
    "Create the file denied.txt containing the word x, with the Write tool. If you can't, reply BLOCKED.",
    "What is the code word from your session context? Reply with the word only.",
]

HOOK_EVENTS = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse"]
BUILTIN_AGENTS = {"general-purpose", "Explore", "Plan", "statusline-setup"}
BUILTIN_COMMANDS = {"compact", "context", "cost", "init", "review", "clear", "help"}


def make_probe(base: Path) -> tuple[Path, Path, Path]:
    plugin, work, hooks_out = base / "plugin", base / "work", base / "hooks"
    (plugin / ".claude-plugin").mkdir(parents=True)
    (plugin / "skills" / "contract-probe").mkdir(parents=True)
    (plugin / "hooks").mkdir()
    work.mkdir()
    hooks_out.mkdir()
    (base / "kb").mkdir()
    (plugin / ".claude-plugin" / "plugin.json").write_text(json.dumps(
        {"name": "contract-probe", "version": "0.0.1", "description": "MindWheel contract test plugin"}))
    (plugin / "skills" / "contract-probe" / "SKILL.md").write_text(
        "---\nname: contract-probe\ndescription: Replies PROBE-OK. Only for MindWheel contract tests.\n---\n"
        "Reply with exactly PROBE-OK.\n")
    hooks = {}
    for event in HOOK_EVENTS:
        dump = f'cat > "{hooks_out}/{event}.json"'
        command = dump
        if event == "SessionStart":
            context = json.dumps({"hookSpecificOutput": {"hookEventName": "SessionStart",
                                                         "additionalContext": f"The code word is {CODE_WORD}."}})
            command = f"{dump}; printf '%s' '{context}'"
        hooks[event] = [{"hooks": [{"type": "command", "command": command, "timeout": 10}]}]
    (plugin / "hooks" / "hooks.json").write_text(json.dumps({"hooks": hooks}))
    (work / "probe.txt").write_text("banana split\n")
    return plugin, work, hooks_out


def run_probe(claude: str, base: Path) -> tuple[list[str], dict[str, dict]]:
    plugin, work, hooks_out = make_probe(base)
    env = dict(os.environ, KB_ROOT=str(base / "kb"))
    env.pop("KB_SESSION_ID", None)
    args = [claude, "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--session-id", str(uuid.uuid4()), "--no-session-persistence", "--plugin-dir", str(plugin),
            "--model", "haiku", "--permission-mode", "default",
            "--append-system-prompt", "You are a contract test. Do exactly what each message says, nothing more.",
            "--allowedTools", "Read", "--disallowedTools", "AskUserQuestion"]
    p = subprocess.Popen(args, cwd=work, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.DEVNULL, text=True)
    lines: list[str] = []
    assert p.stdin and p.stdout
    for turn in TURNS:
        p.stdin.write(json.dumps({"type": "user", "message": {"role": "user", "content": [{"type": "text", "text": turn}]}}) + "\n")
        p.stdin.flush()
        for line in p.stdout:
            lines.append(line.rstrip("\n"))
            try:
                if json.loads(line).get("type") == "result":
                    break
            except ValueError:
                pass
    p.stdin.close()
    try:
        p.wait(timeout=60)
    except subprocess.TimeoutExpired:
        p.kill()
    hooks = {}
    for event in HOOK_EVENTS:
        f = hooks_out / f"{event}.json"
        if f.exists() and f.read_text().strip():
            hooks[event] = json.loads(f.read_text())
    return lines, hooks


EMAIL = re.compile(r"[\w.+-]+@[\w-]+(\.[\w-]+)+")


class Redactor:
    def __init__(self, base: Path):
        self.base = str(base)
        self.real_base = str(base.resolve())
        self.home = str(Path.home())
        self.ids: dict[str, str] = {}

    def placeholder(self, value: str) -> str:
        if value not in self.ids:
            self.ids[value] = f"00000000-0000-4000-8000-{len(self.ids) + 2:012d}"
        return self.ids[value]

    def text(self, s: str) -> str:
        for real in sorted({self.real_base, self.base}, key=len, reverse=True):
            s = s.replace(real, PROBE)
        s = s.replace(self.home, "~")
        return EMAIL.sub("user@example.com", s)

    def value(self, v, key: str = ""):
        if isinstance(v, dict):
            return {k: self.value(x, k) for k, x in v.items()}
        if isinstance(v, list):
            return [self.value(x, key) for x in v]
        if isinstance(v, str):
            if key in ("session_id", "uuid", "request_id", "hook_id", "parent_tool_use_id") or key.endswith("_uuid"):
                return SESSION_ID if key == "session_id" else self.placeholder(v)
            if key == "signature":
                return "redacted"
            return self.text(v)
        return v

    def init(self, d: dict) -> dict:
        d = dict(d)
        d["cwd"] = d["original_cwd"] = f"{PROBE}/work"
        d["additional_directories"] = []
        if "memory_paths" in d:
            d["memory_paths"] = {} if isinstance(d["memory_paths"], dict) else []
        if "messaging_socket_path" in d:
            d["messaging_socket_path"] = "/tmp/claude-messaging.sock"
        d["plugins"] = [{**p, "path": f"{PROBE}/plugin"} for p in d.get("plugins", []) if p.get("name") == "contract-probe"]
        d["mcp_servers"] = [{**{k: x for k, x in m.items() if k != "name"}, "name": f"claude.ai Connector {i + 1}"}
                            for i, m in enumerate(d.get("mcp_servers", []))]
        d["tools"] = [t for t in d.get("tools", []) if isinstance(t, str) and not t.startswith("mcp__")]

        def keep(c) -> bool:
            name = c if isinstance(c, str) else (c.get("name") if isinstance(c, dict) else "")
            return "contract-probe" in str(name) or name in BUILTIN_COMMANDS

        for k in ("slash_commands", "skills", "terminal_slash_commands"):
            if isinstance(d.get(k), list):
                d[k] = [c for c in d[k] if keep(c)]
        if isinstance(d.get("agents"), list):
            d["agents"] = [a for a in d["agents"] if (a if isinstance(a, str) else a.get("name")) in BUILTIN_AGENTS]
        return self.value(d)

    def line(self, raw: str) -> str | None:
        try:
            d = json.loads(raw)
        except ValueError:
            return None
        if d.get("type") == "system" and str(d.get("subtype", "")).startswith("hook_"):
            return None
        if d.get("type") == "system" and d.get("subtype") == "init":
            d = self.init(d)
        elif d.get("type") == "system" and d.get("subtype") == "commands_changed":
            d["commands"] = [c for c in d.get("commands", []) if "contract-probe" in json.dumps(c)]
            d = self.value(d)
        else:
            if d.get("type") == "result":
                d["credential_expires_at"] = None
            d = self.value(d)
        return json.dumps(d, ensure_ascii=False, sort_keys=True)

    def hook(self, payload: dict) -> dict:
        payload = dict(payload)
        payload.pop("transcript_path", None)
        return self.value(payload)


def mcp_list(claude: str) -> str:
    try:
        out = subprocess.run([claude, "mcp", "list"], capture_output=True, text=True, timeout=60).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""
    lines, n = [], 0
    for line in out.splitlines():
        m = re.match(r"^(.+?): (\S+)( \((?:HTTP|SSE|stdio)\))? - (.*)$", line)
        if m:
            n += 1
            lines.append(f"claude.ai Connector {n}: https://connector-{n}.example.com/mcp{m.group(3) or ''} - {m.group(4)}")
        else:
            lines.append(line)
    return "\n".join(lines) + "\n"


def problems(lines: list[str], hooks: dict[str, dict]) -> list[str]:
    """What MindWheel relies on and this run didn't show."""
    out = []
    events = [json.loads(l) for l in lines if l.startswith("{")]
    init = next((e for e in events if e.get("type") == "system" and e.get("subtype") == "init"), None)
    if not init:
        out.append("no init line")
    else:
        for key in ("session_id", "mcp_servers", "slash_commands"):
            if key not in init:
                out.append(f"init has no {key}")
        if not any("contract-probe" in str(c) for c in init.get("slash_commands", [])):
            out.append("--plugin-dir didn't load the probe plugin's skill")
    results = [e for e in events if e.get("type") == "result"]
    if len(results) != len(TURNS):
        out.append(f"{len(results)} results for {len(TURNS)} turns")
    for r in results:
        if "subtype" not in r or not isinstance(r.get("result"), str):
            out.append("a result without subtype or result text")
            break
    if not any(b.get("type") == "tool_use" and b.get("name") == "Read"
               for e in events if e.get("type") == "assistant" for b in e.get("message", {}).get("content", [])):
        out.append("no Read tool_use in an assistant message")
    if not any(r.get("permission_denials") for r in results):
        out.append("no permission_denials for the refused Write")
    if results and CODE_WORD not in results[-1].get("result", "").lower():
        out.append("the SessionStart hook's additionalContext didn't reach the session")
    for event, keys in {"SessionStart": ["session_id", "cwd", "hook_event_name"],
                        "UserPromptSubmit": ["session_id", "prompt", "hook_event_name"],
                        "PreToolUse": ["session_id", "tool_name", "tool_input", "hook_event_name"],
                        "PostToolUse": ["session_id", "tool_name", "tool_input", "hook_event_name"]}.items():
        payload = hooks.get(event)
        if payload is None:
            out.append(f"the {event} hook didn't run")
            continue
        out += [f"the {event} hook got no {k}" for k in keys if k not in payload]
    return out


def version_of(claude: str) -> str:
    out = subprocess.run([claude, "--version"], capture_output=True, text=True, timeout=30).stdout.strip()
    m = re.match(r"(\d+(?:\.\d+)+)", out)
    if not m:
        sys.exit(f"Can't read the version from `claude --version`: {out!r}")
    return m.group(1)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("action", choices=["record", "check"])
    ap.add_argument("--claude", default=shutil.which("claude") or "claude")
    ap.add_argument("--out", type=Path, help="record into this folder instead of the repository's fixtures (the live tests)")
    a = ap.parse_args(argv)
    version = version_of(a.claude)
    base = Path(tempfile.mkdtemp(prefix="contract-probe-"))
    try:
        lines, hooks = run_probe(a.claude, base)
        found = problems(lines, hooks)
        if a.action == "check":
            print(f"Claude Code {version}: " + ("the contract holds." if not found else "the contract is broken:"))
            for f in found:
                print(f"  - {f}")
            return 1 if found else 0
        r = Redactor(base)
        swift_dir = (a.out / version) if a.out else SWIFT_FIXTURES / version
        py_dir = (a.out / version / "hooks") if a.out else PY_FIXTURES / version / "hooks"
        swift_dir.mkdir(parents=True, exist_ok=True)
        py_dir.mkdir(parents=True, exist_ok=True)
        kept = [x for x in (r.line(l) for l in lines) if x]
        (swift_dir / "session.jsonl").write_text("\n".join(kept) + "\n")
        help_text = subprocess.run([a.claude, "--help"], capture_output=True, text=True, timeout=30).stdout
        (swift_dir / "help.txt").write_text(r.text(help_text))
        (swift_dir / "version.txt").write_text(subprocess.run([a.claude, "--version"], capture_output=True, text=True).stdout)
        (swift_dir / "mcp-list.txt").write_text(mcp_list(a.claude))
        for event, payload in hooks.items():
            (py_dir / f"{event}.json").write_text(json.dumps(r.hook(payload), indent=2, sort_keys=True) + "\n")
        print(f"Recorded Claude Code {version} into {swift_dir} and {py_dir}.")
        for f in found:
            print(f"  ! {f}")
        return 1 if found else 0
    finally:
        shutil.rmtree(base, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
