#!/bin/bash
# Claude Code statusline: one line of gauges under every
# session, and the context reading for the cmux "projects" sidebar.
#
#   ▰▰▰▱▱▱▱▱▱▱ 28% of 1M  ·  cache 41m  ·  5h 12% ↺ 2:10pm  ·  PROJ-42 In Progress
#
# One line by design: below the prompt is for glancing.
#
#   context   used, coloured, with a warning from 80% (automatic compaction
#             is close); "of 1M" when the window is the extended one
#   cache     minutes until the prompt cache goes cold. A pause past that point
#             costs a full rebuild of the context on the next message
#   5h        account-wide rate limit and when it resets; 7d only once it is high
#   ticket    optional (needs Jira configured, see README): the one this
#             session last moved to In Progress
#             (bin/claude-ticket.py, a PostToolUse hook), or a key in the branch
#             name, with its status. The title still goes to the cmux sidebar.
#             Status comes from a cache the same script refreshes in the
#             background, so this never waits on Jira. The key is a link (OSC 8).
#
# Claude Code re-runs this on every event and on refreshInterval, so it stays
# cheap: two jq calls, one git call, no network. Recording for the sidebar is a
# detached side effect, as before.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CACHE="$HOME/.cache/claude-statusline"
JIRA_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/cmux-projects-sidebar/jira.json"
REFRESH_AFTER=300

input=$(cat)

