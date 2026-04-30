#!/usr/bin/env bash
# SessionStart hook: fast pull of the claude-memory store so the session
# starts with the latest memory from other machines. Silent on success,
# warns on failure but never blocks the session.

set -euo pipefail

STORE="${CLAUDE_MEMORY_STORE:-$HOME/claude-memory}"

# No-op if the store isn't on this machine or has no remote
[ -d "$STORE/.git" ] || exit 0
/usr/bin/git -C "$STORE" remote get-url origin >/dev/null 2>&1 || exit 0

if ! /usr/bin/git -C "$STORE" pull --rebase --autostash --quiet 2>/dev/null; then
  /bin/echo "[memory-sync] pull failed - continuing without latest memory. Try: git -C $STORE pull" >&2
fi

exit 0
