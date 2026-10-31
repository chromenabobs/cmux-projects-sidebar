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
#   ticket    optional (see TRACKERS.md): the issue this session moved to in
#             progress in Jira, Linear, GitHub, Plane, Beads or your own
#             tracker, or one named in the branch, with its status. Read from
#             a cache bin/ticket.py refreshes in the background, so this never
#             waits on the network. The key is a link (OSC 8).
#
# Claude Code re-runs this on every event and on refreshInterval, so it stays
# cheap: three jq calls, one git call, no network. Recording for the sidebar is a
# detached side effect, as before.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib-ticket.sh"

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
ticket_lookup "$sid" "$cwd"
if [ -n "$t_key" ]; then
  case "$t_cat" in
    I) sc=$CYAN ;; R) sc=$MAGENTA ;; D) sc=$GREEN ;; B) sc=$RED ;; *) sc=$DIM ;;
  esac
  # OSC 8: the key opens the ticket (Cmd+click) once its URL is known.
  if [ -n "$t_url" ]; then
    ticket=$'\033]8;;'"$t_url"$'\a'"${BOLD}${t_display}${R}"$'\033]8;;\a'
  else
    ticket="${BOLD}${t_display}${R}"
  fi
  [ -n "$t_status" ] && ticket+=" ${sc}${t_status}${R}"
  line1+="${SEP}${ticket}"
fi

# Record for the sidebar: context, ticket, 5h rate limit.
# Detached and silent: never block or break the render.
if [ -n "$u" ] && [ -n "$CMUX_WORKSPACE_ID" ] && [ -x "$HERE/cmux-status.sh" ]; then
  rate=""; [ "$fh_used" != "-" ] && rate=$(int "$fh_used")
  cexp=""
  if [ "$warm" = "true" ] && [ "$expires" != "-" ]; then cexp=$(int "$expires")
  elif [ "$observed" = "true" ]; then cexp=0; fi
  ( "$HERE/cmux-status.sh" ctx "$u" "$t_display" "$rate" "$cexp" "$t_cat" "$t_summary" >/dev/null 2>&1 & ) >/dev/null 2>&1
fi

printf '%s' "$line1"
