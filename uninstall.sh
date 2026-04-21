#!/bin/bash
# Unregisters launchd agents. Leaves ~/.claude/auto-review/ intact so your
# reviews, state, and logs are preserved. Delete that directory manually
# if you want a full wipe.

set -euo pipefail

LAUNCHD_DIR="$HOME/Library/LaunchAgents"
POLL_LABEL="com.autoreview.poll"
SERVER_LABEL="com.autoreview.server"

echo "→ Unloading launchd agents"
launchctl unload "$LAUNCHD_DIR/$POLL_LABEL.plist"   2>/dev/null || true
launchctl unload "$LAUNCHD_DIR/$SERVER_LABEL.plist" 2>/dev/null || true

rm -f "$LAUNCHD_DIR/$POLL_LABEL.plist"
rm -f "$LAUNCHD_DIR/$SERVER_LABEL.plist"

echo "✓ Uninstalled launchd agents."
echo "  ~/.claude/auto-review/ is untouched (contains your reviews + state.json)."
echo "  Delete it manually if you want a full wipe:  rm -rf ~/.claude/auto-review"
