#!/bin/bash
# Install the cmux "projects" sidebar.
#
#   ./install.sh                     everything below
#   ./install.sh --keep-statusline   leave your own Claude Code status line alone
#                                    (Claude rows then show no context %)
#   ./install.sh --no-codex          do not add hooks to Codex
#
#   - symlinks the sidebar files into ~/.config/cmux/sidebars/ (so edits here
#     hot-reload straight into cmux, no copy step)
#   - Claude Code (~/.claude/settings.json): lifecycle hooks, a ticket hook,
#     the status line (context, cache, rate limit, ticket) and the subagent
#     panel rows
#   - Codex, when ~/.codex exists (~/.codex/hooks.json): the same lifecycle
#     hooks and ticket hook. Codex asks you to approve new hooks once: run
#     `/hooks` inside Codex
#   - any other agent cmux supports (Gemini, OpenCode, Amp, Cursor...) needs
#     nothing from here: `cmux hooks setup` gives the sidebar its state
#
# The paths written into settings point at wherever this folder is, so clone
# it somewhere permanent first. If you move it, run ./install.sh again.
#
# Everything is an idempotent merge: re-running is a safe update, and nothing
# that is not ours is touched. Timestamped backups go to ./backups/ first.
#
# Uninstall with ./uninstall.sh.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SIDEBAR_DIR="$HOME/.config/cmux/sidebars"
SETTINGS="$HOME/.claude/settings.json"
CODEX_DIR="${CODEX_HOME:-$HOME/.codex}"
CODEX_HOOKS="$CODEX_DIR/hooks.json"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/cmux-projects-sidebar"
BACKUP_DIR="$HERE/backups/$(date +%Y%m%d-%H%M%S)"

KEEP_STATUSLINE=0
CODEX=1
for arg in "$@"; do
    case "$arg" in
        --keep-statusline) KEEP_STATUSLINE=1 ;;
        --no-codex) CODEX=0 ;;
        -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
        *) echo "unknown option: $arg"; exit 2 ;;
    esac
done
[ -d "$CODEX_DIR" ] || CODEX=0

CMUX="${CMUX_CLAUDE_HOOK_CMUX_BIN:-/Applications/cmux.app/Contents/Resources/bin/cmux}"
[ -x "$CMUX" ] || CMUX="$(command -v cmux)" || { echo "cmux CLI not found"; exit 1; }

echo "==> cmux projects sidebar"

missing=""
for dep in jq python3 git; do
    command -v "$dep" >/dev/null 2>&1 || missing="$missing $dep"
done
if [ -n "$missing" ]; then
    echo "missing:$missing   (macOS: brew install jq; python3 and git come with the Xcode command line tools)"
    exit 1
fi

