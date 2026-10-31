# Showing the ticket each session is working on

Optional. With a tracker configured, the status line and the sidebar show the
issue each agent session is on: its key, title and status, coloured by status,
with a link.

```
#PROJ-42  Upgrade the auth flow           (sidebar, under the row)
▰▰▰▱▱▱▱▱▱▱ 28%  ·  cache 41m  ·  ENG-123 In Progress   (status line)
```

Built in: **Jira, Linear, GitHub Issues, Plane, Beads**. Anything else works
through a command of your own (see the end). You can configure more than one.

## How a session picks its ticket

1. **It changes one.** When an agent runs a command or MCP tool that changes an
   issue (moving it to In Progress, assigning it, `bd update --claim`,
   `gh issue develop`), `bin/ticket.py` reads that issue back from the
   tracker. If it is now in progress, the session has claimed it. Once it
   reaches Done, the session lets it go. Because the issue is read back, this
   works with any CLI or MCP server for the tracker, not just the ones listed
   here.
2. **Otherwise, the branch name.** `PROJ-42-fix-login`, `feature/PROJ-42`,
   `cam/eng-123-speed-up-sync` (Linear's format) and `123-fix-login` (GitHub's
   `gh issue develop` format) all work.

None of this runs until the config file below exists. Nothing ever waits on the
network: lookups happen in the background and are cached for five minutes.

## The config file

`~/.config/cmux-projects-sidebar/tickets.json`:

```json
{
  "providers": [
    { "type": "linear", "projects": ["ENG", "OPS"] },
    { "type": "github" }
  ]
}
```

- `projects` (optional, for Jira, Linear and Plane): the project or team keys
  that belong to this tracker. Jira, Linear and Plane all write keys as
  `ABC-123`, so if you use more than one of them, list each one's projects.
  Without the list, a tracker claims every key of that shape.
- Providers are tried in order; the first one that owns a key wins.

Check it with:

```bash
bin/ticket.py check          # how the config was read
bin/ticket.py test ENG-123   # fetch one issue now and print what came back
```

## Tokens

Trackers that need an API key read it from an environment variable or, better,
the macOS Keychain, so no secret ever sits in a file. To store one in the
Keychain (it prompts for the value, so it never lands in your shell history):

```bash
security add-generic-password -U -s cmux-projects-sidebar -a linear -w
```

The account name (`-a`) is the tracker: `linear`, `plane` or `jira`.

---

## Jira

```json
{ "type": "jira", "site": "yourcompany.atlassian.net", "via": "acli" }
```

`via` picks how issues are read:

| `via` | Needs | Setup |
|---|---|---|
| `acli` (default when installed) | [Atlassian CLI](https://developer.atlassian.com/cloud/acli/) | `brew tap atlassian/homebrew-acli && brew install acli`, then `acli jira auth login` |
| `api` | an API token | create one at https://id.atlassian.com/manage-profile/security/api-tokens, store it as Keychain account `jira` (or `JIRA_API_TOKEN`), and add `"email": "you@company.com"` to the provider |
| `twg` | Atlassian's TWG CLI, logged in | for another site than the one TWG is logged in to, add `"twg_site": "other.atlassian.net"` |

Claimed by `acli jira workitem transition --key PROJ-42 --status "In Progress"`,
the Atlassian MCP server's `transitionJiraIssue`, or anything else that moves
the issue.

## Linear

```json
{ "type": "linear", "projects": ["ENG"] }
```

1. In Linear's settings, create a **personal API key** (search settings for
   "API"). Read-only access is enough.
2. Store it: `security add-generic-password -U -s cmux-projects-sidebar -a linear -w`
   (or export `LINEAR_API_KEY`).

Claimed by the Linear MCP server's `save_issue` with a new state, or any tool
that moves the issue. Linear's **Copy git branch name** branches are
recognised.

## GitHub Issues

```json
{ "type": "github" }
```

Uses `gh`, which already handles login (`brew install gh && gh auth login`).
The repository comes from the session's git remote. GitHub issues have no
"in progress" state, so an **open** issue the session touched counts as
claimed, and closing it lets it go. If the issue is on a GitHub Project board,
its board status (e.g. "In Progress") is shown instead. That needs the
`read:project` scope: `gh auth refresh -s read:project`. To claim only through
a board status, add `"open_is_in_progress": false`.

Claimed by `gh issue develop 123`, `gh issue edit 123 --add-assignee @me`, or
the GitHub MCP server's `issue_write`.

## Plane

Open-source project tracker, cloud or self-hosted.

```json
{ "type": "plane", "workspace": "your-workspace-slug", "projects": ["WEB"] }
```

- Self-hosted: add `"url": "https://plane.yourcompany.com"`. The default is
  Plane Cloud, `https://api.plane.so`; links go to `app.plane.so` (override
  with `"app_url"`).
- The workspace slug is the first part of the URL after the domain.
- API key: create one in Plane's settings (search for "API tokens"), then
  `security add-generic-password -U -s cmux-projects-sidebar -a plane -w`
  (or `PLANE_API_KEY`).

The Plane MCP server identifies issues by internal ids rather than `WEB-12`,
so a session that changes an issue only through it is not detected. Name the
branch after the issue (`WEB-12-...`) to cover that case.

## Beads

Git-backed issue tracker made for coding agents (`bd`).

```json
{ "type": "beads" }
```

No account or token: issues live in the repo, and `bd` reads them there. Install
`bd` ([gastownhall/beads](https://github.com/gastownhall/beads)) and run
`bd init` in the project. Claimed by `bd update <id> --claim` or
`bd update <id> -s in_progress`, or the beads MCP server's `claim` / `update`.
Beads has no web pages, so the ticket is not a link.

## Anything else: your own command

Any tracker with a CLI or an API, for example Backlog.md, Shortcut, GitLab or
an internal tool, works through a command that prints one JSON object:

```json
{
  "type": "command",
  "pattern": "SC-[0-9]+",
  "fetch": "my-tracker show {key} --json | jq '{summary: .name, status: .state, url: .app_url}'"
}
```

- `pattern`: a regular expression for the tracker's keys.
- `fetch`: run with `{key}` filled in, in the session's directory. It must
  print `{"summary", "status", "url"}`. Add `"category"` (`started`,
  `completed`, ...) or `"cat"` (`I`, `R`, `D`, `B`, `O`) if the status name
  alone does not say whether it is in progress.
- `"branch": false` stops the pattern from being read out of branch names.

## When it shows nothing

```bash
bin/ticket.py check                     # config read correctly?
bin/ticket.py test KEY                  # can the tracker be reached?
ls ~/.cache/claude-statusline/sessions/ # which sessions have claimed a ticket
cat ~/.cache/claude-statusline/tickets/*.json
rm -rf ~/.cache/claude-statusline       # start over (after changing the config)
```
