#!/bin/bash
# What a coding-agent session is waiting for, for the cmux "projects" sidebar.
#
#   cmux-status.sh running|permission|question|done|clear [codex]
#                                      a hook event; "codex" when Codex sent it
#   cmux-status.sh notify              # reads a Notification hook payload on stdin
#   cmux-status.sh ctx <percent> [ticket] [rate] [cache-expiry] [cat] [title]
#                                      from the Claude Code statusline, every render
#   cmux-status.sh refresh-all
#
# Claude Code and Codex call this from their hooks. Codex has no status line
# command, so for Codex this script reads the context reading from the
# session's own transcript and the ticket from the shared cache itself.
#
# cmux tracks every agent session itself (its wrappers and `cmux hooks setup`
# inject the hooks): the sidebar reads `w.agents` for working / needs_input / idle /
# ended, when the state began, and the subagents under it.
# What cmux does not know is WHY a session needs you: it labels a finished
# turn and a blocked permission prompt the same, `needs_input`. That is the
# one thing this script still records, through the one writable field the
# sidebar DSL can read, progress:
#
#   progress.label = "<KIND> <ctx>% [k:PROJ-42] [r7] @<surface>:<K>:<ctx> ..."
#   progress.value = (transition_epoch - EPOCH_BASE) / 1e8
#
# KIND (RUNNING | PERMISSION | QUESTION | DONE) is the most urgent surface's;
# its ctx and ticket ride along. rN is the account's 5-hour rate limit. Each
# @ token is one surface (tab) with its own kind (R/P/Q/D) and ctx, so the
# sidebar can draw a line per tab. Tokens are found by their
# prefix, never by position. Also, all from the top surface:
#   k:PROJ-42      ticket key as its tracker writes it (k:#42 for GitHub)
#   s:I            ticket status: I(n progress) R(eview) D(one) B(locked) O(pen)
#   t:Some_title   ticket title, ASCII, spaces as _
#   c<epoch>       when the prompt cache goes cold (0 = cold now)
#   g<epoch>       oldest uncommitted change in the project's folder (g0 = clean)
#
# `value` carries the moment the kind last CHANGED, so the sidebar's staleness
# timer counts from the question, not from the last heartbeat. The liveness
# plumbing this file used to carry (heartbeats, a stale-run watchdog, the
# recap guard) is gone: liveness is cmux's now.
#
# Cache layout ($ROOT/<workspace-uuid>/):
#   <surface-uuid>       "<kind> <transition-epoch>"
#   <surface-uuid>.ctx   "<percent>"                   written by the statusline
#   <surface-uuid>.tk    "<key> <cat> <title_>"        ditto, the claimed ticket
#   <surface-uuid>.cache "<cold-at epoch>"             ditto, to the minute
#   <surface-uuid>.git   "<oldest-change epoch>|0"     at the end of each turn
# $ROOT/.rate            "<5h used percent>"           account-wide

CMUX="${CMUX_CLAUDE_HOOK_CMUX_BIN:-/Applications/cmux.app/Contents/Resources/bin/cmux}"
[ -x "$CMUX" ] || CMUX="$(command -v cmux)" || exit 0

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$HOME/.cache/cmux-sidebar"
EPOCH_BASE=1780000000   # ~Jun 2026; see the encoding note in push_ws
SETTLE_SECS=3           # quiet period after which a workspace is re-pushed from cache

now() { date +%s; }
kind_of() { cut -d' ' -f1 "$1" 2>/dev/null; }
stamp_of() { cut -d' ' -f2 "$1" 2>/dev/null; }

# Write a kind, preserving the transition timestamp when it is unchanged.
write_kind() {
    local file="$1" new="$2" prev ts
    prev="$(kind_of "$file")"
    if [ "$prev" = "$new" ]; then
        ts="$(stamp_of "$file")"
        [ -n "$ts" ] || ts="$(now)"
    else
        ts="$(now)"
    fi
    printf '%s %s' "$new" "$ts" > "$file"
}