chmod +x "$HERE"/bin/*.sh "$HERE"/bin/*.py

# ---------------------------------------------------------------- backup
for f in "$SETTINGS" "$CODEX_HOOKS"; do
    if [ -f "$f" ]; then
        mkdir -p "$BACKUP_DIR"
        cp "$f" "$BACKUP_DIR/$(basename "$(dirname "$f")")-$(basename "$f")"
    fi
done
if [ -d "$BACKUP_DIR" ]; then echo "    backed up settings -> $BACKUP_DIR"; fi

# ---------------------------------------------------------------- sidebars
mkdir -p "$SIDEBAR_DIR"
for f in "$HERE"/sidebars/*.swift; do
    ln -sfn "$f" "$SIDEBAR_DIR/$(basename "$f")"
done
echo "    linked $(ls -1 "$HERE"/sidebars/*.swift | wc -l | tr -d ' ') sidebar(s) into $SIDEBAR_DIR"

# ---------------------------------------------------------------- hooks
python3 - "$HERE" "$SETTINGS" "$CODEX_HOOKS" "$KEEP_STATUSLINE" "$CODEX" <<'PY'
import json, os, sys

here, settings_path, codex_path = sys.argv[1], sys.argv[2], sys.argv[3]
keep_statusline, codex = sys.argv[4] == "1", sys.argv[5] == "1"
status = os.path.join(here, "bin", "cmux-status.sh")
ticket = os.path.join(here, "bin", "ticket.py")
statusline = os.path.join(here, "bin", "cmux-statusline.sh")
subagent = os.path.join(here, "bin", "subagent-statusline.sh")

# How we recognise our own entries, including ones from older installs.
MARKS = ("cmux-status.sh", "ticket.py", "claude-ticket.py")


def load(path):
    try:
        with open(path) as fh:
            return json.load(fh)
    except FileNotFoundError:
        return {}


def save(path, cfg):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        json.dump(cfg, fh, indent=2)
        fh.write("\n")


def merge(cfg, want):
    """Drop every hook of ours, then add `want`: (event, matcher, command, async, timeout)."""
    hooks = cfg.setdefault("hooks", {})
    for event, groups in list(hooks.items()):
        for g in groups:
            g["hooks"] = [h for h in g.get("hooks", []) if not any(m in h.get("command", "") for m in MARKS)]
        hooks[event] = [g for g in groups if g.get("hooks")]
        if not hooks[event]:
            del hooks[event]
    for event, matcher, cmd, is_async, timeout in want:
        entry = {"type": "command", "command": cmd, "timeout": timeout}
        if is_async:
            entry["async"] = True
        hooks.setdefault(event, []).append({"matcher": matcher, "hooks": [entry]})
    return len(want)


def st(kind, agent=""):
    return f'"{status}" {kind}' + (f" {agent}" if agent else "")


# Liveness (working / idle / ended) is cmux's own. These record only what cmux
# cannot tell: whether a session stopped for a permission, a question, or
# because it finished. The ticket hook notes an issue the session changed.
CLAUDE = [
    ("UserPromptSubmit",  "",                st("running"),    False, 5),
    ("PostToolUse",       "",                st("running"),    True,  5),  # a granted permission or answered question
    ("PreToolUse",        "AskUserQuestion", st("question"),   True,  5),
    ("PermissionRequest", "",                st("permission"), True,  5),
    ("Notification",      "",                st("notify"),     True,  5),
    ("Stop",              "",                st("done"),       False, 5),
    ("SessionEnd",        "",                st("clear"),      False, 2),
    ("PostToolUse",       "Bash|mcp__.*",    f'"{ticket}" hook', True, 5),
]

# Codex's hooks mirror Claude Code's (codex-cli 0.124+). Timeouts are seconds;
# SessionEnd allows at most 3. A question is the request_user_input tool.
CODEX = [
    ("UserPromptSubmit",  "",                   st("running", "codex"),    False, 5),
    ("PostToolUse",       "",                   st("running", "codex"),    True,  5),
    ("PreToolUse",        "request_user_input", st("question", "codex"),   True,  5),
    ("PermissionRequest", "",                   st("permission", "codex"), True,  5),
    ("Stop",              "",                   st("done", "codex"),       False, 5),
    ("SessionEnd",        "",                   st("clear", "codex"),      False, 3),
    ("PostToolUse",       "",                   f'"{ticket}" hook',        True,  5),
]

cfg = load(settings_path)
n = merge(cfg, CLAUDE)
# Status line: the old one stays in the backup. refreshInterval keeps the cache
# countdown and rate-limit reset current while the session is idle.
if not keep_statusline:
    cfg["statusLine"] = {"type": "command", "command": statusline, "refreshInterval": 30}
cfg["subagentStatusLine"] = {"type": "command", "command": subagent}
save(settings_path, cfg)
print(f"    Claude Code: {n} hooks, " + ("status line left as it was" if keep_statusline else "status line") + ", subagent rows")

if codex:
    c = load(codex_path)
    n = merge(c, CODEX)
    save(codex_path, c)
    print(f"    Codex: {n} hooks in {codex_path}")
PY

# A config from the first release (Jira only) becomes the new tracker config.
if [ -f "$CONF_DIR/jira.json" ] && [ ! -f "$CONF_DIR/tickets.json" ]; then
    python3 - "$CONF_DIR" <<'PY'
import json, sys
d = sys.argv[1]
old = json.load(open(f"{d}/jira.json"))
provs = [{"type": "jira", "site": old["site"], "via": "twg"}] if old.get("site") else []
for proj, site in (old.get("sites") or {}).items():
    provs.insert(0, {"type": "jira", "site": site, "via": "twg", "twg_site": site, "projects": [proj]})
json.dump({"providers": provs}, open(f"{d}/tickets.json", "w"), indent=2)
PY
    echo "    converted jira.json -> tickets.json"
fi

# ---------------------------------------------------------------- activate
"$CMUX" sidebar validate 2>&1 | sed 's/^/    /'
echo
echo "Done. Pick it with:  cmux sidebar select projects"
echo
echo "Hooks take effect on the NEXT turn in each session; the status line when a"
echo "Claude Code session restarts."
if [ "$CODEX" = 1 ]; then
    echo "Codex: open codex and run /hooks once to approve the new hooks."
fi
echo "Other agents (Gemini, OpenCode, Amp, Cursor...): cmux hooks setup"
echo "Tickets from Jira, Linear, GitHub, Plane or Beads: see TRACKERS.md"