IFS=$'\t' read -r used size warm observed expires fh_used fh_reset sd_used sid cwd < <(
  printf '%s' "$input" | jq -r '[
      (.context_window.used_percentage // ""),
      (.context_window.context_window_size // ""),
      (.prompt_cache.warm // ""),
      (.prompt_cache.caching_observed // ""),
      (.prompt_cache.expires_at // ""),
      (.rate_limits.five_hour.used_percentage // ""),
      (.rate_limits.five_hour.resets_at // ""),
      (.rate_limits.seven_day.used_percentage // ""),
      (.session_id // ""),
      (.workspace.current_dir // .cwd // "")
    ] | map(tostring | if . == "" then "-" else . end) | @tsv' 2>/dev/null)

R=$'\033[0m'; DIM=$'\033[2m'; BOLD=$'\033[1m'
GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RED=$'\033[31m'; CYAN=$'\033[36m'; MAGENTA=$'\033[35m'
SEP="${DIM}  ·  ${R}"
now=$(date +%s)
int() { printf "%.0f" "$1" 2>/dev/null || echo 0; }

# ---------------------------------------------------------------- line 1
parts=(); u=""
if [ -n "$used" ] && [ "$used" != "-" ]; then
  u=$(int "$used")
  if [ "$u" -lt 50 ]; then c=$GREEN; elif [ "$u" -lt 75 ]; then c=$YELLOW; else c=$RED; fi
  filled=$(( (u + 5) / 10 )); [ "$filled" -gt 10 ] && filled=10
  bar=""
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if [ "$i" -le "$filled" ]; then bar+="▰"; else bar+="▱"; fi
  done
  of=""
  [ "$size" = "1000000" ] && of=" of 1M"
  ctx="${c}${bar} ${u}%${R}${DIM}${of}${R}"
  [ "$u" -ge 80 ] && ctx+=" ${RED}${BOLD}compacts soon${R}"
  parts+=("$ctx")
else
  parts+=("${DIM}context n/a${R}")
fi

if [ "$warm" = "true" ] && [ "$expires" != "-" ]; then
  mins=$(( ( $(int "$expires") - now ) / 60 ))
  if [ "$mins" -le 0 ]; then
    parts+=("${YELLOW}cache cold${R}")
  else
    if [ "$mins" -le 3 ]; then c=$RED; elif [ "$mins" -le 10 ]; then c=$YELLOW; else c=$DIM; fi
    parts+=("${c}cache ${mins}m${R}")
  fi
elif [ "$warm" = "false" ] && [ "$observed" = "true" ]; then
  parts+=("${YELLOW}cache cold${R}")
fi

if [ "$fh_used" != "-" ] && [ -n "$fh_used" ]; then
  f=$(int "$fh_used")
  if [ "$f" -ge 90 ]; then c=$RED; elif [ "$f" -ge 70 ]; then c=$YELLOW; else c=$DIM; fi
  rl="${c}5h ${f}%"
  if [ "$fh_reset" != "-" ]; then
    rl+=" ↺ $(date -r "$(int "$fh_reset")" '+%-I:%M%p' | tr 'APM' 'apm')"
  fi
  rl+="${R}"
  if [ "$sd_used" != "-" ] && [ "$(int "$sd_used")" -ge 75 ]; then
    rl+=" ${YELLOW}7d $(int "$sd_used")%${R}"
  fi
  parts+=("$rl")
fi

line1=""
for p in "${parts[@]}"; do
  [ -n "$line1" ] && line1+="$SEP"
  line1+="$p"
done

# ---------------------------------------------------------------- ticket
key=""
if [ "$sid" != "-" ] && [ -f "$CACHE/sessions/$sid" ]; then
  key=$(head -1 "$CACHE/sessions/$sid" | tr -d '[:space:]')
fi
# Fall back to a ticket key at the start of the branch name (proj-42-fix-x),
# only when Jira is configured: otherwise "release-2" would read as a ticket.
if [ -z "$key" ] && [ -f "$JIRA_CONFIG" ] && [ "$cwd" != "-" ] && [ -d "$cwd" ]; then
  branch=$(git -C "$cwd" symbolic-ref --short -q HEAD 2>/dev/null)
  if [[ "$branch" =~ ^([A-Za-z][A-Za-z0-9]+)-([0-9]+) ]]; then
    key="$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:lower:]' '[:upper:]')-${BASH_REMATCH[2]}"
  fi
fi

ticket=""
if [[ "$key" =~ ^[A-Z][A-Z0-9]+-[0-9]+$ ]]; then
  json="$CACHE/tickets/$key.json"
  summary=""; status=""; url=""; fetched=0
  if [ -f "$json" ]; then
    IFS=$'\t' read -r summary status url fetched < <(
      jq -r '[.summary, .status, .url, (.fetched|tostring)] | map(if . == "" or . == null then "-" else . end) | @tsv' "$json" 2>/dev/null)
    [ "$summary" = "-" ] && summary=""; [ "$status" = "-" ] && status=""; [ "$url" = "-" ] && url=""
  fi
  if [ $(( now - ${fetched:-0} )) -gt $REFRESH_AFTER ] && [ -x "$HERE/claude-ticket.py" ]; then
    ( "$HERE/claude-ticket.py" refresh "$key" >/dev/null 2>&1 & ) >/dev/null 2>&1
  fi
  case "$status" in
    "In Progress") sc=$CYAN ;;
    "In Review")   sc=$MAGENTA ;;
    Done)          sc=$GREEN ;;
    Blocked*)      sc=$RED ;;
    *)             sc=$DIM ;;
  esac
  # OSC 8: the key opens the ticket (Cmd+click) once its URL is known.
  if [ -n "$url" ]; then
    ticket=$'\033]8;;'"$url"$'\a'"${BOLD}${key}${R}"$'\033]8;;\a'
  else
    ticket="${BOLD}${key}${R}"
  fi
  [ -n "$status" ] && ticket+=" ${sc}${status}${R}"
  line1+="${SEP}${ticket}"
fi

# Record for the sidebar: context, ticket, 5h rate limit.
# Detached and silent: never block or break the render.
if [ -n "$u" ] && [ -n "$CMUX_WORKSPACE_ID" ] && [ -x "$HERE/cmux-status.sh" ]; then
  rate=""; [ "$fh_used" != "-" ] && rate=$(int "$fh_used")
  cexp=""
  if [ "$warm" = "true" ] && [ "$expires" != "-" ]; then cexp=$(int "$expires")
  elif [ "$observed" = "true" ]; then cexp=0; fi
  ( "$HERE/cmux-status.sh" ctx "$u" "$key" "$rate" "$cexp" "${status:-}" "${summary:-}" >/dev/null 2>&1 & ) >/dev/null 2>&1
fi

printf '%s' "$line1"