# When the oldest uncommitted change under the session's folder was made, or
# 0 when it is clean. Scoped to the folder, not the repo: several projects can
# live inside one shared repo, where cmux's own dirty flag is true whenever
# anything anywhere in the workspace is uncommitted. Empty outside git.
git_age() {
    local top oldest=0 m
    top="$(git rev-parse --show-toplevel 2>/dev/null)" || return
    while IFS= read -r p; do
        p="${p#\"}"; p="${p%\"}"
        m="$(stat -f %m "$top/$p" 2>/dev/null)" || continue
        if [ "$oldest" = 0 ] || [ "$m" -lt "$oldest" ]; then oldest="$m"; fi
    done < <(git status --porcelain -- . 2>/dev/null | head -200 | cut -c4- | sed 's/.* -> //')
    printf '%s' "$oldest"
}

# Rank for aggregating several surfaces in one workspace: the most urgent wins.
rank() {
    case "$1" in
        permission) echo 4 ;;
        question)   echo 3 ;;
        running)    echo 2 ;;
        done)       echo 1 ;;
        *)          echo 0 ;;
    esac
}

# Aggregate one workspace and push it to cmux. $1 = workspace uuid.
push_ws() {
    local ws="$1" dir="$ROOT/$1" best="" bestrank=0 ts="" ctx="" tk="" top="" f k r c label value tabs="" rate
    local key st title cache git
    [ -d "$dir" ] || return

    for f in "$dir"/*; do
        [ -e "$f" ] || continue
        case "${f##*/}" in *.*) continue ;; esac   # .ctx/.tk/... (the path has dots)
        k="$(kind_of "$f")"; r="$(rank "$k")"
        [ "$r" -gt 0 ] || continue
        c="$(cat "$f.ctx" 2>/dev/null)"
        tabs="$tabs @$(basename "$f"):$(printf '%s' "$k" | cut -c1 | tr '[:lower:]' '[:upper:]'):$c:$(stamp_of "$f")"
        if [ "$r" -gt "$bestrank" ]; then
            best="$k"; bestrank="$r"; ts="$(stamp_of "$f")"; ctx="$c"; top="$f"
        fi
    done

    if [ -z "$best" ]; then
        "$CMUX" clear-progress --workspace "$ws" 2>/dev/null
        return
    fi

    label="$(printf '%s' "$best" | tr '[:lower:]' '[:upper:]')"
    [ -n "$ts" ] || ts="$(now)"

    # value = (transition_epoch - EPOCH_BASE) / 1e8: the sidebar recovers it with
    # plain arithmetic, because the interpreted DSL's string->int support is
    # not something to rely on. EPOCH_BASE keeps the fraction precise to
    # ~0.01s; good until roughly 2029.
    value="$(awk -v t="$ts" -v b="$EPOCH_BASE" 'BEGIN{v=(t-b)/100000000; if(v>1)v=1; if(v<0)v=0; printf "%.10f", v}')"
    [ -n "$ctx" ] && label="$label $ctx%"
    # Ticket, if the session has one: "k:PROJ-42", "k:#42".
    key=""; st=""; title=""
    [ -f "$top.tk" ] && read -r key st title < "$top.tk"
    [ -n "$key" ] && label="$label k:$key"
    [ -n "$st" ] && label="$label s:$st"
    [ -n "$title" ] && label="$label t:$title"
    rate="$(cat "$ROOT/.rate" 2>/dev/null)"
    [ -n "$rate" ] && label="$label r$rate"
    cache="$(cat "$top.cache" 2>/dev/null)"
    [ -n "$cache" ] && label="$label c$cache"
    git="$(cat "$top.git" 2>/dev/null)"
    [ -n "$git" ] && label="$label g$git"
    label="$label$tabs"

    # Separator must be a plain ASCII space: cmux drops the prefix when the
    # label contains multi-byte characters.
    "$CMUX" set-progress "$value" --label "$label" --workspace "$ws" 2>/dev/null
}

