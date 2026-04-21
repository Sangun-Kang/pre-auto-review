#!/bin/bash
# Auto-review polling script.
# Fires every 5 minutes via launchd. Polls configured repos for PRs with the
# configured review label, triggers Claude Code headless review for new ones,
# de-duplicates by PR number. Skips PRs authored by the running user.

set -euo pipefail

BASE="$HOME/.claude/auto-review"
STATE_FILE="$BASE/state.json"
PROMPT_FILE="$BASE/review-prompt.md"
REVIEWS_DIR="$BASE/reviews"
LOG_DIR="$BASE/logs"
LOCK_DIR="$BASE/.lock"

# ============================================================================
# CONFIG — edit these for your setup
# ============================================================================

# GitHub host. Use "github.com" for public GitHub, or your GitHub Enterprise
# hostname (e.g., "git.example.com").
GH_HOST="github.com"

# Slack channel or DM ID that gets the "review complete" notification. Leave
# empty to disable Slack notifications — the review-prompt.md will skip the
# notification step. Requires Slack MCP to be configured in Claude Code.
SLACK_CHANNEL=""

# Repos to monitor. Format: <owner>/<repo>|<absolute local clone path>|<label>
# Label is per-repo because different repos may use different naming
# (e.g., "need to review" vs "needs-review"). Add as many lines as you want.
REPOS=(
  # "your-org/your-repo|$HOME/src/your-org/your-repo|need to review"
)

# ============================================================================
# (stop editing below)
# ============================================================================

# Ensure PATH includes common CLI locations (launchd starts with a sparse PATH)
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

if [ ${#REPOS[@]} -eq 0 ]; then
  echo "[$(date)] REPOS is empty — edit $0 to configure." >&2
  exit 1
fi

mkdir -p "$REVIEWS_DIR" "$LOG_DIR"

# Prevent overlapping runs
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  echo "[$(date)] Previous run still active, skipping." >> "$LOG_DIR/poll.log"
  exit 0
fi
trap 'rmdir "$LOCK_DIR"' EXIT

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOG_DIR/poll.log"
}

already_reviewed() {
  local key="$1"
  jq -e --arg k "$key" '.reviewed | index($k) != null' "$STATE_FILE" >/dev/null 2>&1
}

mark_reviewed() {
  local key="$1"
  local tmp
  tmp=$(mktemp)
  jq --arg k "$key" '.reviewed += [$k]' "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}

run_review() {
  local repo="$1" local_path="$2" pr_json="$3"

  local number url title base_branch head_branch head_sha review_file log_file pr_key pr_sha_key
  number=$(echo "$pr_json" | jq -r '.number')
  url=$(echo "$pr_json" | jq -r '.url')
  title=$(echo "$pr_json" | jq -r '.title')
  base_branch=$(echo "$pr_json" | jq -r '.baseRefName')
  head_branch=$(echo "$pr_json" | jq -r '.headRefName')
  head_sha=$(echo "$pr_json" | jq -r '.headRefOid')

  pr_key="$repo#$number"
  pr_sha_key="$pr_key@$head_sha"
  local repo_name="${repo##*/}"
  review_file="$REVIEWS_DIR/${repo_name}-pr${number}.md"
  log_file="$LOG_DIR/${repo_name}-pr${number}.log"

  log "Reviewing $pr_key @ ${head_sha:0:8} — $title"

  # Render prompt by substituting env vars. envsubst ships with gettext.
  local prompt
  prompt=$(
    REPO="$repo" \
    PR_NUMBER="$number" \
    PR_URL="$url" \
    PR_TITLE="$title" \
    BASE_BRANCH="$base_branch" \
    HEAD_BRANCH="$head_branch" \
    LOCAL_PATH="$local_path" \
    REVIEW_FILE="$review_file" \
    SLACK_CHANNEL="$SLACK_CHANNEL" \
    envsubst < "$PROMPT_FILE"
  )

  # --dangerously-skip-permissions is appropriate here: the prompt is fixed
  # and curated (forbids GitHub comments, PR checkout, file modification).
  # Capture rc explicitly so `set -e` doesn't kill the whole script on failure.
  local rc=0
  (
    cd "$local_path"
    claude -p "$prompt" \
      --dangerously-skip-permissions \
      --output-format text \
      >> "$log_file" 2>&1
  ) || rc=$?

  if [ $rc -eq 0 ]; then
    mark_reviewed "$pr_sha_key"
    log "Done: $pr_sha_key → $review_file"
  else
    log "FAILED (rc=$rc): $pr_sha_key — see $log_file, will retry next tick"
  fi
}

# Resolve the authenticated user once — we skip PRs they authored.
SELF_LOGIN=$(gh api user --hostname "$GH_HOST" --jq .login 2>/dev/null || echo "")
if [ -z "$SELF_LOGIN" ]; then
  log "Could not resolve GitHub login on $GH_HOST — aborting"
  exit 1
fi

for entry in "${REPOS[@]}"; do
  IFS='|' read -r repo local_path label <<< "$entry"

  if [ ! -d "$local_path" ]; then
    log "Local path missing for $repo: $local_path — skipping"
    continue
  fi

  pr_list=$(gh pr list \
    --repo "$GH_HOST/$repo" \
    --label "$label" \
    --state open \
    --json number,title,url,baseRefName,headRefName,headRefOid,author 2>/dev/null || echo '[]')

  count=$(echo "$pr_list" | jq 'length')
  if [ "$count" -eq 0 ]; then
    continue
  fi

  echo "$pr_list" | jq -c '.[]' | while read -r pr_json; do
    number=$(echo "$pr_json" | jq -r '.number')
    author=$(echo "$pr_json" | jq -r '.author.login')
    head_sha=$(echo "$pr_json" | jq -r '.headRefOid')
    pr_key="$repo#$number"
    pr_sha_key="$pr_key@$head_sha"

    if [ "$author" = "$SELF_LOGIN" ]; then
      log "Skip $pr_key — authored by self ($author)"
      continue
    fi
    # Skip if this exact SHA was already reviewed, or a legacy (SHA-less) entry exists.
    if already_reviewed "$pr_sha_key" || already_reviewed "$pr_key"; then
      continue
    fi
    run_review "$repo" "$local_path" "$pr_json"
  done
done

# Refresh the HTML dashboard (idempotent, cheap).
if [ -x "$BASE/build-index.sh" ]; then
  "$BASE/build-index.sh" >> "$LOG_DIR/build-index.log" 2>&1 || \
    log "build-index failed — see $LOG_DIR/build-index.log"
fi
