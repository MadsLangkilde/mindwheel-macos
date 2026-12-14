"""`kb mcp`: the knowledge base as a local MCP server over stdio, for Claude desktop, Cowork and any other MCP client.

It runs on this machine with the user's own KB and nothing else: no network, no account. Reading tools call the kb
CLI; the only writing tools put a proposal in the inbox, where the user approves or rejects it in MindWheel (or with
`kb inbox approve`). Nothing it does writes an entry straight into the KB.

The protocol is JSON-RPC 2.0, one message per line, as MCP's stdio transport has it.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path

SERVER_NAME = "mindwheel"
PROTOCOLS = ("2025-06-18", "2025-03-26", "2024-11-05")
KB_PY = Path(__file__).resolve().parent / "kb.py"
MAX_TEXT = 60_000

# What a proposal may be: the inbox's approvable sections.
PROPOSABLE = ("decisions", "facts", "architecture", "followups", "backlog", "ideas", "references", "notes")

SCOPE = {"type": "string", "description": "A scope id from kb_scopes. Leave it out to cover every scope."}

TOOLS = [
    {
        "name": "kb_scopes",
        "description": "The knowledge base's scopes (a project's areas), with their project. Use an id as `scope` in the other tools.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "kb_brief",
        "description": "What the knowledge base says about a scope right now: active decisions, open follow-ups, facts, "
                       "architecture and what waits in the inbox. Read it before working on that scope.",
        "inputSchema": {"type": "object", "properties": {"scope": {**SCOPE, "description": "A scope id from kb_scopes."}},
                        "required": ["scope"]},
    },
    {
        "name": "kb_search",
        "description": "Entries whose title, summary, tags or text have every word of the query. One line per hit: id, "
                       "date, title, summary. kb_show reads one.",
        "inputSchema": {"type": "object", "properties": {"query": {"type": "string"}, "scope": SCOPE},
                        "required": ["query"]},
    },
    {
        "name": "kb_show",
        "description": "One entry, whole, by its id (as kb_search and kb_list give it).",
        "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}}, "required": ["id"]},
    },
    {
        "name": "kb_list",
        "description": "A scope's entries in one section, newest first.",
        "inputSchema": {"type": "object", "properties": {
            "scope": {**SCOPE, "description": "A scope id from kb_scopes."},
            "section": {"type": "string", "enum": ["decisions", "meetings", "facts", "architecture", "followups",
                                                   "backlog", "discussions", "ideas", "research", "references", "notes"]},
        }, "required": ["scope", "section"]},
    },
    {
        "name": "kb_followups",
        "description": "Open follow-ups (questions to ask and actions to take), newest first.",
        "inputSchema": {"type": "object", "properties": {"scope": SCOPE}},
    },
    {
        "name": "kb_inbox",
        "description": "Proposals waiting for the user's approval: id, section, title and why.",
        "inputSchema": {"type": "object", "properties": {"scope": SCOPE}},
    },
    {
        "name": "kb_decide",
        "description": "Propose a decision for the knowledge base. It goes to the inbox and only becomes a decision when "
                       "the user approves it in MindWheel. Say what was decided and why; `supersedes` names decisions it replaces.",
        "inputSchema": {"type": "object", "properties": {
            "scope": {**SCOPE, "description": "A scope id from kb_scopes."},
            "title": {"type": "string"},
            "summary": {"type": "string", "description": "One line: what was decided."},
            "body": {"type": "string", "description": "Markdown: the decision, why, and what was considered."},
            "reason": {"type": "string", "description": "What in the conversation showed it."},
            "supersedes": {"type": "array", "items": {"type": "string"}},
        }, "required": ["scope", "title", "summary"]},
    },
    {
        "name": "kb_propose",
        "description": "Propose any other entry (a fact, follow-up, architecture note, idea, reference, note or backlog "
                       "item). It goes to the inbox; nothing is written until the user approves it.",
        "inputSchema": {"type": "object", "properties": {
            "scope": {**SCOPE, "description": "A scope id from kb_scopes."},
            "section": {"type": "string", "enum": list(PROPOSABLE)},
            "title": {"type": "string"},
            "summary": {"type": "string"},
            "body": {"type": "string"},
            "reason": {"type": "string"},
            "type": {"type": "string", "description": "followups: question or action; backlog: pbi or bug."},
        }, "required": ["scope", "section", "title", "summary"]},
    },
]


class ToolError(Exception):
    pass


def run_kb(args: list[str], stdin: str | None = None) -> str:
    """The kb CLI's output for `args`, run from the home folder so no project is taken from where the client started it."""
    env = {**os.environ, "KB_MCP": "1"}
    r = subprocess.run([sys.executable, str(KB_PY), *args], input=stdin, capture_output=True, text=True,
                       cwd=str(Path.home()), env=env, timeout=120)
    out = (r.stdout or "").strip()
    if r.returncode not in (0, 1) or (r.returncode == 1 and not out and r.stderr.strip()):
        raise ToolError((r.stderr or r.stdout or f"kb exited with {r.returncode}").strip())
    return out[:MAX_TEXT] + ("\n… (cut off)" if len(out) > MAX_TEXT else "")