# Pushes are async and non-atomic, so a late `running` push can land after a
# newer `done`. Once a workspace goes quiet, re-push from the settled cache.
reconcile_ws() {
    local ws="$1"
    local mark="$ROOT/$ws/.reconcile"
    local guard="$ROOT/$ws/.reconcile.lock" mt n
    : > "$mark"
    mkdir "$guard" 2>/dev/null || return
    ( trap '' HUP
      while :; do
          sleep "$SETTLE_SECS"
          mt="$(stat -f %m "$mark" 2>/dev/null || echo 0)"; n="$(now)"
          [ $((n - mt)) -ge "$SETTLE_SECS" ] && break
      done
      push_ws "$ws"
      rmdir "$guard" 2>/dev/null
    ) >/dev/null 2>&1 &
}

# refresh-all: re-push every tracked workspace from cache. Needed after the
# label encoding changes, and handy when a display goes out of sync.
if [ "$1" = "refresh-all" ]; then
    for wsdir in "$ROOT"/*/; do
        [ -d "$wsdir" ] || continue
        push_ws "$(basename "$wsdir")"
    done
    exit 0
fi

[ -n "$CMUX_WORKSPACE_ID" ] || exit 0
WS="$CMUX_WORKSPACE_ID"
SF="${CMUX_SURFACE_ID:-${CMUX_PANEL_ID:-$WS}}"
DIR="$ROOT/$WS"
mkdir -p "$DIR"
FILE="$DIR/$SF"

# Event log: the only way to tell "the hook never fired" from "the hook fired
# and the logic was wrong". Ring-buffered.
LOG="$ROOT/events.log"
if [ "$1" != "ctx" ]; then   # ctx fires on every statusline render: too noisy
    printf '%s %-10s ws=%s sf=%s\n' "$(date '+%H:%M:%S')" "$1" "${WS:0:8}" "${SF:0:8}" >> "$LOG" 2>/dev/null
    if [ "$(wc -l < "$LOG" 2>/dev/null || echo 0)" -gt 400 ]; then
        tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG" 2>/dev/null
    fi
fi

# Write the ticket file; returns 0 when it changed. $1 key, $2 cat, $3 title.
write_tk() {
    local tk="" t
    if [ -n "$1" ]; then
        # ASCII only (a multi-byte label loses its prefix in cmux), spaces
        # as _, so the title stays one token.
        t="$(printf '%s' "$3" | iconv -f UTF-8 -t ASCII//TRANSLIT 2>/dev/null \
             | tr -c 'A-Za-z0-9.,:()/+#-' '_' | tr -s '_' | cut -c1-60 | sed 's/^_//; s/_$//')"
        tk="$1 ${2:-O} $t"
    fi
    [ "$(cat "$FILE.tk" 2>/dev/null)" = "$tk" ] && return 1
    if [ -n "$tk" ]; then printf '%s' "$tk" > "$FILE.tk"; else rm -f "$FILE.tk"; fi
    return 0
}

# Codex: context % from the last token_count event in the session transcript,
# computed the way Codex's own gauge does (a 12k-token baseline off both), and
# the ticket from the shared cache. $1 = the hook payload.
codex_extras() {
    local payload="$1" tp sid cwd pct
    IFS=$'\t' read -r tp sid cwd < <(printf '%s' "$payload" \
        | jq -r '[.transcript_path // "", .session_id // "", .cwd // ""] | @tsv' 2>/dev/null)
    if [ -n "$tp" ] && [ -f "$tp" ]; then
        pct="$(tail -n 300 "$tp" 2>/dev/null | grep '"token_count"' | tail -n 1 | jq -r '
            .payload.info as $i | if $i == null then empty else
            (($i.last_token_usage.total_tokens // 0) - 12000) as $u
            | (($i.model_context_window // 0) - 12000) as $w
            | if $w <= 0 then empty elif $u <= 0 then 0 else ($u * 100 / $w | floor | if . > 100 then 100 else . end) end end' 2>/dev/null)"
        [ -n "$pct" ] && printf '%s' "$pct" > "$FILE.ctx"
    fi
    if [ -f "$HERE/lib-ticket.sh" ]; then
        . "$HERE/lib-ticket.sh"
        ticket_lookup "$sid" "${cwd:-$PWD}"
        write_tk "$t_display" "$t_cat" "$t_summary"
    fi
    return 0
}

EVENT="$1"
AGENT="$2"
PAYLOAD=""
if [ "$AGENT" = "codex" ]; then
    case "$EVENT" in
        done|question|permission) PAYLOAD="$(cat)" ;;
        running) [ "$(kind_of "$FILE")" = "running" ] || PAYLOAD="$(cat)" ;;
    esac
fi
if [ "$EVENT" = "notify" ]; then
    # A Notification hook: the payload's notification_type says what kind of
    # attention is wanted. idle_prompt arrives ~60s after a turn ends and is
    # already covered by Stop; the rest are not ours to show.
    t="$(jq -r '.notification_type // ""' 2>/dev/null)"
    case "$t" in
        permission_prompt)                                   EVENT=permission ;;
        elicitation_dialog|elicitation_url_dialog|agent_needs_input) EVENT=question ;;
        *) exit 0 ;;
    esac
    printf '%s   -> %s (%s)\n' "$(date '+%H:%M:%S')" "$EVENT" "$t" >> "$LOG" 2>/dev/null
fi

case "$EVENT" in
    ctx)
        # From the statusline on every render: only pushes when something the
        # sidebar shows changed (whole percent, ticket, rate limit, the cache
        # expiry to the minute), so it never floods cmux's main thread.
        pct="$2"; key="$3"; rate="$4"; cexp="$5"; cat="$6"; title="$7"
        [ -n "$pct" ] || exit 0
        changed=0
        [ "$(cat "$FILE.ctx" 2>/dev/null)" = "$pct" ] || { printf '%s' "$pct" > "$FILE.ctx"; changed=1; }
        write_tk "$key" "$cat" "$title" && changed=1
        if [ -n "$cexp" ]; then
            cexp=$(( cexp / 60 * 60 ))
            [ "$(cat "$FILE.cache" 2>/dev/null)" = "$cexp" ] || { printf '%s' "$cexp" > "$FILE.cache"; changed=1; }
        fi
        if [ -n "$rate" ] && [ "$(cat "$ROOT/.rate" 2>/dev/null)" != "$rate" ]; then
            printf '%s' "$rate" > "$ROOT/.rate"; changed=1
        fi
        [ "$changed" = 1 ] || exit 0
        [ -e "$FILE" ] || exit 0          # no kind yet: nothing to decorate
        push_ws "$WS"
        exit 0 ;;

    running)
        # PostToolUse fires after every tool call; the common case is that we
        # are already running, and then there is nothing to do.
        [ "$(kind_of "$FILE")" = "running" ] && exit 0
        write_kind "$FILE" running
        [ -n "$PAYLOAD" ] && codex_extras "$PAYLOAD" ;;

    permission|question)
        write_kind "$FILE" "$EVENT"
        [ -n "$PAYLOAD" ] && codex_extras "$PAYLOAD" ;;

    done)
        write_kind "$FILE" done
        git_age > "$FILE.git"
        [ -n "$PAYLOAD" ] && codex_extras "$PAYLOAD" ;;

    clear)
        rm -f "$FILE" "$FILE".* ;;

    *) exit 0 ;;
esac

# Prune surfaces that no longer exist. `cmux tree` is heavy, so only on the
# low-frequency transitions.
case "$EVENT" in
    done|clear)
        LIVE="$("$CMUX" tree --id-format both 2>/dev/null \
                | grep -oiE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}')"
        if [ -n "$LIVE" ]; then
            for f in "$DIR"/*; do
                [ -e "$f" ] || continue
                b="$(basename "$f")"; b="${b%%.*}"
                case "$LIVE" in *"$b"*) : ;; *) rm -f "$f" ;; esac
            done
            # Once a day, drop whole folders for workspaces that are gone.
            sweep="$ROOT/.last-sweep"
            if [ $(( $(now) - $(cat "$sweep" 2>/dev/null || echo 0) )) -gt 86400 ]; then
                for d in "$ROOT"/*/; do
                    b="$(basename "$d")"
                    case "$LIVE" in *"$b"*) : ;; *) rm -rf "$d" ;; esac
                done
                now > "$sweep"
            fi
        fi ;;
esac

push_ws "$WS"
reconcile_ws "$WS"
exit 0
