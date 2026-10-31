#!/usr/bin/env python3
"""The Jira ticket a Claude Code session is working on, for the status line.

Optional. It needs Atlassian's TWG CLI (`twg`) and a config file naming your
Jira site(s); without either it does nothing and the status line shows no ticket.

  ~/.config/cmux-projects-sidebar/jira.json
  {"site": "yourcompany.atlassian.net",
   "sites": {"OTHER": "other-company.atlassian.net"}}   # optional, per project key

  claude-ticket.py hook          PostToolUse(Bash) hook: JSON on stdin
  claude-ticket.py refresh KEY   fetch KEY's title and status into the cache
  claude-ticket.py resolve SESSION KEY
                                 after a numeric transition: refresh KEY, then
                                 claim or release it by the status it landed in

Which ticket: the one this session last moved to In Progress
(`twg jira workitem update --id KEY --status "In Progress"`, or `transition
--id KEY --transition-id "In Progress"`), cleared when the
same session moves it to Done. A numeric transition id (`--transition-id 21`)
names no status, so after one the ticket is read back and the status it landed
in decides. Moving a ticket to In Progress is what a session does when it
starts work, so the claim is the signal, not a guess. The status line falls
back to a key at the start of the branch name.

The status line itself never calls Jira: twg takes ~0.6s, and the line re-renders
constantly. It reads the cache and, when an entry is missing or older than
REFRESH_AFTER, starts `refresh` detached.

State, all under ~/.cache/claude-statusline/:
  sessions/<session_id>   the claimed key
  tickets/<KEY>.json      {"key", "summary", "status", "url", "fetched"}
"""
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

CACHE = Path.home() / ".cache" / "claude-statusline"
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "cmux-projects-sidebar" / "jira.json"
KEY = r"([A-Z][A-Z0-9]+-\d+)"
UPDATE = re.compile(r"twg\s+jira\s+workitem\s+(?:update|transition)\b")
ID = re.compile(rf"--id[=\s]+[\"']?{KEY}")
# `update --status X`, or `transition --transition-id X`, which is the form the
# jira-work-tracking skill teaches. A numeric transition id is
# resolved after the fact, by reading the ticket back.
STATUS = re.compile(r"--(?:status|transition-id)[=\s]+(?:\"([^\"]+)\"|'([^']+)'|(\S+))")


def site_for(project):
    """(site, is_override) for a Jira project key, from the config file.

    `site` is the one twg is logged in to; `sites` maps other project keys to
    other Atlassian sites, which twg reaches through TWG_SITE.
    """
    try:
        cfg = json.loads(CONFIG.read_text())
    except (OSError, ValueError):
        return None, False
    other = (cfg.get("sites") or {}).get(project)
    if other:
        return other, True
    return cfg.get("site"), False


def claims(command):
    """(key, status) for each literal `twg jira workitem update` or `transition` in a command."""
    found = []
    for part in re.split(r"&&|\|\||;|\n", command):
        if not UPDATE.search(part):
            continue
        k, s = ID.search(part), STATUS.search(part)
        if k and s:
            found.append((k.group(1), next(g for g in s.groups() if g)))
    return found


def hook():
    try:
        event = json.load(sys.stdin)
    except ValueError:
        return 0
    sid = event.get("session_id")
    command = (event.get("tool_input") or {}).get("command") or ""
    if not sid or not re.fullmatch(r"[A-Za-z0-9-]+", sid) or "twg" not in command:
        return 0
    if not CONFIG.exists():  # Jira not configured: the feature is off
        return 0
    path = CACHE / "sessions" / sid
    path.parent.mkdir(parents=True, exist_ok=True)
    for key, status in claims(command):
        if status.isdigit():
            start_detached("resolve", sid, key)  # which status 21 is, only Jira knows
            continue
        apply(sid, key, status)
        # The status just changed, so the cached one is stale either way.
        start_detached("refresh", key)
    return 0


def apply(sid, key, status):
    """Claim KEY for the session on In Progress; release it on Done."""
    path = CACHE / "sessions" / sid
    if status.lower() == "in progress":
        path.write_text(key + "\n")
    elif status.lower() == "done" and path.exists() and path.read_text().strip() == key:
        path.unlink()


def resolve(sid, key):
    if not re.fullmatch(r"[A-Za-z0-9-]+", sid) or not re.fullmatch(KEY, key):
        return 2
    for _ in range(10):  # another refresh of KEY may hold the lock; wait it out
        if refresh(key) == 0 and not (CACHE / "tickets" / f".{key}.lock").exists():
            break
        time.sleep(1)
    try:
        data = json.loads((CACHE / "tickets" / f"{key}.json").read_text())
    except (OSError, ValueError):
        return 1
    if time.time() - data.get("fetched", 0) > 30:
        return 1  # a stale read says nothing about this transition
    apply(sid, key, data.get("status", ""))
    return 0


def start_detached(*args):
    subprocess.Popen([sys.executable, os.path.abspath(__file__), *args],
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)


def refresh(key):
    if not re.fullmatch(KEY, key):
        return 2
    out_dir = CACHE / "tickets"
    out_dir.mkdir(parents=True, exist_ok=True)
    lock = out_dir / f".{key}.lock"
    try:  # one fetch per key at a time; a lock older than a minute is abandoned
        if lock.exists() and time.time() - lock.stat().st_mtime < 60:
            return 0
        lock.touch()
        site, override = site_for(key.split("-")[0])
        if not site:
            return 1
        env = dict(os.environ)
        if override:
            env["TWG_SITE"] = site
        r = subprocess.run(["twg", "jira", "workitem", "get", key], capture_output=True,
                           text=True, timeout=30, env=env)
        first = r.stdout.split("\n", 1)[0]
        if r.returncode != 0 or not first.startswith(key + ":"):
            return 1
        m = re.search(r"^status:\n(?:\s+\w+:.*\n)*?\s+name: (.+)$", r.stdout, re.M)
        data = {"key": key, "summary": first[len(key) + 1:].strip(),
                "status": m.group(1).strip() if m else "",
                "url": f"https://{site}/browse/{key}", "fetched": int(time.time())}
        tmp = out_dir / f".{key}.tmp"
        tmp.write_text(json.dumps(data))
        tmp.replace(out_dir / f"{key}.json")
        return 0
    except (OSError, subprocess.SubprocessError):
        return 1
    finally:
        try:
            lock.unlink()
        except OSError:
            pass


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "hook":
        sys.exit(hook())
    if len(sys.argv) == 3 and sys.argv[1] == "refresh":
        sys.exit(refresh(sys.argv[2]))
    if len(sys.argv) == 4 and sys.argv[1] == "resolve":
        sys.exit(resolve(sys.argv[2], sys.argv[3]))
    print(__doc__, file=sys.stderr)
    sys.exit(2)
