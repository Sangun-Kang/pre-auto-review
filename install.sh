#!/bin/bash
# Installs Auto-Review to ~/.claude/auto-review and registers launchd agents.
# Safe to re-run (idempotent).

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TARGET="${AUTOREVIEW_DIR:-$HOME/.claude/auto-review}"
LAUNCHD_DIR="$HOME/Library/LaunchAgents"

POLL_LABEL="com.autoreview.poll"
SERVER_LABEL="com.autoreview.server"

echo "→ Target directory: $TARGET"
mkdir -p "$TARGET/reviews" "$TARGET/logs"
mkdir -p "$LAUNCHD_DIR"

# -- Dependency check -------------------------------------------------------
missing=()
command -v jq        >/dev/null 2>&1 || missing+=("jq")
command -v envsubst  >/dev/null 2>&1 || missing+=("envsubst (brew install gettext)")
command -v claude    >/dev/null 2>&1 || missing+=("claude (Claude Code CLI)")
command -v gh        >/dev/null 2>&1 || missing+=("gh (GitHub CLI)")
command -v python3   >/dev/null 2>&1 || missing+=("python3")
if [ ${#missing[@]} -ne 0 ]; then
  echo "✗ Missing dependencies:"
  printf '  - %s\n' "${missing[@]}"
  echo "Install them first, then re-run ./install.sh"
  exit 1
fi

# -- Copy scripts -----------------------------------------------------------
echo "→ Installing scripts to $TARGET"
cp "$HERE/scripts/poll.sh"          "$TARGET/poll.sh"
cp "$HERE/scripts/build-index.sh"   "$TARGET/build-index.sh"
cp "$HERE/scripts/server.py"        "$TARGET/server.py"
cp "$HERE/scripts/review-prompt.md" "$TARGET/review-prompt.md"
chmod +x "$TARGET/poll.sh" "$TARGET/build-index.sh" "$TARGET/server.py"

# -- Initialize state.json if missing ---------------------------------------
if [ ! -f "$TARGET/state.json" ]; then
  echo '{"reviewed": [], "completed": []}' > "$TARGET/state.json"
  echo "→ Initialized empty state.json"
fi

# -- Render plists from templates -------------------------------------------
echo "→ Installing launchd plists to $LAUNCHD_DIR"
sed "s|__HOME__|$HOME|g" "$HERE/launchd/com.autoreview.poll.plist.template" \
  > "$LAUNCHD_DIR/$POLL_LABEL.plist"
sed "s|__HOME__|$HOME|g" "$HERE/launchd/com.autoreview.server.plist.template" \
  > "$LAUNCHD_DIR/$SERVER_LABEL.plist"

# -- Load agents (unload first to pick up changes if re-running) ------------
echo "→ Registering launchd agents"
launchctl unload "$LAUNCHD_DIR/$POLL_LABEL.plist"    2>/dev/null || true
launchctl unload "$LAUNCHD_DIR/$SERVER_LABEL.plist"  2>/dev/null || true
launchctl load   "$LAUNCHD_DIR/$POLL_LABEL.plist"
launchctl load   "$LAUNCHD_DIR/$SERVER_LABEL.plist"

sleep 1
echo
echo "✓ Installed."
launchctl list | grep autoreview || true
echo
echo "=========================================================================="
echo "Next steps:"
echo "  1. Edit $TARGET/poll.sh and set GH_HOST, SLACK_CHANNEL, REPOS."
echo "  2. Restart poll agent to pick up config:"
echo "     launchctl kickstart -k gui/\$(id -u)/$POLL_LABEL"
echo "  3. Open the dashboard:  http://127.0.0.1:8477/"
echo "=========================================================================="
