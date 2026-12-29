#!/usr/bin/env python3
"""The ticket a coding-agent session is working on, from whichever tracker you use.

Optional, and off until ~/.config/cmux-projects-sidebar/tickets.json exists.
Supported trackers: Jira, Linear, GitHub Issues, Plane, Beads, plus any other
through a command of your own. See TRACKERS.md for setup.

  ticket.py hook                    PostToolUse hook (Claude Code, Codex): JSON on stdin
  ticket.py refresh KEY [DIR]       fetch KEY's title, status and link into the cache
  ticket.py resolve SESSION KEY [DIR]
                                    refresh KEY, then claim or release it for SESSION
  ticket.py branch DIR BRANCH       the ticket a branch name points at, cached
  ticket.py test KEY [DIR]          fetch KEY now and print the result (for setup)
  ticket.py check                   print the configuration as it was understood

Which ticket: the one this session last changed into an in-progress state.
When an agent runs a command or MCP tool that changes an issue (a status
change, an assignment, `bd update --claim`, `gh issue develop`), the hook does
not try to parse every tracker's syntax. It reads the issue back from the
tracker: in progress means the session claims it, done means it lets it go.
The status line falls back to a ticket in the branch name.

Nothing here ever blocks the status line: it reads the cache and starts
`refresh` detached when an entry is missing or stale.

State, under ~/.cache/claude-statusline/:
  sessions/<session_id>   "<KEY>\\n<DIR>"   the claimed ticket and where it was claimed
  tickets/<name>.json     {"key", "display", "summary", "status", "cat", "url", "fetched"}
  branches/<hash>         the key a directory + branch resolved to ("" for none)
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

CACHE = Path.home() / ".cache" / "claude-statusline"
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "cmux-projects-sidebar" / "tickets.json"
KEYCHAIN_SERVICE = "cmux-projects-sidebar"
TIMEOUT = 20

# Status category, one letter, as the sidebar colours it:
#   I in progress   R in review   D done   B blocked   O open / anything else
CATS = "IRDBO"


# ---------------------------------------------------------------- config

def load_config():
    try:
        cfg = json.loads(CONFIG.read_text())
    except (OSError, ValueError):
        return []
    return [p for p in cfg.get("providers", []) if isinstance(p, dict) and p.get("type")]


def secret(name, *env_names):
    """A token from the environment, else the macOS Keychain.

    Keychain entries are service "cmux-projects-sidebar", account <name>:
      security add-generic-password -U -s cmux-projects-sidebar -a <name> -w
    """
    for e in env_names:
        if os.environ.get(e):
            return os.environ[e]
    if shutil.which("security"):
        r = subprocess.run(["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-a", name, "-w"],
                           capture_output=True, text=True)
        if r.returncode == 0:
            return r.stdout.strip()
    return ""


def http_json(url, headers=None, data=None):
    req = urllib.request.Request(url, headers=headers or {}, data=data)
    with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
        return json.loads(r.read().decode())


def run_json(cmd, cwd=None, env=None):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=TIMEOUT, cwd=cwd or None, env=env)
    if r.returncode != 0:
        return None
    try:
        return json.loads(r.stdout)
    except ValueError:
        return None


def category(status, hint=""):
    """One letter from a status name and, when the tracker has one, its category."""
    s, h = (status or "").lower(), (hint or "").lower()
    if h in ("done", "completed", "canceled", "cancelled", "closed") or re.search(r"\b(done|closed|complete|completed|resolved|cancell?ed|merged|won't)\b", s):
        return "D"
    if "block" in s or "paused" in s:
        return "B"
    if "review" in s or h == "review":
        return "R"
    if h in ("started", "in_progress", "indeterminate", "in progress") or re.search(r"(progress|doing|started|active|in_progress)", s):
        return "I"
    return "O"


# ---------------------------------------------------------------- providers
#
# Each provider: keys(text) finds its issue keys in free text; owns(key) says
# whether a canonical key is its; fetch(key, dir) returns
# {"display", "summary", "status", "cat", "url"} or None.

class Provider:
    def __init__(self, cfg):
        self.cfg = cfg
        self.prefixes = [p.upper() for p in cfg.get("projects", [])]

    def project_ok(self, key):
        return not self.prefixes or key.split("-")[0].upper() in self.prefixes

    # Jira, Linear and Plane all write keys as PROJ-123. Uppercase only, as
    # trackers and their CLIs print them, so "utf-8" in a commit message is
    # not a ticket. "projects" in the config narrows it further.
    def keys(self, text):
        return [k for k in re.findall(r"\b([A-Z][A-Z0-9]{1,9}-\d+)\b", text) if self.project_ok(k)]

    def owns(self, key):
        return bool(re.fullmatch(r"[A-Z][A-Z0-9]{1,9}-\d+", key)) and self.project_ok(key)

    def from_branch(self, branch):
        # PROJ-42-fix, feature/PROJ-42, user/eng-123-title (Linear's format)
        m = re.search(r"(?:^|/)([A-Za-z][A-Za-z0-9]{1,9}-\d+)(?:\b|_|$)", branch)
        return m.group(1).upper() if m and self.project_ok(m.group(1)) else ""


class Jira(Provider):
    """via "acli" (Atlassian CLI), "twg" (TWG CLI) or "api" (REST, email + API token)."""

    def fetch(self, key, d):
        site = self.cfg.get("site", "").removeprefix("https://").rstrip("/")
        via = self.cfg.get("via") or ("acli" if shutil.which("acli") else "api")
        url = f"https://{site}/browse/{key}" if site else ""
        if via == "acli":
            data = run_json(["acli", "jira", "workitem", "view", key, "--fields", "summary,status", "--json"])
            if not data:
                return None
            f = data.get("fields", data)
            st = f.get("status") or {}
            return {"summary": f.get("summary", ""), "status": st.get("name", ""),
                    "cat": category(st.get("name", ""), (st.get("statusCategory") or {}).get("key", "")), "url": url}
        if via == "twg":
            env = dict(os.environ)
            if self.cfg.get("twg_site"):
                env["TWG_SITE"] = self.cfg["twg_site"]
            r = subprocess.run(["twg", "jira", "workitem", "get", key], capture_output=True, text=True,
                               timeout=TIMEOUT, env=env)
            # Not always the first line: twg 1.6 prints "✓ Completed ..." above it.
            first = next((l for l in r.stdout.splitlines() if l.startswith(key + ":")), "")
            if r.returncode != 0 or not first:
                return None
            m = re.search(r"^status:\n(?:\s+\w+:.*\n)*?\s+name: (.+)$", r.stdout, re.M)
            status = m.group(1).strip() if m else ""
            return {"summary": first[len(key) + 1:].strip(), "status": status, "cat": category(status), "url": url}
        # REST API v3 with basic auth: email + API token
        email = self.cfg.get("email") or os.environ.get("JIRA_EMAIL", "")
        token = secret("jira", "JIRA_API_TOKEN")
        if not (site and email and token):
            return None
        import base64
        auth = base64.b64encode(f"{email}:{token}".encode()).decode()
        data = http_json(f"https://{site}/rest/api/3/issue/{key}?fields=summary,status",
                         {"Authorization": f"Basic {auth}", "Accept": "application/json"})
        f = data.get("fields", {})
        st = f.get("status") or {}
        return {"summary": f.get("summary", ""), "status": st.get("name", ""),
                "cat": category(st.get("name", ""), (st.get("statusCategory") or {}).get("key", "")), "url": url}


class Linear(Provider):
    """GraphQL API with a personal API key (LINEAR_API_KEY or Keychain "linear")."""

    def fetch(self, key, d):
        token = secret("linear", "LINEAR_API_KEY")
        if not token:
            return None
        q = {"query": "query($id: String!) { issue(id: $id) { identifier title url state { name type } } }",
             "variables": {"id": key}}
        data = http_json("https://api.linear.app/graphql",
                         {"Authorization": token, "Content-Type": "application/json"},
                         json.dumps(q).encode())
        i = (data.get("data") or {}).get("issue")
        if not i:
            return None
        st = i.get("state") or {}
        return {"summary": i.get("title", ""), "status": st.get("name", ""),
                "cat": category(st.get("name", ""), st.get("type", "")), "url": i.get("url", "")}


class Plane(Provider):
    """REST API with an API key (PLANE_API_KEY or Keychain "plane"). Cloud or self-hosted."""

    def fetch(self, key, d):
        token = secret("plane", "PLANE_API_KEY")
        base = (self.cfg.get("url") or "https://api.plane.so").rstrip("/")
        slug = self.cfg.get("workspace", "")
        if not (token and slug):
            return None
        h = {"X-API-Key": token, "Accept": "application/json"}
        i = http_json(f"{base}/api/v1/workspaces/{slug}/work-items/{key}/?expand=state", h)
        st = i.get("state") or {}
        if not isinstance(st, dict):
            st = {}
        app = (self.cfg.get("app_url") or base.replace("://api.", "://app.")).rstrip("/")
        return {"summary": i.get("name", ""), "status": st.get("name", ""),
                "cat": category(st.get("name", ""), st.get("group", "")),
                "url": f"{app}/{slug}/browse/{key}/"}


class GitHub(Provider):
    """GitHub Issues through `gh`, which handles auth. Keys are owner/repo#123."""

    def keys(self, text):
        out = []
        for m in re.finditer(r"\bgh\s+issue\s+(?:edit|develop|close|reopen|comment|view)\s+(?:https://github\.com/([^/\s]+/[^/\s]+)/issues/)?#?(\d+)([^;&|\n]*)", text):
            repo = m.group(1)
            r = re.search(r"(?:-R|--repo)[=\s]+([^\s]+)", m.group(3))
            if r:
                repo = r.group(1)
            out.append(f"{repo or ''}#{m.group(2)}")
        # GitHub MCP server (issue_write): {"owner", "repo", "issue_number", ...}
        o = re.search(r'"owner":\s*"([^"]+)"', text)
        r = re.search(r'"repo":\s*"([^"]+)"', text)
        n = re.search(r'"issue_number":\s*"?(\d+)', text)
        if o and r and n:
            out.append(f"{o.group(1)}/{r.group(1)}#{n.group(1)}")
        return out

    def owns(self, key):
        return bool(re.fullmatch(r"(?:[\w.-]+/[\w.-]+)?#\d+", key))

    def from_branch(self, branch):
        m = re.match(r"(?:[\w.-]+/)?(?:gh-|issue-)?(\d+)-", branch)  # gh issue develop: 123-title
        return f"#{m.group(1)}" if m else ""

    def fetch(self, key, d):
        repo, _, num = key.partition("#")
        if not num:
            return None
        cmd = ["gh", "issue", "view", num]
        if repo:
            cmd += ["--repo", repo]
        # Project-board status needs the read:project scope; without it, plain state.
        data = run_json(cmd + ["--json", "title,state,url,projectItems"], cwd=d) \
            or run_json(cmd + ["--json", "title,state,url"], cwd=d)
        if not data:
            return None
        status = "Closed" if data.get("state") == "CLOSED" else "Open"
        for item in data.get("projectItems") or []:
            name = (item.get("status") or {}).get("name") if isinstance(item.get("status"), dict) else item.get("status")
            if name:
                status = name
                break
        cat = category(status)
        # An open issue with no project board has no "in progress": being
        # touched by the session while open is the claim.
        if cat == "O" and data.get("state") == "OPEN":
            cat = "I" if self.cfg.get("open_is_in_progress", True) else "O"
        return {"display": f"#{num}", "summary": data.get("title", ""), "status": status, "cat": cat,
                "url": data.get("url", "")}

    def canonical(self, key, d):
        """#123 -> owner/repo#123, from the directory's GitHub remote."""
        if not key.startswith("#"):
            return key
        data = run_json(["gh", "repo", "view", "--json", "nameWithOwner"], cwd=d)
        return f"{data['nameWithOwner']}{key}" if data else ""


