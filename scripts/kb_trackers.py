"""Jira, GitHub and Linear for `kb tracker`: an item, its state (start, resolve or any state), assignee, notes,
finding items, sprints and moving items between them, as kb already does for Azure DevOps.

Each talks to the tracker with the user's own access on this machine and nothing else:
- GitHub: the `gh` CLI, signed in as the user (`gh auth login`). Sprints are a GitHub Project's iteration field.
- Jira Cloud: the REST API with the user's email and API token.
- Linear: the GraphQL API with the user's personal API key.

Tokens come from the environment (`KB_JIRA_EMAIL`, `KB_JIRA_TOKEN`, `KB_LINEAR_KEY`) or from MindWheel's own secrets
file (Settings → Connections), never from the KB. Without them kb says so, and Claude uses its connector as before.
"""
from __future__ import annotations

import base64
import json
import os
import subprocess
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path


class TrackerError(Exception):
    pass


class NoAccess(TrackerError):
    """Nothing on this machine reaches the tracker; Claude's connector is the way."""


class NotConfigured(TrackerError):
    """The scope's settings don't say where the tracker is: kb leaves it to the connector, as before."""


SECRET_NAMES = {"jira-email": "KB_JIRA_EMAIL", "jira-token": "KB_JIRA_TOKEN", "linear-key": "KB_LINEAR_KEY"}


def secret(name: str, data_dir: Path | None) -> str:
    env = os.environ.get(SECRET_NAMES[name], "").strip()
    if env:
        return env
    if data_dir:
        try:
            stored = json.loads((data_dir / "secrets" / "secrets.json").read_text(encoding="utf-8"))
            return str((stored.get("secrets") or {}).get(f"tracker/{name}", "")).strip()
        except (OSError, ValueError, AttributeError):
            pass
    return ""


def http_json(method: str, url: str, headers: dict, body=None, timeout: int = 30):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={"Accept": "application/json", **headers})
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read().decode() or "{}"
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")[:300]
        raise TrackerError(f"{urllib.parse.urlparse(url).hostname} said {e.code}: {detail}") from e
    except urllib.error.URLError as e:
        raise TrackerError(f"couldn't reach {urllib.parse.urlparse(url).hostname}: {e.reason}") from e
    return json.loads(raw)


def run_cli(args: list[str], stdin: str | None = None) -> str:
    try:
        r = subprocess.run(args, input=stdin, capture_output=True, text=True, timeout=60,
                           env={**os.environ, "GH_PROMPT_DISABLED": "1", "NO_COLOR": "1"})
    except FileNotFoundError as e:
        raise NoAccess(f"{args[0]} isn't installed") from e
    if r.returncode != 0:
        raise TrackerError((r.stderr or r.stdout).strip()[:400] or f"{args[0]} failed")
    return r.stdout


def pick_state(states: list[dict], wanted: str) -> dict | None:
    """`wanted` by name, or `start`/`resolve` by the state's category (todo, started, done, cancelled)."""
    w = wanted.strip().lower()
    if w in ("start", "resolve"):
        cat = "started" if w == "start" else "done"
        return next((s for s in states if s.get("category") == cat), None)
    return next((s for s in states if s["name"].lower() == w), None)


def _item(id, title, state, kind="", assignee="", url="", sprint="", description="") -> dict:
    return {"id": id, "title": title, "state": state, "type": kind, "assignee": assignee, "url": url, "sprint": sprint,
            "description": description}


# ---------------------------------------------------------------- GitHub (gh)

