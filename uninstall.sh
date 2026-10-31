#!/bin/bash
# Remove exactly what install.sh added: the sidebar symlinks, our hooks in
# Claude Code and Codex, the statusLine and subagentStatusLine, and the
# caches. Backups under ./backups and your tracker config are left alone, and
# any other hook or setting is untouched.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SIDEBAR_DIR="$HOME/.config/cmux/sidebars"
SETTINGS="$HOME/.claude/settings.json"
CODEX_HOOKS="${CODEX_HOME:-$HOME/.codex}/hooks.json"

echo "==> removing cmux projects sidebar"

for f in "$HERE"/sidebars/*.swift; do
    link="$SIDEBAR_DIR/$(basename "$f")"
    if [ -L "$link" ]; then
        rm -f "$link"
        echo "    unlinked $(basename "$f")"
    fi
done

python3 - "$SETTINGS" "$CODEX_HOOKS" <<'PY'
import json, sys

MARKS = ("cmux-status.sh", "ticket.py", "claude-ticket.py")

for path in sys.argv[1:]:
    try:
        with open(path) as fh:
            cfg = json.load(fh)
    except FileNotFoundError:
        continue
    removed = 0
    for event, groups in list(cfg.get("hooks", {}).items()):
        for g in groups:
            before = len(g.get("hooks", []))
            g["hooks"] = [h for h in g.get("hooks", []) if not any(m in h.get("command", "") for m in MARKS)]
            removed += before - len(g["hooks"])
        cfg["hooks"][event] = [g for g in groups if g.get("hooks")]
        if not cfg["hooks"][event]:
            del cfg["hooks"][event]
    if "cmux-statusline.sh" in (cfg.get("statusLine") or {}).get("command", ""):
        del cfg["statusLine"]
        print("    removed statusLine (restore your old one from ./backups)")
    if "subagent-statusline.sh" in (cfg.get("subagentStatusLine") or {}).get("command", ""):
        del cfg["subagentStatusLine"]
        print("    removed subagentStatusLine")
    with open(path, "w") as fh:
        json.dump(cfg, fh, indent=2)
        fh.write("\n")
    print(f"    removed {removed} hook(s) from {path}")
PY

rm -rf "$HOME/.cache/cmux-sidebar" "$HOME/.cache/claude-statusline"
echo "    cleared caches"
echo "Done. Switch sidebars back in cmux if 'projects' was selected."