class Beads(Provider):
    """Beads (`bd`), the git-backed tracker: local, no auth. Run in the repo."""

    def keys(self, text):
        if not re.search(r"\bbd\s", text) and "beads" not in text:
            return []
        return re.findall(r"\b([a-z0-9][a-z0-9_-]*-[a-z0-9]{1,8}(?:\.\d+)*)\b", text)

    # <prefix>-<hash>, child ids .1 / .1.1; counter mode gives bd-1, bd-2.
    def owns(self, key):
        return bool(re.fullmatch(r"[a-z0-9][a-z0-9_-]*-[a-z0-9]{1,8}(?:\.\d+)*", key))

    def from_branch(self, branch):
        return ""

    def fetch(self, key, d):
        data = run_json(["bd", "show", key, "--json"], cwd=d)
        if isinstance(data, list):
            data = data[0] if data else None
        if not data:
            return None
        status = data.get("status", "")
        return {"summary": data.get("title", ""), "status": status.replace("_", " ").title(),
                "cat": category(status), "url": ""}


class Command(Provider):
    """Anything else: a command that prints {"summary", "status", "url"} as JSON.

    {"type": "command", "pattern": "TASK-\\\\d+", "fetch": "my-tracker show {key} --json"}
    """

    def keys(self, text):
        return re.findall(self.cfg.get("pattern", r"(?!)"), text)

    def owns(self, key):
        return bool(re.fullmatch(self.cfg.get("pattern", r"(?!)"), key))

    def from_branch(self, branch):
        m = re.search(self.cfg.get("pattern", r"(?!)"), branch)
        return m.group(0) if m and self.cfg.get("branch", True) else ""

    def fetch(self, key, d):
        cmd = self.cfg.get("fetch", "")
        if not cmd:
            return None
        data = run_json(["/bin/sh", "-c", cmd.replace("{key}", key)], cwd=d)
        if not data:
            return None
        status = data.get("status", "")
        return {"summary": data.get("summary") or data.get("title", ""), "status": status,
                "cat": data.get("cat") or category(status, data.get("category", "")), "url": data.get("url", "")}


