#!/bin/bash
# Remove exactly what install.sh added: the sidebar symlinks, our Claude Code
# hooks, and the statusLine override. Backups under ./backups are left alone,
# and any other hook or setting is untouched.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SIDEBAR_DIR="$HOME/.config/cmux/sidebars"
SETTINGS="$HOME/.claude/settings.json"

echo "==> removing cmux projects sidebar"

for f in "$HERE"/sidebars/*.swift; do
    link="$SIDEBAR_DIR/$(basename "$f")"
    if [ -L "$link" ]; then
        rm -f "$link"
        echo "    unlinked $(basename "$f")"
    fi
done

python3 - "$SETTINGS" <<'PY'
import json, sys

path = sys.argv[1]
try:
    with open(path) as fh:
        cfg = json.load(fh)
except FileNotFoundError:
    sys.exit(0)

MARK = "cmux-status.sh"
removed = 0
for event, groups in list(cfg.get("hooks", {}).items()):
    for g in groups:
        before = len(g.get("hooks", []))
        g["hooks"] = [h for h in g.get("hooks", [])
                      if MARK not in h.get("command", "") and "claude-ticket.py" not in h.get("command", "")]
        removed += before - len(g["hooks"])
    cfg["hooks"][event] = [g for g in groups if g.get("hooks")]
    if not cfg["hooks"][event]:
        del cfg["hooks"][event]

if MARK.replace("status", "statusline") in (cfg.get("statusLine") or {}).get("command", "") \
   or "cmux-statusline.sh" in (cfg.get("statusLine") or {}).get("command", ""):
    del cfg["statusLine"]
    print("    removed statusLine override (restore the old one from ./backups)")

if "subagent-statusline.sh" in (cfg.get("subagentStatusLine") or {}).get("command", ""):
    del cfg["subagentStatusLine"]
    print("    removed subagentStatusLine")

with open(path, "w") as fh:
    json.dump(cfg, fh, indent=2)
    fh.write("\n")
print(f"    removed {removed} hook(s)")
PY

rm -rf "$HOME/.cache/cmux-sidebar"
echo "    cleared status cache"
echo "Done. Switch sidebars back in cmux if 'projects' was selected."
