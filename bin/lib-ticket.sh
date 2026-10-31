# Sourced, not run. The ticket a session is on, from the caches bin/ticket.py
# keeps. Shared by the Claude Code status line and the Codex hook path. Never
# touches the network: a missing or stale entry starts a detached refresh.
#
#   ticket_lookup <session_id> <dir>
#
# Sets: t_key t_display t_summary t_status t_cat t_url  (all "" when none)
#   t_cat is one letter: I in progress, R review, D done, B blocked, O open

T_CACHE="$HOME/.cache/claude-statusline"
T_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/cmux-projects-sidebar/tickets.json"
T_REFRESH_AFTER=300
T_PY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ticket.py"

ticket_lookup() {
    local sid="$1" dir="$2" kdir="$2" branch h bf json name fetched
    t_key=""; t_display=""; t_summary=""; t_status=""; t_cat=""; t_url=""
    [ -f "$T_CONFIG" ] || return 0

    # 1. The ticket this session claimed.
    if [ -n "$sid" ] && [ "$sid" != "-" ] && [ -f "$T_CACHE/sessions/$sid" ]; then
        { IFS= read -r t_key; IFS= read -r kdir; } < "$T_CACHE/sessions/$sid"
        [ -n "$kdir" ] || kdir="$dir"
    fi

    # 2. Else one in the branch name, resolved once per directory + branch.
    if [ -z "$t_key" ] && [ -n "$dir" ] && [ "$dir" != "-" ] && [ -d "$dir" ]; then
        branch=$(git -C "$dir" symbolic-ref --short -q HEAD 2>/dev/null)
        case "$branch" in ""|main|master|develop|trunk) ;; *)
            h=$(printf '%s\n%s' "$dir" "$branch" | md5 -q)
            bf="$T_CACHE/branches/$h"
            if [ -f "$bf" ]; then
                t_key=$(cat "$bf")
            elif [ -x "$T_PY" ]; then
                ( "$T_PY" branch "$dir" "$branch" >/dev/null 2>&1 & ) >/dev/null 2>&1
            fi ;;
        esac
    fi

    [[ "$t_key" =~ ^[A-Za-z0-9/._#-]+$ ]] || { t_key=""; return 0; }

    name=$(printf '%s' "$t_key" | tr -c 'A-Za-z0-9._-' '_')
    json="$T_CACHE/tickets/$name.json"
    fetched=0
    if [ -f "$json" ]; then
        IFS=$'\t' read -r t_display t_summary t_status t_cat t_url fetched < <(
            jq -r '[.display, .summary, .status, .cat, .url, (.fetched|tostring)]
                   | map(if . == "" or . == null then "-" else . end) | @tsv' "$json" 2>/dev/null)
        for v in t_display t_summary t_status t_cat t_url; do
            [ "${!v}" = "-" ] && printf -v "$v" '%s' ""
        done
    fi
    [ -n "$t_display" ] || t_display="$t_key"
    [ -n "$t_cat" ] || t_cat="O"
    if [ $(( $(date +%s) - ${fetched:-0} )) -gt $T_REFRESH_AFTER ] && [ -x "$T_PY" ]; then
        ( "$T_PY" refresh "$t_key" "$kdir" >/dev/null 2>&1 & ) >/dev/null 2>&1
    fi
    return 0
}