TYPES = {"jira": Jira, "linear": Linear, "plane": Plane, "github": GitHub, "beads": Beads, "command": Command}


def providers():
    return [TYPES[p["type"]](p) for p in load_config() if p["type"] in TYPES]


def provider_for(key, provs=None):
    for p in provs if provs is not None else providers():
        if p.owns(key):
            return p
    return None


# ---------------------------------------------------------------- cache

def cache_name(key):
    return re.sub(r"[^A-Za-z0-9._-]", "_", key)


def refresh(key, d=""):
    out_dir = CACHE / "tickets"
    out_dir.mkdir(parents=True, exist_ok=True)
    name = cache_name(key)
    lock = out_dir / f".{name}.lock"
    try:  # one fetch per key at a time; a lock older than a minute is abandoned
        if lock.exists() and time.time() - lock.stat().st_mtime < 60:
            return 0
        lock.touch()
        p = provider_for(key)
        if not p:
            return 1
        try:
            got = p.fetch(key, d or None)
        except (OSError, ValueError, KeyError, urllib.error.URLError, subprocess.SubprocessError):
            got = None
        data = {"key": key, "display": key, "summary": "", "status": "", "cat": "O", "url": "",
                "fetched": int(time.time()), "ok": bool(got)}
        if got:
            data.update({k: v for k, v in got.items() if v is not None})
        # Status line and sidebar labels are one token wide and ASCII.
        data["cat"] = data["cat"] if data["cat"] in CATS else "O"
        tmp = out_dir / f".{name}.tmp"
        tmp.write_text(json.dumps(data))
        tmp.replace(out_dir / f"{name}.json")
        return 0 if got else 1
    finally:
        try:
            lock.unlink()
        except OSError:
            pass