class GitHub:
    def __init__(self, tracker: dict, cli=run_cli):
        self.repo = str(tracker.get("repo") or "").strip()
        if not self.repo:
            raise NotConfigured("the GitHub tracker has no `repo` (owner/name) in the scope's settings")
        self.owner = self.repo.split("/")[0]
        self.project = tracker.get("project")
        self.cli = cli

    def gh(self, *args, stdin=None) -> str:
        return self.cli(["gh", *args], stdin)

    def gh_json(self, *args):
        return json.loads(self.gh(*args) or "null")

    def item(self, number: int) -> dict:
        d = self.gh_json("issue", "view", str(number), "--repo", self.repo, "--json",
                         "number,title,state,stateReason,assignees,url,body,labels")
        return _item(d["number"], d["title"], d["state"].title(), "issue",
                     ", ".join(a["login"] for a in d.get("assignees") or []), d["url"], description=d.get("body") or "")

    def set_state(self, number: int, wanted: str) -> str:
        w = wanted.strip().lower()
        url = f"https://github.com/{self.repo}/issues/{number}"
        if self.project:
            option = self.status_option(wanted)
            if option:
                self.set_field(url, option["field"], single_select=option["id"])
                if option["category"] == "done":
                    self.gh("issue", "close", str(number), "--repo", self.repo, "--reason", "completed")
                return f"#{number} is now {option['name']}"
        if w in ("resolve", "done", "closed", "close", "completed"):
            self.gh("issue", "close", str(number), "--repo", self.repo, "--reason", "completed")
            return f"#{number} is now closed"
        if w in ("removed", "not planned", "wontfix"):
            self.gh("issue", "close", str(number), "--repo", self.repo, "--reason", "not planned")
            return f"#{number} is now closed as not planned"
        if w in ("open", "to do", "todo", "reopen", "new"):
            self.gh("issue", "reopen", str(number), "--repo", self.repo)
            return f"#{number} is open again"
        if w == "start":
            return f"#{number}: GitHub issues have no in-progress state without a project (`tracker.project`)"
        raise TrackerError(f"GitHub has no state {wanted!r} for issues" + ("" if self.project else
                           "; set `tracker.project` to use a project's Status"))

    def assign(self, number: int, who: str) -> str:
        self.gh("issue", "edit", str(number), "--repo", self.repo, "--add-assignee", "@me" if who == "me" else who)
        return f"#{number} assigned to {who}"

    def note(self, number: int, text: str, comment: bool) -> str:
        if comment:
            self.gh("issue", "comment", str(number), "--repo", self.repo, "--body-file", "-", stdin=text)
            return f"#{number} comment added"
        body = self.gh_json("issue", "view", str(number), "--repo", self.repo, "--json", "body").get("body") or ""
        self.gh("issue", "edit", str(number), "--repo", self.repo, "--body-file", "-",
                stdin=(body.rstrip() + "\n\n" if body.strip() else "") + text)
        return f"#{number} description updated"

    def find(self, query: str, limit: int) -> list[dict]:
        q = query.strip().lstrip("#")
        if q.isdigit():
            try:
                return [self.item(int(q))]
            except TrackerError:
                pass
        rows = self.gh_json("issue", "list", "--repo", self.repo, "--state", "all", "--search", query, "--limit",
                            str(limit), "--json", "number,title,state,url")
        return [_item(r["number"], r["title"], r["state"].title(), "issue", url=r["url"]) for r in rows or []]

    # GitHub Projects (v2): Status and the iteration field, through gh's GraphQL.
    def project_query(self) -> dict:
        q = """query($owner: String!, $number: Int!) {
          user(login: $owner) { projectV2(number: $number) { ...P } }
          organization(login: $owner) { projectV2(number: $number) { ...P } } }
        fragment P on ProjectV2 { id fields(first: 50) { nodes {
          ... on ProjectV2SingleSelectField { id name options { id name } }
          ... on ProjectV2IterationField { id name configuration {
              iterations { id title startDate duration } completedIterations { id title startDate duration } } } } } }"""
        out = self.cli(["gh", "api", "graphql", "-f", f"query={q}", "-f", f"owner={self.owner}",
                        "-F", f"number={int(self.project)}"], None)
        data = json.loads(out).get("data") or {}
        project = (data.get("organization") or {}).get("projectV2") or (data.get("user") or {}).get("projectV2")
        if not project:
            raise TrackerError(f"no GitHub project {self.project} for {self.owner}")
        return project

    def status_option(self, wanted: str) -> dict | None:
        p = self.project_query()
        field = next((f for f in p["fields"]["nodes"] if f.get("name") == "Status" and "options" in f), None)
        if not field:
            return None
        states = [{"name": o["name"], "id": o["id"], "category": github_category(o["name"])} for o in field["options"]]
        found = pick_state(states, wanted)
        return {**found, "field": field["id"], "project": p["id"]} if found else None

    def project_item(self, url: str) -> str:
        out = self.gh_json("project", "item-add", str(self.project), "--owner", self.owner, "--url", url, "--format", "json")
        return out["id"]

    def set_field(self, url: str, field: str, single_select: str | None = None, iteration: str | None = None) -> None:
        p = self.project_query()
        args = ["project", "item-edit", "--id", self.project_item(url), "--project-id", p["id"], "--field-id", field]
        args += ["--single-select-option-id", single_select] if single_select else ["--iteration-id", iteration]
        self.gh(*args)

    def sprints(self) -> list[dict]:
        if not self.project:
            raise NoAccess("GitHub sprints come from a project's iteration field: set `tracker.project`")
        p = self.project_query()
        field = next((f for f in p["fields"]["nodes"] if "configuration" in f), None)
        if not field:
            raise TrackerError(f"GitHub project {self.project} has no iteration field")
        c = field["configuration"]
        out = [{"id": i["id"], "name": i["title"], "start": i["startDate"], "days": i["duration"], "state": "closed"}
               for i in c.get("completedIterations") or []]
        for n, i in enumerate(sorted(c.get("iterations") or [], key=lambda i: i["startDate"])):
            out.append({"id": i["id"], "name": i["title"], "start": i["startDate"], "days": i["duration"],
                        "state": "active" if n == 0 else "future"})
        return out

    def move(self, numbers: list[int], sprint: str | None) -> str:
        if not sprint:
            raise TrackerError("moving a GitHub issue out of every iteration isn't supported; clear it in the project")
        p = self.project_query()
        field = next((f for f in p["fields"]["nodes"] if "configuration" in f), None)
        if not field:
            raise TrackerError(f"GitHub project {self.project} has no iteration field")
        its = (field["configuration"].get("iterations") or []) + (field["configuration"].get("completedIterations") or [])
        target = next((i for i in its if i["title"].lower() == sprint.lower() or i["id"] == sprint), None)
        if not target:
            raise TrackerError(f"no iteration {sprint!r} in GitHub project {self.project}")
        for n in numbers:
            self.set_field(f"https://github.com/{self.repo}/issues/{n}", field["id"], iteration=target["id"])
        return f"moved {', '.join(f'#{n}' for n in numbers)} to {target['title']}"


