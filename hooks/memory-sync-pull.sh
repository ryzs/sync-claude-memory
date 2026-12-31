#!/usr/bin/env bash
# SessionStart hook: fast pull of the claude-memory store so the session
# starts with the latest memory from other machines. Silent on success,
# warns on failure but never blocks the session.

set -uo pipefail

# The hook is a symlink in ~/.claude/hooks; the library sits beside its target.
self="${BASH_SOURCE[0]}"
while [ -L "$self" ]; do
  target="$(/usr/bin/readlink "$self")"
  case "$target" in
    /*) self="$target" ;;
    *)  self="$(/usr/bin/dirname "$self")/$target" ;;
  esac
done
if ! . "$(/usr/bin/dirname "$self")/memory-sync-lib.sh" 2>/dev/null; then
  echo '{"systemMessage":"[memory-sync] memory-sync-lib.sh is missing, so memory does not sync. Re-run install.sh."}'
  exit 0
fi

# No-op if the store isn't on this machine or has no remote
[ -d "$STORE/.git" ] || exit 0
has_remote || exit 0

take_lock || exit 0

if busy_by_hand; then
  warn_session "$MESSAGE"
  exit 0
fi

keep_both_sides_of_index

if ! fetch; then
  warn_session "Could not reach the remote, so this session starts without the latest memory from other machines.
If you are online, see the reason with: git -C $STORE fetch origin"
elif ! integrate; then
  warn_session "$MESSAGE"
else
  clear_warning
fi

exit 0