def scopes() -> list[dict]:
    sys.path.insert(0, str(KB_PY.parent))
    import kb  # noqa: E402
    return [{"id": s["id"], "title": s.get("title") or s["id"], "project": s.get("project")}
            for s in kb.load_registry(kb.kb_root())]


def need_scope(arguments: dict) -> str:
    scope = str(arguments.get("scope") or "").strip()
    if not scope:
        raise ToolError("`scope` is required: kb_scopes lists them.")
    if scope not in {s["id"] for s in scopes()}:
        raise ToolError(f"There is no scope {scope!r}: kb_scopes lists them.")
    return scope


def text(arguments: dict, key: str, required: bool = False) -> str:
    value = arguments.get(key)
    value = "" if value is None else str(value).strip()
    if required and not value:
        raise ToolError(f"`{key}` is required.")
    return value


def proposer(client: str) -> str:
    word = re.sub(r"[^a-z0-9]+", "-", client.lower()).strip("-") or "client"
    return f"mcp:{word[:40]}"


def propose(arguments: dict, section: str, client: str) -> str:
    scope = need_scope(arguments)
    args = ["inbox", "add", "--section", section, "--scope", scope, "--cross-project",
            "--title", text(arguments, "title", True), "--summary", text(arguments, "summary", True),
            "--proposed-by", proposer(client),
            "--reason", text(arguments, "reason") or f"Proposed from {client or 'an MCP client'}."]
    if text(arguments, "type"):
        args += ["--type", text(arguments, "type")]
    for old in arguments.get("supersedes") or []:
        args += ["--supersedes", str(old)]
    body = text(arguments, "body")
    args += ["--body-stdin"]
    out = run_kb(args, stdin=body + ("\n" if body else ""))
    entry = out.splitlines()[0] if out else ""
    return (f"Proposed: {entry}. It waits in the inbox until the user approves it in MindWheel; it isn't in the "
            "knowledge base yet.")


