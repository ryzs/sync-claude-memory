#!/usr/bin/env bash
# Stop hook: commit memory changes from this session, pull, then push.
# Also pushes commits that an earlier run could not. Uses the network only
# when there is something to push. Never blocks the session.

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

[ -d "$STORE/.git" ] || exit 0

take_lock || exit 0

if busy_by_hand; then
  warn_turn "$MESSAGE"
  exit 0
fi

keep_both_sides_of_index

if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
  # macOS can report its DHCP address as the hostname, so prefer the stable
  # LocalHostName there. hostname lives in /bin on macOS and /usr/bin on some
  # Linux distros; uname is the last resort.
  host="$(/usr/sbin/scutil --get LocalHostName 2>/dev/null || /bin/hostname -s 2>/dev/null || /usr/bin/hostname -s 2>/dev/null || /usr/bin/uname -n)"

  if ! git add -A 2>/dev/null || ! git commit --quiet -m "memory: $(/bin/date +%F) ${host}" >/dev/null 2>&1; then
    warn_turn "Could not commit the memory changes. See the reason with: cd $STORE && git add -A && git commit"
    exit 0
  fi
fi

has_remote || exit 0
head="$(git rev-parse --quiet --verify HEAD)" || exit 0

if [ "$head" = "$(git rev-parse --quiet --verify "$UPSTREAM")" ]; then
  clear_warning
  exit 0
fi

# The second round is for a push that lost a race with another machine.
for attempt in 1 2; do
  if ! fetch; then
    warn_turn "Could not reach the remote. The memory changes are committed on this machine and go out with a later push.
If you are online, see the reason with: git -C $STORE fetch origin"
    exit 0
  fi
  if ! integrate; then
    warn_turn "$MESSAGE"
    exit 0
  fi
  push
  status=$?
  if [ "$status" -eq 0 ]; then
    clear_warning
    exit 0
  fi
  [ "$status" -ne 124 ] || break
done

warn_turn "The push failed. The memory changes are committed on this machine and go out with a later push.
To see the reason, run: git -C $STORE push origin HEAD:$REMOTE_BRANCH"

exit 0
