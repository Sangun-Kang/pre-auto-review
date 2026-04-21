# Auto-Review

Automate a first-pass code review of GitHub PRs on your local machine using Claude Code in headless mode. `gh` polls for PRs carrying a specific label, Claude runs against your local checkout to draft a review, the result is written to a markdown file (and optionally DMed to Slack), and a small local web dashboard lets you browse and manage everything.

**Why run this locally instead of as an API bot?** A local Claude Code session has access to your filesystem, MCP servers, and personalized Claude configuration (CLAUDE.md hierarchy, skills, memory). That context produces reviews aligned with actual team conventions — more useful than a bot running inside GitHub Actions or on a remote server.

## Requirements

- macOS (uses launchd)
- [Claude Code CLI](https://docs.claude.com/en/docs/claude-code/setup) — `claude` must be on your `PATH`
- [`gh`](https://cli.github.com/) — authenticated against your target GitHub host
- `jq`, `envsubst` — `brew install jq gettext`
- Python 3 (ships with macOS)
- A local clone of each repo you want reviewed
- (optional) Slack MCP configured in Claude Code, if you want DM notifications

## Install

```bash
cd pre-auto-review
./install.sh
```

This will:
1. Copy scripts into `~/.claude/auto-review/`
2. Register two launchd agents (poll loop + dashboard server)
3. Start them immediately. They also re-launch after reboot.

## Configuration

Edit the `CONFIG` block at the top of `~/.claude/auto-review/poll.sh`:

```bash
GH_HOST="github.com"                    # or "git.your-company.com" for GHE
SLACK_CHANNEL="C01234ABCDE"             # your Slack DM channel ID. Leave empty to disable notifications.
REPOS=(
  "your-org/repo-a|$HOME/src/your-org/repo-a|need to review"
  "your-org/repo-b|$HOME/src/your-org/repo-b|needs-review"
)
```

**Format**: `<owner>/<repo>|<local absolute path>|<review label>`. The label is per-repo because different repos tend to use different conventions (e.g., `need to review` vs `needs-review`).

After editing, restart the poll agent so it picks up the change:

```bash
launchctl kickstart -k gui/$(id -u)/com.autoreview.poll
```

### Getting a Slack channel ID

Slack desktop → open the DM (or channel) you want notifications in → `⋮` → **Copy link** → the final path segment of the URL (starts with `C` or `D`).

## Dashboard

http://127.0.0.1:8477/ — worth bookmarking.

- **Active**: cards for newly-reviewed PRs. Each card has `[Complete]` and `[Re-review]` buttons.
- **Completed** (collapsed): archived cards. Each has `[Restore]` and `[Re-review]` buttons.
- Clicking a button updates `state.json` → the server regenerates the HTML → the page reloads.

## How it works

```
launchd (every 5 minutes)
  └─ poll.sh
       ├─ gh pr list --label "need to review" (across configured repos)
       ├─ De-duplicate by head SHA (state.json.reviewed holds "org/repo#N@<sha>")
       ├─ Skip PRs authored by the running user
       └─ For each new PR:
            └─ claude -p --dangerously-skip-permissions
                 ├─ Read repo conventions (CLAUDE.md, lint configs, etc.)
                 ├─ Fetch PR content via gh pr view / gh pr diff
                 ├─ Read surrounding code from the local working tree
                 ├─ Write the review to reviews/<repo>-pr<num>.md
                 └─ (optional) Send a Slack DM via the Slack MCP
       └─ Invoke build-index.sh → regenerate index.html
```

## File layout

After install, `~/.claude/auto-review/`:

```
poll.sh              Poll script, invoked every 5 minutes
build-index.sh       Converts reviews/*.md → index.html
server.py            127.0.0.1:8477 HTTP server (dashboard + state API)
review-prompt.md     Prompt template passed to Claude for each PR
state.json           Reviewed / completed PR tracking (auto-generated)
index.html           Dashboard HTML (auto-generated)
reviews/             Markdown review files written by Claude
logs/                Poll / server / per-review logs
```

## Re-reviewing a PR

New commits on a PR automatically trigger a re-review on the next poll tick (state is keyed by head SHA, so the same SHA is only reviewed once). To force a re-review on the same SHA, three options:

1. **Click the "Re-review" button on the dashboard card** — easiest.
2. Remove every SHA entry for that PR from `state.json`:
   ```bash
   jq '.reviewed |= map(select(test("^org/repo#123(@|$)") | not))' state.json > /tmp/s && mv /tmp/s state.json
   ```
3. Delete `reviews/<file>.md` (also remove the corresponding entry from `state.json`).

The PR will be re-reviewed on the next 5-minute tick.

## Logs

```bash
tail -f ~/.claude/auto-review/logs/poll.log          # per-tick poll events
tail -f ~/.claude/auto-review/logs/<repo>-pr<n>.log  # Claude output for a specific PR
tail -f ~/.claude/auto-review/logs/server.err.log    # HTTP server logs
```

## Constraints and caveats

- This uses `--dangerously-skip-permissions`. The prompt is fixed and explicitly forbids posting GitHub comments, checking out the PR branch, and modifying files in the working tree — but the flag is still the flag. Understand the risk before using.
- **Head SHA-based de-duplication**: when the author pushes new commits, the next poll tick re-reviews automatically. The same SHA is never reviewed twice. Force a re-review with the "Re-review" button.
- PRs authored by the current user are skipped automatically (detected via `gh api user`).
- The dashboard binds to `127.0.0.1` only; it is not exposed off-host.
- **Reviews are written to local files only — they are never posted as GitHub comments.** If you read one and decide it is worth sharing, copy it and run `gh pr review --comment -F <file>` yourself.

## Operational commands

| Goal | Command |
|---|---|
| Stop the poll loop | `launchctl unload ~/Library/LaunchAgents/com.autoreview.poll.plist` |
| Trigger one poll immediately | `launchctl start com.autoreview.poll` |
| Restart the poll loop (after config change) | `launchctl kickstart -k gui/$(id -u)/com.autoreview.poll` |
| Restart the dashboard server | `launchctl kickstart -k gui/$(id -u)/com.autoreview.server` |
| Check status | `launchctl list \| grep autoreview` |

## Uninstall

```bash
./uninstall.sh
```

This only removes the launchd agents. Your reviews and state persist at `~/.claude/auto-review/`; delete that directory manually for a full wipe.

## License

Use, modify, and redistribute freely. PRs welcome.