def call(name: str, arguments: dict, client: str) -> str:
    if name == "kb_scopes":
        rows = scopes()
        return "\n".join(f"{s['id']}\t{s['title']}\t{s['project']}" for s in rows) or "No scopes yet."
    if name == "kb_brief":
        return run_kb(["context", "--scope", need_scope(arguments)])
    if name == "kb_search":
        args = ["search", *text(arguments, "query", True).split()]
        if arguments.get("scope"):
            args += ["--scope", need_scope(arguments)]
        return run_kb(args) or "Nothing matches."
    if name == "kb_show":
        return run_kb(["show", text(arguments, "id", True)])
    if name == "kb_list":
        section = text(arguments, "section", True)
        return run_kb(["list", "--scope", need_scope(arguments), "--section", section]) or f"No {section}."
    if name == "kb_followups":
        if arguments.get("scope"):
            args = ["list", "--scope", need_scope(arguments), "--section", "followups"]
        else:
            args = ["list", "--all-projects", "--section", "followups"]
        rows = [r for r in run_kb(args).splitlines() if " [done]" not in r]
        return "\n".join(rows) or "No open follow-ups."
    if name == "kb_inbox":
        args = ["inbox", "list"] + (["--scope", need_scope(arguments)] if arguments.get("scope") else [])
        return run_kb(args) or "The inbox is empty."
    if name == "kb_decide":
        return propose(arguments, "decisions", client)
    if name == "kb_propose":
        section = text(arguments, "section", True)
        if section not in PROPOSABLE:
            raise ToolError(f"`section` must be one of {', '.join(PROPOSABLE)}.")
        return propose(arguments, section, client)
    raise ToolError(f"There is no tool {name}.")


class Server:
    def __init__(self) -> None:
        self.client = ""

    def handle(self, message: dict) -> dict | None:
        method = message.get("method")
        mid = message.get("id")
        if mid is None:
            return None
        params = message.get("params") or {}
        if method == "initialize":
            info = params.get("clientInfo") or {}
            self.client = str(info.get("name") or "")
            wanted = params.get("protocolVersion")
            return result(mid, {
                "protocolVersion": wanted if wanted in PROTOCOLS else PROTOCOLS[0],
                "capabilities": {"tools": {}},
                "serverInfo": {"name": SERVER_NAME, "version": plugin_version()},
                "instructions": "MindWheel's knowledge base on this machine. Read with kb_brief, kb_search and kb_show. "
                                "kb_decide and kb_propose only put proposals in the inbox for the user to approve.",
            })
        if method == "ping":
            return result(mid, {})
        if method == "tools/list":
            return result(mid, {"tools": TOOLS})
        if method == "tools/call":
            name = str(params.get("name") or "")
            arguments = params.get("arguments") or {}
            try:
                out = call(name, arguments if isinstance(arguments, dict) else {}, self.client)
                return result(mid, {"content": [{"type": "text", "text": out}], "isError": False})
            except ToolError as e:
                return result(mid, {"content": [{"type": "text", "text": str(e)}], "isError": True})
            except subprocess.TimeoutExpired:
                return result(mid, {"content": [{"type": "text", "text": "kb took too long."}], "isError": True})
        return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"Unknown method {method}"}}


def result(mid, value: dict) -> dict:
    return {"jsonrpc": "2.0", "id": mid, "result": value}


def plugin_version() -> str:
    try:
        return json.loads((KB_PY.parent.parent / ".claude-plugin" / "plugin.json").read_text())["version"]
    except (OSError, ValueError, KeyError):
        return "0"


def serve(stdin=None, stdout=None) -> int:
    stdin = stdin or sys.stdin
    stdout = stdout or sys.stdout
    server = Server()
    for line in stdin:
        line = line.strip()
        if not line:
            continue
        try:
            message = json.loads(line)
        except ValueError:
            reply = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}}
        else:
            if isinstance(message, list):
                replies = [r for r in (server.handle(m) for m in message if isinstance(m, dict)) if r]
                if replies:
                    stdout.write(json.dumps(replies) + "\n")
                    stdout.flush()
                continue
            reply = server.handle(message) if isinstance(message, dict) else None
        if reply:
            stdout.write(json.dumps(reply) + "\n")
            stdout.flush()
    return 0


def config(python: str | None = None) -> dict:
    """The entry for Claude desktop's claude_desktop_config.json (or any client's mcpServers)."""
    entry = {"command": python or sys.executable, "args": [str(KB_PY), "mcp"]}
    root = os.environ.get("KB_ROOT")
    if root:
        entry["env"] = {"KB_ROOT": root}
    return {"mcpServers": {SERVER_NAME: entry}}