def github_category(name: str) -> str:
    n = name.lower()
    if n in ("done", "closed", "shipped", "complete", "completed"):
        return "done"
    if "progress" in n or n in ("doing", "in review", "review", "started"):
        return "started"
    return "todo"


# ---------------------------------------------------------------- Jira Cloud (REST)

class Jira:
    def __init__(self, tracker: dict, data_dir: Path | None, http=http_json):
        self.site = str(tracker.get("site") or "").strip().removeprefix("https://").rstrip("/")
        self.project = str(tracker.get("project") or "").strip()
        self.board = tracker.get("board")
        if not self.site or not self.project:
            raise NotConfigured("the Jira tracker needs `site` (you.atlassian.net) and `project` (its key)")
        email, token = secret("jira-email", data_dir), secret("jira-token", data_dir)
        if not email or not token:
            raise NoAccess("no Jira email and API token on this Mac (Settings → Connections, or KB_JIRA_EMAIL/KB_JIRA_TOKEN)")
        self.auth = {"Authorization": "Basic " + base64.b64encode(f"{email}:{token}".encode()).decode()}
        self.http = http

    def call(self, method, path, body=None):
        return self.http(method, f"https://{self.site}{path}", self.auth, body)

    def key(self, ref) -> str:
        r = str(ref).strip().lstrip("#")
        return r if "-" in r else f"{self.project}-{r}"

    def item(self, ref) -> dict:
        k = self.key(ref)
        d = self.call("GET", f"/rest/api/3/issue/{k}?fields=summary,status,assignee,issuetype,description,sprint")
        f = d.get("fields") or {}
        return _item(k, f.get("summary", ""), (f.get("status") or {}).get("name", ""), (f.get("issuetype") or {}).get("name", ""),
                     (f.get("assignee") or {}).get("displayName", ""), f"https://{self.site}/browse/{k}",
                     description=adf_text(f.get("description")))

    def set_state(self, ref, wanted: str) -> str:
        k = self.key(ref)
        got = self.call("GET", f"/rest/api/3/issue/{k}/transitions").get("transitions", [])
        cats = {"new": "todo", "indeterminate": "started", "done": "done"}
        states = [{"name": t["to"]["name"], "id": t["id"],
                   "category": cats.get(((t.get("to") or {}).get("statusCategory") or {}).get("key", ""), "")} for t in got]
        states += [{"name": t["name"], "id": t["id"], "category": ""} for t in got]
        target = pick_state(states, wanted)
        if not target:
            names = ", ".join(sorted({s["name"] for s in states}))
            raise TrackerError(f"{k} can't go to {wanted!r} from where it is; it can go to: {names or 'nothing'}")
        self.call("POST", f"/rest/api/3/issue/{k}/transitions", {"transition": {"id": target["id"]}})
        return f"{k} is now {target['name']}"

    def assign(self, ref, who: str) -> str:
        k = self.key(ref)
        if who == "me":
            account = self.call("GET", "/rest/api/3/myself")["accountId"]
        else:
            users = self.call("GET", f"/rest/api/3/user/search?query={urllib.parse.quote(who)}")
            if not users:
                raise TrackerError(f"no Jira user matches {who!r}")
            account = users[0]["accountId"]
        self.call("PUT", f"/rest/api/3/issue/{k}/assignee", {"accountId": account})
        return f"{k} assigned to {who}"

    def note(self, ref, text: str, comment: bool) -> str:
        k = self.key(ref)
        if comment:
            self.call("POST", f"/rest/api/3/issue/{k}/comment", {"body": adf(text)})
            return f"{k} comment added"
        old = (self.call("GET", f"/rest/api/3/issue/{k}?fields=description").get("fields") or {}).get("description")
        doc = old if isinstance(old, dict) and old.get("type") == "doc" else {"type": "doc", "version": 1, "content": []}
        doc["content"] = (doc.get("content") or []) + adf(text)["content"]
        self.call("PUT", f"/rest/api/3/issue/{k}", {"fields": {"description": doc}})
        return f"{k} description updated"

    def find(self, query: str, limit: int) -> list[dict]:
        q = query.strip().lstrip("#")
        words = " AND ".join(f'summary ~ "{w.replace(chr(34), "")}"' for w in q.split())
        jql = f'project = "{self.project}" AND ' + (f"(key = {self.key(q)} OR ({words}))" if q.replace("-", "").isalnum()
                                                     and any(c.isdigit() for c in q) else f"({words})")
        got = self.call("POST", "/rest/api/3/search/jql", {"jql": jql + " ORDER BY updated DESC", "maxResults": limit,
                                                           "fields": ["summary", "status", "issuetype"]})
        return [_item(i["key"], i["fields"].get("summary", ""), (i["fields"].get("status") or {}).get("name", ""),
                      (i["fields"].get("issuetype") or {}).get("name", ""), url=f"https://{self.site}/browse/{i['key']}")
                for i in got.get("issues", [])]

    def sprints(self) -> list[dict]:
        if not self.board:
            raise TrackerError("Jira sprints belong to a board: set `tracker.board` (its number) in the scope's settings")
        got = self.call("GET", f"/rest/agile/1.0/board/{int(self.board)}/sprint?state=active,future,closed&maxResults=50")
        return [{"id": s["id"], "name": s["name"], "start": s.get("startDate", ""), "end": s.get("endDate", ""),
                 "state": s.get("state", "")} for s in got.get("values", [])]

    def move(self, refs: list, sprint: str | None) -> str:
        keys = [self.key(r) for r in refs]
        if not sprint:
            self.call("POST", "/rest/agile/1.0/backlog/issue", {"issues": keys})
            return f"moved {', '.join(keys)} to the backlog"
        target = next((s for s in self.sprints() if str(s["id"]) == str(sprint) or s["name"].lower() == sprint.lower()), None)
        if not target:
            raise TrackerError(f"no sprint {sprint!r} on board {self.board}")
        self.call("POST", f"/rest/agile/1.0/sprint/{target['id']}/issue", {"issues": keys})
        return f"moved {', '.join(keys)} to {target['name']}"


