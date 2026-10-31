# Installing the cmux projects sidebar

Written for an AI coding agent (Claude Code, Codex or similar) installing this
on a user's Mac, but a person can follow it just as well. Do the steps in
order and report the result of each check to the user.

## 0. What will change on the machine

Tell the user this before you start:

- The repo is cloned to a folder of their choice (default below).
- `~/.config/cmux/sidebars/` gets two symlinks, `projects.swift` and `probe.swift`.
- **Claude Code** (`~/.claude/settings.json`) gets:
  - seven hooks that run `bin/cmux-status.sh`, and one async `PostToolUse`
    hook for `bin/ticket.py` (it does nothing until a tracker is configured),
  - `statusLine` set to `bin/cmux-statusline.sh`, **replacing their current
    status line** unless they choose `--keep-statusline`,
  - `subagentStatusLine` set to `bin/subagent-statusline.sh`.
- **Codex**, only if `~/.codex` exists (`~/.codex/hooks.json`): six hooks that
  run `bin/cmux-status.sh` and one for `bin/ticket.py`. Skip with `--no-codex`.
- Copies of the old files go to `<clone>/backups/<timestamp>/` first. Their
  other hooks and settings are not touched.
- Runtime state lives in `~/.cache/cmux-sidebar/` and `~/.cache/claude-statusline/`.

If they already have a custom Claude Code status line, ask whether to keep it.
Keeping it means Claude rows show no context meter; everything else works.

## 1. Check prerequisites

```bash
uname -s                 # must be Darwin (cmux is macOS only)
cmux --version           # must be 0.65 or newer
command -v jq python3 git
command -v claude codex gemini opencode amp cursor-agent copilot droid   # which agents they use
```

- No `cmux` on PATH: it may still be at
  `/Applications/cmux.app/Contents/Resources/bin/cmux`; the scripts find it there.
  If cmux is not installed at all, stop and tell the user (https://cmux.com).
- cmux older than 0.65: stop and ask the user to update it. The sidebar relies
  on `w.agents`, which 0.65 added.
- No `jq`: `brew install jq` (ask first if Homebrew is not installed).
- Codex: hooks need codex-cli 0.124 or newer (`codex --version`).

## 2. Clone somewhere permanent

The installer writes absolute paths to wherever the repo sits, so do not use a
temporary directory. Default, unless the user prefers another place:

```bash
git clone https://github.com/chromenabobs/cmux-projects-sidebar.git ~/.local/share/cmux-projects-sidebar
cd ~/.local/share/cmux-projects-sidebar
```

## 3. Run the installer

```bash
./install.sh                     # replaces the Claude Code status line
# or
./install.sh --keep-statusline   # leaves the user's status line alone
```

Add `--no-codex` if the user does not want Codex touched. The installer ends
by running `cmux sidebar validate`; any error there means stop and report it.

## 4. Connect the other agents

Claude Code needs nothing more: cmux's wrapper reports it automatically. For
any other agent the user runs (Codex, Gemini CLI, OpenCode, Amp, Cursor CLI,
Copilot CLI, Factory, Kiro and more), cmux's own integration gives the sidebar
their running / needs-you / done state:

```bash
cmux hooks setup        # installs for every supported agent found on PATH
```

**Codex only:** Codex will not run hooks it has not approved. Tell the user to
start `codex` once and run `/hooks`, then approve the entries that run
`cmux-status.sh` and `ticket.py`. (When cmux launches Codex it may approve
them for that session itself, but the one-time approval makes it reliable.)

## 5. Turn the sidebar on

```bash
cmux sidebar select projects
```

(`cmux sidebar open projects` previews it in a pane instead.)

## 6. Verify

```bash
cmux sidebar validate projects
ls -l ~/.config/cmux/sidebars/projects.swift          # a symlink into the clone
jq '.statusLine, .subagentStatusLine' ~/.claude/settings.json
jq '[.hooks[][].hooks[].command | select(test("cmux-status.sh|ticket.py"))] | length' ~/.claude/settings.json   # 8
jq '[.hooks[][].hooks[].command | select(test("cmux-status.sh|ticket.py"))] | length' ~/.codex/hooks.json      # 7, if Codex
```

Then tell the user what to expect:

- **Hooks apply on the next turn** of every running session. The Claude Code
  status line applies when a session restarts.
- An agent session started in a cmux terminal should appear as a row with
  `RUNNING` while it works and `DONE` when it finishes. After a turn in this
  session, `tail ~/.cache/cmux-sidebar/events.log` should show `running` and
  `done` lines.

If a row stays blank, open `cmux sidebar open probe`: it shows every field the
sidebar can read, which separates "no data" from "the sidebar cannot draw it".

## 7. Optional: tickets

Ask the user which tracker they use: Jira, Linear, GitHub Issues, Plane, Beads,
or something else. Then follow that tool's section of
[TRACKERS.md](TRACKERS.md): it writes
`~/.config/cmux-projects-sidebar/tickets.json` and, where an API key is needed,
stores it in the macOS Keychain. **Never ask the user to paste a key into the
chat**; the `security add-generic-password ... -w` command prompts for it in
their terminal. Confirm with:

```bash
bin/ticket.py check
bin/ticket.py test <a real issue key>
```

## Updating

```bash
cd <clone> && git pull && ./install.sh
```

Re-running `install.sh` is safe: it replaces its own entries and nothing else.
Sidebar changes hot-reload, since the files are symlinked.

## Uninstalling

```bash
cd <clone> && ./uninstall.sh
```

It removes the symlinks, its hooks from Claude Code and Codex, its
`statusLine` and `subagentStatusLine`, and the caches. The tracker config and
Keychain entries stay; remove them by hand if wanted. Restore an old status
line from `<clone>/backups/`, switch cmux back to its default sidebar, then
delete the clone.