def cached(key):
    try:
        return json.loads((CACHE / "tickets" / f"{cache_name(key)}.json").read_text())
    except (OSError, ValueError):
        return None


# ---------------------------------------------------------------- claims

WRITE = re.compile(r"update|edit|transition|move|save|claim|start|status|state|develop|assign|close|done|resolve", re.I)


def hook():
    try:
        event = json.load(sys.stdin)
    except ValueError:
        return 0
    if not CONFIG.exists():
        return 0
    sid = str(event.get("session_id") or "")
    if not re.fullmatch(r"[A-Za-z0-9-]+", sid):
        return 0
    tool = str(event.get("tool_name") or "")
    ti = event.get("tool_input") or {}
    command = ti.get("command") if isinstance(ti, dict) else None
    if isinstance(command, list):  # Codex passes argv
        command = " ".join(map(str, command))
    text = command if isinstance(command, str) else tool + " " + json.dumps(ti)
    if not WRITE.search(text):
        return 0
    d = str(event.get("cwd") or os.getcwd())
    provs = providers()
    seen = set()
    for p in provs:
        for key in p.keys(text):
            if isinstance(p, GitHub) and key.startswith("#"):
                key = p.canonical(key, d)
            if key and key not in seen:
                seen.add(key)
                start_detached("resolve", sid, key, d)
    return 0