def adf(text: str) -> dict:
    """Plain text as an Atlassian document: a paragraph per blank-line-separated block."""
    paras = [p.strip() for p in text.strip().split("\n\n") if p.strip()]
    return {"type": "doc", "version": 1, "content": [
        {"type": "paragraph", "content": [{"type": "text", "text": p}]} for p in paras]}


def adf_text(doc) -> str:
    if not isinstance(doc, dict):
        return str(doc or "")
    out = []

    def walk(n):
        if n.get("type") == "text":
            out.append(n.get("text", ""))
        for c in n.get("content") or []:
            walk(c)
        if n.get("type") == "paragraph":
            out.append("\n\n")
    walk(doc)
    return "".join(out).strip()


# ---------------------------------------------------------------- Linear (GraphQL)

class Linear:
    URL = "https://api.linear.app/graphql"

    def __init__(self, tracker: dict, data_dir: Path | None, http=http_json):
        self.team = str(tracker.get("team") or "").strip()
        if not self.team:
            raise NotConfigured("the Linear tracker needs `team` (its key, like ENG) in the scope's settings")
        key = secret("linear-key", data_dir)
        if not key:
            raise NoAccess("no Linear API key on this Mac (Settings → Connections, or KB_LINEAR_KEY)")
        self.auth = {"Authorization": key}
        self.http = http
        self._team_id = None

    def gql(self, query: str, **variables):
        got = self.http("POST", self.URL, self.auth, {"query": query, "variables": variables})
        if got.get("errors"):
            raise TrackerError("Linear: " + "; ".join(e.get("message", "") for e in got["errors"])[:300])
        return got.get("data") or {}

    def ref(self, r) -> str:
        s = str(r).strip().lstrip("#")
        return s if "-" in s else f"{self.team}-{s}"

    def team_id(self) -> str:
        if not self._team_id:
            nodes = self.gql("query($k: String!) { teams(filter: {key: {eq: $k}}) { nodes { id } } }", k=self.team)["teams"]["nodes"]
            if not nodes:
                raise TrackerError(f"no Linear team {self.team}")
            self._team_id = nodes[0]["id"]
        return self._team_id

    def issue(self, r) -> dict:
        i = self.gql("""query($id: String!) { issue(id: $id) { id identifier title url description
            state { name type } assignee { name } cycle { number name } } }""", id=self.ref(r))["issue"]
        if not i:
            raise TrackerError(f"no Linear issue {self.ref(r)}")
        return i

    def item(self, r) -> dict:
        i = self.issue(r)
        cycle = i.get("cycle") or {}
        return _item(i["identifier"], i["title"], i["state"]["name"], "issue", (i.get("assignee") or {}).get("name", ""),
                     i["url"], cycle.get("name") or (f"Cycle {cycle['number']}" if cycle.get("number") else ""),
                     i.get("description") or "")

    def set_state(self, r, wanted: str) -> str:
        i = self.issue(r)
        nodes = self.gql("query($id: String!) { team(id: $id) { states { nodes { id name type } } } }",
                         id=self.team_id())["team"]["states"]["nodes"]
        cats = {"unstarted": "todo", "backlog": "todo", "started": "started", "completed": "done", "canceled": "cancelled"}
        target = pick_state([{**s, "category": cats.get(s["type"], "")} for s in nodes], wanted)
        if not target:
            raise TrackerError(f"Linear team {self.team} has no state {wanted!r}")
        self.gql("mutation($id: String!, $s: String!) { issueUpdate(id: $id, input: {stateId: $s}) { success } }",
                 id=i["id"], s=target["id"])
        return f"{i['identifier']} is now {target['name']}"

    def assign(self, r, who: str) -> str:
        i = self.issue(r)
        if who == "me":
            uid = self.gql("query { viewer { id } }")["viewer"]["id"]
        else:
            nodes = self.gql("query($q: String!) { users(filter: {or: [{name: {containsIgnoreCase: $q}}, "
                             "{email: {eq: $q}}]}) { nodes { id } } }", q=who)["users"]["nodes"]
            if not nodes:
                raise TrackerError(f"no Linear user matches {who!r}")
            uid = nodes[0]["id"]
        self.gql("mutation($id: String!, $u: String!) { issueUpdate(id: $id, input: {assigneeId: $u}) { success } }",
                 id=i["id"], u=uid)
        return f"{i['identifier']} assigned to {who}"

    def note(self, r, text: str, comment: bool) -> str:
        i = self.issue(r)
        if comment:
            self.gql("mutation($id: String!, $b: String!) { commentCreate(input: {issueId: $id, body: $b}) { success } }",
                     id=i["id"], b=text)
            return f"{i['identifier']} comment added"
        body = (i.get("description") or "").rstrip()
        self.gql("mutation($id: String!, $d: String!) { issueUpdate(id: $id, input: {description: $d}) { success } }",
                 id=i["id"], d=(body + "\n\n" if body else "") + text)
        return f"{i['identifier']} description updated"

    def find(self, query: str, limit: int) -> list[dict]:
        q = query.strip().lstrip("#")
        if any(c.isdigit() for c in q) and q.replace("-", "").isalnum():
            try:
                return [self.item(q)]
            except TrackerError:
                pass
        nodes = self.gql("""query($k: String!, $q: String!, $n: Int!) { issues(first: $n, orderBy: updatedAt,
            filter: {team: {key: {eq: $k}}, title: {containsIgnoreCase: $q}}) { nodes { identifier title url state { name } } } }""",
                         k=self.team, q=q, n=limit)["issues"]["nodes"]
        return [_item(n["identifier"], n["title"], n["state"]["name"], "issue", url=n["url"]) for n in nodes]

    def sprints(self) -> list[dict]:
        nodes = self.gql("""query($id: String!) { team(id: $id) { cycles(first: 30) { nodes {
            id number name startsAt endsAt isActive isFuture isPast } } } }""", id=self.team_id())["team"]["cycles"]["nodes"]
        def state(c):
            return "active" if c.get("isActive") else "future" if c.get("isFuture") else "closed"
        return sorted([{"id": c["id"], "name": c.get("name") or f"Cycle {c['number']}", "start": c.get("startsAt", ""),
                        "end": c.get("endsAt", ""), "state": state(c)} for c in nodes], key=lambda c: c["start"])

    def move(self, refs: list, sprint: str | None) -> str:
        target = None
        if sprint:
            target = next((c for c in self.sprints() if c["id"] == sprint or c["name"].lower() == sprint.lower()
                           or c["name"].lower() == f"cycle {sprint}".lower()), None)
            if not target:
                raise TrackerError(f"no Linear cycle {sprint!r} in team {self.team}")
        moved = []
        for r in refs:
            i = self.issue(r)
            self.gql("mutation($id: String!, $c: String) { issueUpdate(id: $id, input: {cycleId: $c}) { success } }",
                     id=i["id"], c=target["id"] if target else None)
            moved.append(i["identifier"])
        return f"moved {', '.join(moved)} to " + (target["name"] if target else "no cycle (the backlog)")


def adapter(tracker: dict, data_dir: Path | None, http=http_json, cli=run_cli):
    kind = tracker.get("kind")
    if kind == "github":
        return GitHub(tracker, cli=cli)
    if kind == "jira":
        return Jira(tracker, data_dir, http=http)
    if kind == "linear":
        return Linear(tracker, data_dir, http=http)
    return None
