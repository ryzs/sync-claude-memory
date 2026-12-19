#!/usr/bin/env bash
# Stop hook: commit + push any memory changes from this session.
# Acts only when there are actual diffs. Skips if a rebase/merge is in progress.

set -euo pipefail

STORE="${CLAUDE_MEMORY_STORE:-$HOME/claude-memory}"

[ -d "$STORE/.git" ] || exit 0

cd "$STORE"

# Skip if a rebase or merge is in progress (likely from a failed pull)
if [ -d .git/rebase-merge ] || [ -d .git/rebase-apply ] || [ -f .git/MERGE_HEAD ]; then
  /bin/echo "[memory-sync] rebase/merge in progress at $STORE - skipping auto-push" >&2
  exit 0
fi

# Skip if nothing changed
if [ -z "$(/usr/bin/git status --porcelain)" ]; then
  exit 0
fi

/usr/bin/git add . >/dev/null

# macOS can report its DHCP address as the hostname, so prefer the stable
# LocalHostName there. hostname lives in /bin on macOS and /usr/bin on some
# Linux distros; uname is the last resort.
host="$(/usr/sbin/scutil --get LocalHostName 2>/dev/null || /bin/hostname -s 2>/dev/null || /usr/bin/hostname -s 2>/dev/null || /usr/bin/uname -n)"

if ! /usr/bin/git commit --quiet -m "memory: $(/bin/date +%F) ${host}" 2>/dev/null; then
  exit 0
fi

# Only push if there's a remote configured
if /usr/bin/git remote get-url origin >/dev/null 2>&1; then
  if ! /usr/bin/git push --quiet 2>/dev/null; then
    /bin/echo "[memory-sync] push failed - local commit is safe. Try: git -C $STORE push" >&2
  fi
fi

exit 0
