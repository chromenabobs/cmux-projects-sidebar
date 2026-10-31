# CLAUDE.md — cmux projects sidebar

A custom cmux sidebar plus Claude Code and Codex hooks, status lines, and
optional ticket tracking across Jira, Linear, GitHub, Plane and Beads. `README.md` has
the design; `INSTALL.md` is the install procedure (follow it when asked to
install this).

## Editing the sidebar

After `install.sh`, `sidebars/*.swift` are symlinked into
`~/.config/cmux/sidebars/`, so saving a file hot-reloads it in cmux.

```bash
cmux sidebar validate projects     # after every edit
cmux sidebar open projects         # preview in a pane while iterating
```

The DSL is a runtime-interpreted **subset** of SwiftUI
(https://cmux.com/docs/custom-sidebars):

- **Unsupported syntax is skipped silently.** `validate` passing does not mean
  it renders. A blank or missing element is the usual symptom.
- No `@State`, no `switch`, no custom structs, no gradients, no `TextField` /
  `Toggle` / `Picker`. Buttons and `.onTapGesture` running `cmux(...)` work.
- Write colours as literals at the use site: helper functions do not see
  top-level `let` constants, and a modifier given an unresolved value is
  skipped along with its view.

To see what the sidebar can read, open `sidebars/probe.swift`
(`cmux sidebar open probe`). `cmux rpc extension.sidebar.snapshot '{}'` is
narrower than the DSL context: it omits `progress` and `w.agents`.

## Status pipeline

```
cmux's own hooks  → w.agents[].status / sinceEpoch / children     (liveness)
Claude / Codex    → bin/cmux-status.sh → ~/.cache/cmux-sidebar/<ws>/<surface>
                  → cmux set-progress <epoch-encoded> --label "KIND <pct>% ..."
                  → sidebars/projects.swift combines the two
```

Our hooks record only the kind (RUNNING / PERMISSION / QUESTION / DONE),
because cmux reports a finished turn and a blocked permission prompt both as
`needs_input`. `progress.value` is the time the kind last changed; `write_kind`
keeps it when the kind is unchanged, so the timer means something. The settle
reconciler stays because async pushes land out of order.

Codex has no status line command, so `cmux-status.sh <event> codex` reads the
hook payload on stdin, takes context % from the last `token_count` event in
`transcript_path`, and the ticket through `bin/lib-ticket.sh`.

## Tickets

`bin/ticket.py` holds one class per tracker (`keys`, `owns`, `from_branch`,
`fetch`). A claim is never parsed from a tracker's command syntax: the hook
spots a write-looking command or MCP call that names a key, then `resolve`
reads the issue back and claims on in-progress, releases on done. Adding a
tracker is one class plus a section in `TRACKERS.md`. Secrets come from the
environment or the Keychain (`cmux-projects-sidebar` / <tracker>), never a file.

## Settings

`install.sh` owns the hook, `statusLine` and `subagentStatusLine` entries in
`~/.claude/settings.json`, and our entries in `~/.codex/hooks.json`, and
merges them idempotently. Change `install.sh` and
re-run it; never hand-edit the merged result. `uninstall.sh` must remove
whatever `install.sh` adds.

The status line must stay cheap (two jq calls, one git call, no network): Claude
Code re-runs it on every event and every 30s. Recording for the sidebar is a
detached side effect that must never block or break the render.

## Gotchas

- The progress label must be plain ASCII. cmux drops the prefix when the label
  contains multi-byte characters.
- `PostToolUse` fires on every tool call. Its common case must exit before
  touching cmux, or it floods cmux's main thread.
- Hooks are read per event, so changes apply to running sessions on their next
  turn. A status line change needs a session restart.
- Keep everything path-agnostic: scripts find their own folder, never assume
  where the clone lives.
