# Installing the cmux projects sidebar

Written for an AI coding agent (Claude Code or similar) installing this on a
user's Mac, but a person can follow it just as well. Do the steps in order and
report the result of each check to the user.

## 0. What will change on the machine

Tell the user this before you start:

- The repo is cloned to a folder of their choice (default below).
- `~/.config/cmux/sidebars/` gets two symlinks, `projects.swift` and `probe.swift`.
- `~/.claude/settings.json` gets:
  - seven Claude Code hooks that run `bin/cmux-status.sh`, plus one async
    `PostToolUse(Bash)` hook for `bin/claude-ticket.py` (a no-op without Jira),
  - `statusLine` set to `bin/cmux-statusline.sh`, **replacing their current
    status line** unless they choose `--keep-statusline`,
  - `subagentStatusLine` set to `bin/subagent-statusline.sh`.
- A copy of the old `settings.json` is saved to `<clone>/backups/<timestamp>/`
  first. Their other hooks and settings are not touched.
- Runtime state lives in `~/.cache/cmux-sidebar/` and `~/.cache/claude-statusline/`.

If they already have a custom status line, ask whether to keep it. Keeping it
means the sidebar shows no context meter; everything else works.

## 1. Check prerequisites

```bash
uname -s                 # must be Darwin (cmux is macOS only)
cmux --version           # must be 0.65 or newer
claude --version
command -v jq python3 git
```

- No `cmux` on PATH: it may still be at
  `/Applications/cmux.app/Contents/Resources/bin/cmux`; the scripts find it there.
  If cmux is not installed at all, stop and tell the user (https://cmux.com).
- cmux older than 0.65: stop and ask the user to update it. The sidebar relies
  on `w.agents`, which 0.65 added.
- No `jq`: `brew install jq` (ask first if Homebrew is not installed).

## 2. Clone somewhere permanent

The installer writes absolute paths to wherever the repo sits, so do not use a
temporary directory. Default, unless the user prefers another place:

```bash
git clone https://github.com/chromenabobs/cmux-projects-sidebar.git ~/.local/share/cmux-projects-sidebar
cd ~/.local/share/cmux-projects-sidebar
```

## 3. Run the installer

```bash
./install.sh                     # replaces the status line
# or
./install.sh --keep-statusline   # leaves the user's status line alone
```

It ends by running `cmux sidebar validate`. Any error there means stop and
report it.

## 4. Turn the sidebar on

```bash
cmux sidebar select projects
```

(`cmux sidebar open projects` previews it in a pane instead.)

## 5. Verify

```bash
cmux sidebar validate projects
ls -l ~/.config/cmux/sidebars/projects.swift          # a symlink into the clone
jq '.statusLine, .subagentStatusLine' ~/.claude/settings.json
jq '[.hooks[][].hooks[].command | select(test("cmux-status.sh|claude-ticket.py"))] | length' ~/.claude/settings.json   # 8
```

Then tell the user what to expect:

- **Hooks apply on the next turn** of every running Claude Code session. The
  status line applies when a session restarts.
- A Claude Code session started in a cmux terminal should appear as a row with
  `RUNNING` while it works and `DONE` when it finishes. After a turn in this
  session, `tail ~/.cache/cmux-sidebar/events.log` should show `running` and
  `done` lines.

If a row stays blank, open `cmux sidebar open probe`: it shows every field the
sidebar can read, which separates "no data" from "the sidebar cannot draw it".

## 6. Optional: Jira tickets

Only if the user tracks work in Jira and has Atlassian's TWG CLI (`twg`)
installed and logged in. Copy the example and fill in their site:

```bash
mkdir -p ~/.config/cmux-projects-sidebar
cp jira.example.json ~/.config/cmux-projects-sidebar/jira.json
# edit "site" to their Atlassian site, e.g. "yourcompany.atlassian.net"
```

A session then shows the ticket it moved to In Progress with `twg`, or a key at
the start of its branch name.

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

It removes the symlinks, its hooks, its `statusLine` and `subagentStatusLine`,
and the status cache. Restore an old status line from `<clone>/backups/` if
wanted, switch cmux back to its default sidebar, then delete the clone.
