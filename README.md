# cmux projects sidebar

A custom [cmux](https://cmux.com) sidebar for people who run coding agents
(Claude Code, Codex, Gemini CLI, OpenCode and the rest) in several projects at
once. It replaces the tab tree with **one row per workspace**, showing what
each agent session is doing, how long it has been in that state, how much of
its context window is gone, and which ticket it is working on.

The useful question with five agents running is "which one needs me, and how
long has it been waiting?" This answers it at a glance.

```
⠹ my-app                        2m14s  RUNNING
  fixing the checkout webhook handler
  ▓▓▓▓░░ 42%   ⎇ fix/webhook-retry ●   :3000
```

It also ships a one-line Claude Code status line and nicer rows for the
subagent panel, and can show each session's ticket from Jira, Linear, GitHub
Issues, Plane or Beads.

## Install

**Let your agent do it.** Open Claude Code in a cmux terminal and paste:

> Install the cmux projects sidebar from https://github.com/chromenabobs/cmux-projects-sidebar
> by following its INSTALL.md.

Or by hand:

```bash
git clone https://github.com/chromenabobs/cmux-projects-sidebar.git ~/.local/share/cmux-projects-sidebar
cd ~/.local/share/cmux-projects-sidebar
./install.sh                     # or ./install.sh --keep-statusline
cmux sidebar select projects
```

Clone it anywhere you like, but somewhere permanent: `install.sh` points cmux
and Claude Code at the folder it runs from. Moved it? Run `./install.sh` again.

**Requirements:** macOS, cmux 0.65 or newer, `jq`, `python3`, `git`, and at
least one coding agent.

[INSTALL.md](INSTALL.md) has the full steps, what changes on your machine, and
how to check it worked. `./uninstall.sh` removes exactly what was added.

## The row

| Element | Meaning |
|---|---|
| spinner / glyph | the session's state, from cmux plus this project's hooks |
| timer | time since the state last **changed** |
| state pill | `RUNNING` / `PERMISSION` / `QUESTION` / `NEEDS YOU` / `DONE` |
| `+2 agents` | subagents still running under the session |
| second line | the last thing you asked (cmux's `latestPrompt`) |
| context meter | how full the session's context window is (from the status line) |
| branch + dot | git branch; the dot means uncommitted changes |
| `:port` | a port the workspace is listening on |
| tab lines | one per tab with a live agent, when a workspace has two or more; click to jump |
| `5h 9%` (header) | your account's 5-hour rate limit |
| `warm 12m` / `cold` | prompt cache on a finished session: reply while warm and the context is not rebuilt |
| `compacts soon` | context past 80% |
| git line | only when there is something to say: a non-main branch, uncommitted work and how old it is (amber after a day, red after three), a PR |
| agent name | `Codex`, `Gemini`, ... on rows not running Claude Code |
| `resume` | on an idle row whose session cmux remembers: types that agent's own resume command into the tab |
| ticket | optional: the issue the session is working on, coloured by status ([TRACKERS.md](TRACKERS.md)) |

**Sections.** *Needs you* comes first, whatever the manual order. *Active* is
every other live project, in your drag order. *Idle* folds the rest into one
slim line each.

**Colour is the staleness signal.** A project blocked on you shifts amber →
orange → red as it waits (and blinks slowly past two minutes); a finished one
fades green → amber → grey as it goes cold.

## How it works

**Liveness is cmux's.** Since 0.65, cmux wraps `claude`, `codex` and other
agents in its terminals (or hooks them with `cmux hooks setup`) and tracks
every session itself: `w.agents[]` in the sidebar DSL
carries `working` / `needs_input` / `idle` / `ended`, when that state began,
and the subagents.

**Why it stopped is ours.** cmux reports a finished turn and a blocked
permission prompt the same way, `needs_input`. Claude Code's and Codex's hooks
can tell them apart (`PermissionRequest`, a question tool, `Stop`), so
`bin/cmux-status.sh` records the reason and pushes it through the one writable
per-workspace field the sidebar can read, `progress`:

```
progress.label = "PERMISSION 42% ..."      # kind, context %, more tokens
progress.value = (transition_epoch - 1780000000) / 1e8
```

`value` is the moment the kind last changed, so the timer counts from the
question, not from the last tool call. The status line also receives the
context percentage on every render, so `bin/cmux-statusline.sh` records it for
the sidebar as a fire-and-forget side effect.

## Status line (optional)

```
▰▰▰▱▱▱▱▱▱▱ 28% of 1M  ·  cache 41m  ·  5h 12% ↺ 2:10pm
```

Context used, minutes until the prompt cache goes cold, and the 5-hour rate
limit with its reset time. The installer swaps it in and backs up your old
one. Run `./install.sh --keep-statusline` to keep yours; the sidebar then has
no context meter.

## Subagent panel rows

```
Explore  2m14s   12k 6%   ▂▃▅▇  find every caller of write_state
Review   48s     31k      ▁▁▂▂  @reviewer  check the retry loop in sync
Agent    done    8k             summarise the three READMEs
```

Agent type coloured by family, elapsed time, tokens, a token-trend spark (a flat
line on a running agent means it has stopped producing), then the task.

## Which agents

cmux itself tracks every agent it integrates with, so every row gets its
running / needs-you / done state, timer and resume button from cmux. This
project adds the detail cmux cannot see, per agent:

| Agent | Row state | Why it stopped (permission / question / done) | Context % | Ticket |
|---|---|---|---|---|
| Claude Code | yes | yes | yes, from the status line | yes |
| Codex CLI (0.124+) | yes | yes | yes, from its session file | yes |
| Gemini CLI, OpenCode, Amp, Cursor CLI, Copilot CLI, Factory, Kiro, Grok, Pi... | yes, after `cmux hooks setup` | cmux's own "needs input" | no | from the branch name |

Claude Code works out of the box in a cmux terminal. For everything else, run
`cmux hooks setup` once; it installs cmux's integration for every supported
agent on your PATH. `install.sh` then adds this project's hooks to Codex when
`~/.codex` exists. Codex asks you to approve new hooks once: start `codex` and
run `/hooks`.

## Tickets (optional)

Turn on by creating `~/.config/cmux-projects-sidebar/tickets.json`. Built in:
**Jira, Linear, GitHub Issues, Plane, Beads**, and any other tracker through
a command of your own. A session claims the issue it moves to in progress;
otherwise a ticket in the branch name is used. Setup for each tool is in
[TRACKERS.md](TRACKERS.md).

## Files

| path | purpose |
|---|---|
| `sidebars/projects.swift` | the sidebar |
| `sidebars/probe.swift` | diagnostic: dumps every field the sidebar DSL can see |
| `bin/cmux-status.sh` | hook (Claude Code, Codex): records why a session stopped, pushes it to cmux |
| `bin/cmux-statusline.sh` | the Claude Code status line; records context % for the sidebar |
| `bin/subagent-statusline.sh` | the Claude Code subagent panel rows |
| `bin/ticket.py` | optional ticket tracking: Jira, Linear, GitHub, Plane, Beads, custom |
| `bin/lib-ticket.sh` | reads the ticket cache for the status line and the Codex hooks |
| `install.sh` / `uninstall.sh` | backup, symlink, idempotent settings merge |

## Debugging

```bash
cmux sidebar validate projects              # syntax
cmux sidebar open probe                     # every field the DSL can see
tail -20 ~/.cache/cmux-sidebar/events.log   # did the hooks fire?
find ~/.cache/cmux-sidebar -type f | while read f; do echo "$f => $(cat "$f")"; done
```

Unsupported sidebar DSL syntax is **skipped silently**, so a blank element
usually means an unsupported construct, not missing data. Check the
[authoring guide](https://cmux.com/docs/custom-sidebars).

## Known limits

- `latestPrompt` only fills in for prompts sent through cmux's own text box.
- An agent started outside a cmux terminal has no `w.agents` entry; the
  sidebar then relies on this project's hooks alone, with no subagent count.
- Codex's context % updates when a prompt is sent and when a turn ends, not
  continuously.
- The sidebar re-evaluates about once a second, so timers tick at 1s.
- The timestamp encoding is good until about 2029.

## Credits

The hooks → cache → `progress.label` → sidebar shape, and the settle reconciler
in `cmux-status.sh`, come from
[qucooln/cmux-conductor-sidebar](https://github.com/qucooln/cmux-conductor-sidebar)
(MIT).

MIT licensed. See [LICENSE](LICENSE).