def resolve(sid, key, d=""):
    if not re.fullmatch(r"[A-Za-z0-9-]+", sid):
        return 2
    for _ in range(10):  # another refresh of KEY may hold the lock; wait it out
        refresh(key, d)
        if not (CACHE / "tickets" / f".{cache_name(key)}.lock").exists():
            break
        time.sleep(1)
    data = cached(key)
    if not data or not data.get("ok") or time.time() - data.get("fetched", 0) > 30:
        return 1  # a stale or failed read says nothing about this change
    path = CACHE / "sessions" / sid
    path.parent.mkdir(parents=True, exist_ok=True)
    if data["cat"] in ("I", "R"):
        path.write_text(f"{key}\n{d}\n")
    elif data["cat"] == "D" and path.exists() and path.read_text().split("\n")[0] == key:
        path.unlink()
    return 0


def branch(d, br):
    """Write the ticket a branch points at to branches/<hash>, "" for none."""
    out = CACHE / "branches"
    out.mkdir(parents=True, exist_ok=True)
    h = hashlib.md5(f"{d}\n{br}".encode()).hexdigest()
    key = ""
    for p in providers():
        k = p.from_branch(br)
        if k and isinstance(p, GitHub):
            k = p.canonical(k, d)
        if k:
            key = k
            break
    (out / h).write_text(key)
    if key:
        refresh(key, d)
    return 0


def start_detached(*args):
    subprocess.Popen([sys.executable, os.path.abspath(__file__), *args],
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)


def check():
    if not CONFIG.exists():
        print(f"not configured: {CONFIG} does not exist (the ticket feature is off)")
        return 1
    provs = load_config()
    if not provs:
        print(f"{CONFIG}: no providers, or not valid JSON")
        return 1
    for p in provs:
        known = "" if p["type"] in TYPES else "   <- unknown type, ignored"
        print(f"{p['type']}: {json.dumps({k: v for k, v in p.items() if k != 'type'})}{known}")
    return 0


def test(key, d=""):
    p = provider_for(key)
    if not p:
        print(f"no configured tracker owns {key!r}")
        return 1
    if isinstance(p, GitHub) and key.startswith("#"):
        key = p.canonical(key, d or os.getcwd())
        if not key:
            print("GitHub: this folder has no GitHub remote; use owner/repo#123")
            return 1
    try:
        got = p.fetch(key, d or os.getcwd())
    except Exception as e:  # setup aid: show the reason
        print(f"{type(p).__name__}: {key}: {type(e).__name__}: {e}")
        return 1
    print(f"{type(p).__name__}: {key}: " + (json.dumps(got) if got else "nothing came back (auth? key?)"))
    return 0 if got else 1


if __name__ == "__main__":
    a = sys.argv[1:]
    if a[:1] == ["hook"]:
        sys.exit(hook())
    if len(a) in (2, 3) and a[0] == "refresh":
        sys.exit(refresh(*a[1:]))
    if len(a) in (3, 4) and a[0] == "resolve":
        sys.exit(resolve(*a[1:]))
    if len(a) == 3 and a[0] == "branch":
        sys.exit(branch(a[1], a[2]))
    if len(a) in (2, 3) and a[0] == "test":
        sys.exit(test(*a[1:]))
    if a == ["check"]:
        sys.exit(check())
    print(__doc__, file=sys.stderr)
    sys.exit(2)
