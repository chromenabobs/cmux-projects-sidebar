#!/bin/bash
# Install the cmux "projects" sidebar.
#
#   ./install.sh                     everything below
#   ./install.sh --keep-statusline   leave your own Claude Code status line alone
#                                    (the sidebar then shows no context %)
#
#   - symlinks the sidebar files into ~/.config/cmux/sidebars/ (so edits here
#     hot-reload straight into cmux, no copy step)
#   - registers Claude Code lifecycle hooks in ~/.claude/settings.json
#   - points the statusLine at bin/cmux-statusline.sh: one line with a context
#     gauge, cache countdown, rate limit and (optionally) a Jira ticket, plus
#     the context % the sidebar shows
#   - points subagentStatusLine at bin/subagent-statusline.sh: each row in the
#     agent panel labelled by agent type, elapsed time and tokens
#   - registers bin/claude-ticket.py as an async PostToolUse(Bash) hook, which
#     notes the Jira ticket a session claims (a no-op unless Jira is configured)
#
# The paths written into settings.json point at wherever this folder is, so
# clone it somewhere permanent first. If you move it, run ./install.sh again.
#
# Everything is an idempotent merge — re-running is a safe update. A timestamped
# backup of settings.json is written to ./backups/ before any change.
#
# Uninstall with ./uninstall.sh.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SIDEBAR_DIR="$HOME/.config/cmux/sidebars"
SETTINGS="$HOME/.claude/settings.json"
BACKUP_DIR="$HERE/backups/$(date +%Y%m%d-%H%M%S)"

CMUX="${CMUX_CLAUDE_HOOK_CMUX_BIN:-/Applications/cmux.app/Contents/Resources/bin/cmux}"
[ -x "$CMUX" ] || CMUX="$(command -v cmux)" || { echo "cmux CLI not found"; exit 1; }

KEEP_STATUSLINE=0
for arg in "$@"; do
    case "$arg" in
        --keep-statusline) KEEP_STATUSLINE=1 ;;
        -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
        *) echo "unknown option: $arg"; exit 2 ;;
    esac
done

echo "==> cmux projects sidebar"

missing=""
for dep in jq python3 git; do
    command -v "$dep" >/dev/null 2>&1 || missing="$missing $dep"
done
if [ -n "$missing" ]; then
    echo "missing:$missing   (macOS: brew install jq; python3 and git come with the Xcode command line tools)"
    exit 1
fi

chmod +x "$HERE"/bin/*.sh

# ---------------------------------------------------------------- backup
if [ -f "$SETTINGS" ]; then
    mkdir -p "$BACKUP_DIR"
    cp "$SETTINGS" "$BACKUP_DIR/settings.json"
    echo "    backed up settings.json -> $BACKUP_DIR/settings.json"
fi

# ---------------------------------------------------------------- sidebars
mkdir -p "$SIDEBAR_DIR"
for f in "$HERE"/sidebars/*.swift; do
    ln -sfn "$f" "$SIDEBAR_DIR/$(basename "$f")"
done
echo "    linked $(ls -1 "$HERE"/sidebars/*.swift | wc -l | tr -d ' ') sidebar(s) into $SIDEBAR_DIR"

# ---------------------------------------------------------------- hooks
python3 - "$SETTINGS" "$HERE" "$KEEP_STATUSLINE" <<'PY'
import json, os, sys

settings_path, here, keep_statusline = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
status = os.path.join(here, "bin", "cmux-status.sh")
statusline = os.path.join(here, "bin", "cmux-statusline.sh")

try:
    with open(settings_path) as fh:
        cfg = json.load(fh)
except FileNotFoundError:
    cfg = {}

# kind -> (event, matcher, async, timeout). Liveness (working / idle / ended)
# is cmux's own since 0.65; these record only what cmux cannot
# tell: whether a session stopped for a permission, a question, or because it
# finished. `notify` reads notification_type off the payload and maps it.
WANT = [
    ("running",    "UserPromptSubmit",  "",                False, 5),
    ("running",    "PostToolUse",       "",                True,  5),   # a granted permission or an answered question
    ("question",   "PreToolUse",        "AskUserQuestion", True,  5),
    ("permission", "PermissionRequest", "",                True,  5),
    ("notify",     "Notification",      "",                True,  5),
    ("done",       "Stop",              "",                False, 5),
    ("clear",      "SessionEnd",        "",                False, 2),
]

MARK = "cmux-status.sh"  # how we recognise (and later remove) our own entries

hooks = cfg.setdefault("hooks", {})

# Drop every previous entry of ours, whatever event or kind it was registered
# under, so a kind that no longer exists does not linger from an older install.
for event, groups in list(hooks.items()):
    for g in groups:
        g["hooks"] = [h for h in g.get("hooks", []) if MARK not in h.get("command", "")]
    hooks[event] = [g for g in groups if g.get("hooks")]
    if not hooks[event]:
        del hooks[event]

added = 0
for state, event, matcher, is_async, timeout in WANT:
    cmd = f'"{status}" {state}'
    groups = hooks.setdefault(event, [])
    entry = {"type": "command", "command": cmd, "timeout": timeout}
    if is_async:
        entry["async"] = True
    groups.append({"matcher": matcher, "hooks": [entry]})
    added += 1

# The session's Jira ticket for the status line: after each Bash
# call, note a `twg jira workitem update --status` this session ran. Async, so it
# never slows a tool call.
ticket = os.path.join(here, "bin", "claude-ticket.py")
groups = hooks.setdefault("PostToolUse", [])
for g in groups:
    g["hooks"] = [h for h in g.get("hooks", []) if "claude-ticket.py" not in h.get("command", "")]
groups[:] = [g for g in groups if g.get("hooks")]
groups.append({"matcher": "Bash", "hooks": [
    {"type": "command", "command": f'"{ticket}" hook', "timeout": 5, "async": True}]})
added += 1

# statusline: keep the old one in the backup, swap in ours (idempotent).
# refreshInterval keeps the cache countdown and rate-limit reset current while
# the session is idle, when no event would re-run it.
want = {"type": "command", "command": statusline, "refreshInterval": 30}
if not keep_statusline and cfg.get("statusLine") != want:
    cfg["statusLine"] = want

# Subagent rows in the agent panel: agent type, elapsed, tokens,
# then the task, instead of the default name · description · token count.
subagent = os.path.join(here, "bin", "subagent-statusline.sh")
want = {"type": "command", "command": subagent}
if cfg.get("subagentStatusLine") != want:
    cfg["subagentStatusLine"] = want

os.makedirs(os.path.dirname(settings_path), exist_ok=True)
with open(settings_path, "w") as fh:
    json.dump(cfg, fh, indent=2)
    fh.write("\n")

print(f"    registered {added} hook(s) in {settings_path}")
if keep_statusline:
    print("    statusLine left as it was (--keep-statusline)")
else:
    print(f"    statusLine -> {statusline} (every 30s)")
print(f"    subagentStatusLine -> {subagent}")
PY

# ---------------------------------------------------------------- activate
"$CMUX" sidebar validate 2>&1 | sed 's/^/    /'
echo
echo "Done. Pick it with:  cmux sidebar select projects"
echo "Or preview in a pane: cmux sidebar open projects"
echo
echo "Hooks take effect on the NEXT Claude Code turn in each session; the"
echo "statusline change takes effect when a session next restarts."
