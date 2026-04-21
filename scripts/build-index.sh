#!/bin/bash
# Regenerate ~/.claude/auto-review/index.html from reviews/*.md.
# Splits cards into active and completed sections based on state.json.completed.
# Markdown bodies are embedded escaped and rendered client-side by marked.js.

set -euo pipefail

BASE="$HOME/.claude/auto-review"
REVIEWS_DIR="$BASE/reviews"
STATE_FILE="$BASE/state.json"
INDEX="$BASE/index.html"

html_escape() {
  sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

# Load completed keys into a newline-separated variable for grep lookup.
completed_keys=""
if [ -f "$STATE_FILE" ]; then
  completed_keys=$(jq -r '.completed // [] | .[]' "$STATE_FILE" 2>/dev/null || echo "")
fi
is_completed() {
  [ -n "$completed_keys" ] && echo "$completed_keys" | grep -Fxq "$1"
}

files=()
while IFS= read -r f; do
  [ -n "$f" ] && files+=("$f")
done < <(ls -t "$REVIEWS_DIR"/*.md 2>/dev/null || true)

total=${#files[@]}
now=$(date '+%Y-%m-%d %H:%M:%S %Z')

active_buf=$(mktemp)
completed_buf=$(mktemp)
trap 'rm -f "$active_buf" "$completed_buf"' EXIT

active_count=0
completed_count=0

render_card() {
  local md="$1" section="$2"
  local base title pr_url reviewed_at pr_key verdict badge_class md_escaped action_btn

  base=$(basename "$md" .md)
  title=$(grep -m1 '^# Review: ' "$md" | sed 's/^# Review: //' | html_escape || echo "$base")
  [ -z "$title" ] && title="$base"
  pr_url=$(grep -m1 '^- PR: ' "$md" | sed 's/^- PR: //' | tr -d ' ' || echo "")
  reviewed_at=$(grep -m1 '^- Reviewed at: ' "$md" | sed 's/^- Reviewed at: //' | html_escape || echo "")
  pr_key=$(echo "$pr_url" | sed -nE 's|^https?://[^/]+/([^/]+/[^/]+)/pull/([0-9]+).*|\1#\2|p')

  verdict=$(grep -oE '\bAPPROVE\b|\bREQUEST_CHANGES\b|\bCOMMENT\b' "$md" | head -1 || echo "")
  [ -z "$verdict" ] && verdict="COMMENT"
  case "$verdict" in
    APPROVE) badge_class="badge-approve" ;;
    REQUEST_CHANGES) badge_class="badge-request" ;;
    *) badge_class="badge-comment" ;;
  esac

  md_escaped=$(html_escape < "$md")

  # Action buttons differ by section
  if [ "$section" = "active" ]; then
    action_btn="<button class=\"btn-action\" data-action=\"complete\" data-key=\"${pr_key}\" title=\"Mark as completed and hide from the active list\">Complete</button>
    <button class=\"btn-action\" data-action=\"rereview\" data-key=\"${pr_key}\" title=\"Remove from state.json so the next tick re-reviews this PR\">Re-review</button>"
  else
    action_btn="<button class=\"btn-action\" data-action=\"uncomplete\" data-key=\"${pr_key}\" title=\"Restore to the active section\">Restore</button>
    <button class=\"btn-action\" data-action=\"rereview\" data-key=\"${pr_key}\" title=\"Remove entirely from state and re-review on the next tick\">Re-review</button>"
  fi

  cat <<CARD
<div class="card">
  <div class="card-head">
    <span class="badge ${badge_class}">${verdict}</span>
    <span class="title"><a href="${pr_url}" target="_blank" rel="noopener">${title}</a></span>
    <span class="ts">${reviewed_at}</span>
    ${action_btn}
  </div>
  <details>
    <summary>Show review body (${base}.md)</summary>
    <pre class="md-source" hidden>${md_escaped}</pre>
    <div class="review-body"></div>
  </details>
</div>
CARD
}

for md in "${files[@]}"; do
  pr_url=$(grep -m1 '^- PR: ' "$md" | sed 's/^- PR: //' | tr -d ' ' || echo "")
  pr_key=$(echo "$pr_url" | sed -nE 's|^https?://[^/]+/([^/]+/[^/]+)/pull/([0-9]+).*|\1#\2|p')

  if [ -n "$pr_key" ] && is_completed "$pr_key"; then
    render_card "$md" "completed" >> "$completed_buf"
    completed_count=$((completed_count + 1))
  else
    render_card "$md" "active" >> "$active_buf"
    active_count=$((active_count + 1))
  fi
done

{
cat <<'HEADER'
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Auto-Review Dashboard</title>
<style>
  :root { color-scheme: light dark; }
  * { box-sizing: border-box; }
  body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif; background: #f6f7f9; margin: 0; padding: 24px 28px 48px; color: #1f2328; max-width: 960px; margin-left: auto; margin-right: auto; }
  h1 { font-size: 24px; margin: 0 0 6px; display: flex; align-items: center; gap: 10px; }
  .meta { color: #6b7280; font-size: 13px; margin-bottom: 22px; display: flex; gap: 16px; flex-wrap: wrap; align-items: center; }
  .section-title { font-size: 13px; font-weight: 600; color: #57606a; text-transform: uppercase; letter-spacing: 0.6px; margin: 24px 4px 10px; display: flex; align-items: center; gap: 8px; }
  .section-title .count { background: #e5e7eb; color: #374151; padding: 1px 8px; border-radius: 999px; font-weight: 500; font-size: 11px; }
  .card { background: white; border: 1px solid #e5e7eb; border-radius: 12px; padding: 16px 20px; margin-bottom: 12px; box-shadow: 0 1px 2px rgba(0,0,0,0.03); }
  .card-head { display: flex; align-items: center; gap: 10px; flex-wrap: wrap; }
  .btn-action { background: #f6f8fa; border: 1px solid #d0d7de; color: #24292f; padding: 4px 10px; border-radius: 6px; font-size: 12px; cursor: pointer; transition: all 0.15s; white-space: nowrap; }
  .btn-action:hover:not(:disabled) { background: #eaeef2; border-color: #afb8c1; }
  .btn-action:disabled { cursor: default; opacity: 0.6; }
  .btn-action.done { background: #d1fae5; border-color: #a7f3d0; color: #065f46; }
  .status-pill { font-size: 11px; padding: 2px 8px; border-radius: 999px; background: #e5e7eb; color: #374151; }
  .status-pill.ok { background: #d1fae5; color: #065f46; }
  .status-pill.err { background: #fee2e2; color: #991b1b; }
  .badge { padding: 3px 10px; border-radius: 999px; font-size: 11px; font-weight: 700; letter-spacing: 0.3px; white-space: nowrap; }
  .badge-approve { background: #d1fae5; color: #065f46; }
  .badge-comment { background: #fef3c7; color: #92400e; }
  .badge-request { background: #fee2e2; color: #991b1b; }
  .title { font-weight: 600; font-size: 15px; flex: 1; min-width: 200px; }
  .title a { color: #0969da; text-decoration: none; }
  .title a:hover { text-decoration: underline; }
  .ts { color: #6b7280; font-size: 12px; font-variant-numeric: tabular-nums; }
  details { margin-top: 10px; }
  details > summary { cursor: pointer; color: #57606a; font-size: 13px; padding: 4px 0; user-select: none; }
  details[open] > summary { color: #0969da; margin-bottom: 10px; }
  .completed-wrap > summary { font-size: 13px; color: #57606a; font-weight: 600; padding: 10px 0; }
  .completed-wrap[open] > summary { color: #1f2328; }
  .completed-wrap .card { opacity: 0.72; }
  .completed-wrap .card:hover { opacity: 1; }
  .review-body { background: #f6f8fa; padding: 16px 20px; border-radius: 8px; border: 1px solid #d0d7de; line-height: 1.55; }
  .review-body h1 { font-size: 18px; border-bottom: 1px solid #d0d7de; padding-bottom: 6px; margin-top: 0; }
  .review-body h2 { font-size: 15px; margin-top: 20px; border-bottom: 1px solid #eaeef2; padding-bottom: 4px; }
  .review-body h3 { font-size: 14px; margin-top: 16px; }
  .review-body p { margin: 8px 0; }
  .review-body ul, .review-body ol { padding-left: 22px; }
  .review-body li { margin: 4px 0; }
  .review-body pre { background: #ffffff; border: 1px solid #d0d7de; border-radius: 6px; padding: 10px 12px; overflow-x: auto; font-size: 12.5px; }
  .review-body code { font-family: SFMono-Regular, Consolas, monospace; font-size: 0.88em; }
  .review-body :not(pre) > code { background: rgba(175,184,193,0.2); padding: 1px 5px; border-radius: 4px; }
  .review-body blockquote { border-left: 3px solid #d0d7de; color: #57606a; padding-left: 12px; margin: 10px 0; }
  .empty { text-align: center; padding: 48px; color: #6b7280; background: white; border-radius: 12px; border: 1px dashed #d0d7de; }
  @media (prefers-color-scheme: dark) {
    body { background: #0d1117; color: #e6edf3; }
    .card, .empty { background: #161b22; border-color: #30363d; }
    .review-body { background: #0d1117; border-color: #30363d; }
    .review-body pre { background: #161b22; border-color: #30363d; }
    .review-body h1, .review-body h2 { border-color: #30363d; }
    .title a { color: #58a6ff; }
    .ts, .meta, details > summary, .section-title { color: #8b949e; }
    details[open] > summary { color: #58a6ff; }
    .btn-action { background: #21262d; border-color: #30363d; color: #c9d1d9; }
    .btn-action:hover:not(:disabled) { background: #30363d; }
    .section-title .count { background: #30363d; color: #c9d1d9; }
  }
</style>
</head>
<body>
<h1>🤖 Auto-Review Dashboard</h1>
HEADER

printf '<div class="meta"><span>Generated: %s</span><span>Total: %d</span><span id="server-status" class="status-pill">Checking server…</span></div>\n' "$now" "$total"

if [ "$total" -eq 0 ]; then
  printf '<div class="empty">No reviews yet. Labeled PRs matching your configuration will appear here automatically.</div>\n'
else
  printf '<div class="section-title">Active <span class="count">%d</span></div>\n' "$active_count"
  if [ "$active_count" -eq 0 ]; then
    printf '<div class="empty" style="padding:24px;font-size:13px;">No active reviews.</div>\n'
  else
    cat "$active_buf"
  fi

  if [ "$completed_count" -gt 0 ]; then
    printf '<details class="completed-wrap"><summary>Completed · %d (expand)</summary>\n' "$completed_count"
    cat "$completed_buf"
    printf '</details>\n'
  fi
fi

cat <<'FOOTER'
<script src="https://cdn.jsdelivr.net/npm/marked/marked.min.js"></script>
<script>
// Render embedded markdown
document.querySelectorAll('.md-source').forEach(src => {
  const body = src.parentElement.querySelector('.review-body');
  body.innerHTML = marked.parse(src.textContent);
});

// Server reachability ping
(async () => {
  const pill = document.getElementById('server-status');
  try {
    const r = await fetch('/api/state', { cache: 'no-store' });
    if (r.ok) { pill.textContent = 'Server OK'; pill.classList.add('ok'); }
    else { pill.textContent = 'Server error ' + r.status; pill.classList.add('err'); }
  } catch (e) {
    pill.textContent = 'Server unreachable';
    pill.classList.add('err');
  }
})();

// Action buttons — one handler for rereview / complete / uncomplete.
const ACTION_CONFIG = {
  rereview:   { endpoint: '/api/state/remove',     confirm: key => `Remove "${key}" from state and re-review on the next 5-minute tick?`, pending: 'Requesting…', done: '✓ Will re-review on next tick' },
  complete:   { endpoint: '/api/state/complete',   confirm: null, pending: 'Working…', done: '✓ Marked complete (reloading)' },
  uncomplete: { endpoint: '/api/state/uncomplete', confirm: null, pending: 'Working…', done: '✓ Restored (reloading)' }
};

document.querySelectorAll('.btn-action').forEach(btn => {
  const key = btn.dataset.key;
  const action = btn.dataset.action;
  const cfg = ACTION_CONFIG[action];
  if (!key || !cfg) { btn.disabled = true; return; }
  btn.addEventListener('click', async () => {
    if (cfg.confirm && !confirm(cfg.confirm(key))) return;
    btn.disabled = true;
    const orig = btn.textContent;
    btn.textContent = cfg.pending;
    try {
      const r = await fetch(cfg.endpoint, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ key })
      });
      if (!r.ok) throw new Error('HTTP ' + r.status);
      btn.textContent = cfg.done;
      btn.classList.add('done');
      if (action === 'complete' || action === 'uncomplete') {
        setTimeout(() => location.reload(), 600);
      }
    } catch (e) {
      btn.textContent = 'Failed: ' + e.message;
      btn.disabled = false;
    }
  });
});
</script>
</body>
</html>
FOOTER
} > "$INDEX"

echo "Generated: $INDEX (active=${active_count}, completed=${completed_count}, total=${total})"
