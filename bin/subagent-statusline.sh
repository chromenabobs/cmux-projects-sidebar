#!/bin/bash
# Subagent rows in the agent panel.
#
# Claude Code's default row is "name · description · token count", which makes
# a reviewer run and an Explore run look the same. This replaces the body of
# every row with:
#
#   Explore  2m14s   12k 6%   ▂▃▅▇  find every caller of write_state
#   Review   48s     31k      ▁▁▂▂  @reviewer  check the retry loop in sync
#   Agent    done    8k             summarise the three READMEs
#
#   type     what the agent was spawned as, coloured by family so the eye can
#            sort rows without reading: Explore cyan, Plan magenta, Review
#            amber, Fork and general-purpose ("Agent") blue, anything else its
#            own name in white. The column is as wide as the longest name shown
#   elapsed  since startTime while it runs; done / failed / killed after
#   tokens   running total, and the share of its context window when known
#   spark    the last token readings as a four-bar trend: a flat line on a
#            running agent is one that has stopped producing
#   text     @name when it has one, then the progress label (or description),
#            cut to the row width Claude Code reports in `columns`
#
# Under 60 columns the spark goes; under 48 the tokens go too.
#
# Input: one JSON object on stdin with `columns` and `tasks[]` (see
# https://code.claude.com/docs/en/statusline#subagent-status-lines).
# Output: one JSON line per task, {"id", "content"}. Runs on every refresh tick
# for all rows at once, so it is one jq call and nothing else (~10ms).

input=$(cat)
[ -n "$input" ] || exit 0

printf '%s' "$input" | jq -r -c --argjson now "$(date +%s)" '
  def esc: "\u001b[" + . + "m";
  def R: "0" | esc;
  def DIM: "2" | esc;
  def BOLD: "1" | esc;
  def pad(n): . + (" " * (n - length) // "");

  # agentType -> [label, ansi colour]
  def family:
    (.agentType // "agent") as $t
    | ($t | ascii_downcase) as $l
    | if   $l == "explore"                           then ["Explore", "36"]
      elif $l == "plan"                              then ["Plan",    "35"]
      elif $l == "fork"                              then ["Fork",    "34"]
      elif ($l | test("review"))                     then ["Review",  "33"]
      elif $l == "general-purpose" or $l == "claude" then ["Agent",   "34"]
      elif ($l | test("guide|setup"))                then [($t | sub("^.*:"; "")), "90"]
      else [($t | sub("^.*:"; "")), "37"] end;

  def two: tostring | if length < 2 then "0" + . else . end;
  def ago:
    if . < 60 then "\(.)s"
    elif . < 600 then "\(. / 60 | floor)m\(. % 60 | two)s"
    elif . < 3600 then "\(. / 60 | floor)m"
    else "\(. / 3600 | floor)h\(. % 3600 / 60 | floor | two)m" end;

  def ktok:
    if . >= 1000000 then "\(. / 100000 | floor / 10)M"
    elif . >= 1000 then "\(. / 1000 | floor)k"
    else "\(.)" end;

  # Four bars of the most recent token deltas, scaled to the biggest of them.
  def spark:
    (.tokenSamples // []) as $s
    | if ($s | length) < 3 then "    "
      else
        [range(1; $s | length) | $s[.] - $s[. - 1]] | .[-4:] as $d
        | ($d | max) as $mx
        | ($d | map(if $mx <= 0 then 0 else (. / $mx * 7 | floor) end)) as $lv
        | ($lv | map("▁▂▃▄▅▆▇█"[. : . + 1]) | join("")) | pad(4)
      end;

  (.columns // 80) as $cols
  | ($cols >= 60) as $showSpark
  | ($cols >= 48) as $showTok
  | ([.tasks[] | family[0] | length] | max // 5 | if . < 5 then 5 elif . > 14 then 14 else . end) as $labW
  | .tasks[]
  | . as $t
  | family as [$label, $colour]
  | ($t.status // "running") as $status
  | (if $status == "running" then
        ((($now - (($t.startTime // ($now * 1000)) / 1000)) | floor | if . < 0 then 0 else . end) | ago)
     elif $status == "completed" then "done"
     else $status end) as $when
  | (if $status == "running" then "" elif $status == "completed" then "32" else "31" end) as $whenColour
  | (($t.tokenCount // 0) | ktok) as $tok
  | (if ($t.contextWindowSize // 0) > 0 and ($t.tokenCount // 0) > 0
       then " \(($t.tokenCount / $t.contextWindowSize * 100) | floor)%" else "" end) as $pct
  | (if $t.name then "@\($t.name)  " else "" end) as $who
  | ($t.label // $t.description // "") as $text
  | ($cols - $labW - 2 - 6 - 2
      - (if $showTok then 8 + 2 else 0 end)
      - (if $showSpark then 4 + 2 else 0 end)
      - ($who | length)) as $room
  | (if $room < 8 then "" elif ($text | length) > $room then ($text[0:$room - 1] + "…") else $text end) as $textCut
  | ("\($colour | esc)\(BOLD)\($label[0:$labW] | pad($labW))\(R)  "
     + (if $whenColour == "" then ($when | pad(6)) else "\($whenColour | esc)\($when | pad(6))\(R)" end)
     + (if $showTok then "  \(DIM)\(($tok + $pct) | pad(8))\(R)" else "" end)
     + (if $showSpark then "  \(DIM)\($t | spark)\(R)" else "" end)
     + (if $who == "" then "" else "  \(BOLD)\($who)\(R)" end)
     + (if $textCut == "" then ""
        elif $who != "" then (if $status == "running" then $textCut else "\(DIM)\($textCut)\(R)" end)
        else "  " + (if $status == "running" then $textCut else "\(DIM)\($textCut)\(R)" end) end)
    ) as $content
  | {id: $t.id, content: $content}
'
