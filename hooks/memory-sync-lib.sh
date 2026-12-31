# Shared by memory-sync-pull.sh and memory-sync-push.sh, which source it.
#
# Pulls happen in a throwaway worktree inside .git. The notes are only
# touched once the result is known to be clean, so a conflict or a killed
# hook cannot leave conflict markers or a half done rebase behind.

STORE="${CLAUDE_MEMORY_STORE:-$HOME/claude-memory}"
NET_TIMEOUT="${CLAUDE_MEMORY_NET_TIMEOUT:-10}"
LOCK_TIMEOUT=15

GIT_DIR_PATH="$STORE/.git"
LOCK="$GIT_DIR_PATH/memory-sync.lock"
WARNED="$GIT_DIR_PATH/memory-sync.warned"
TMP_INDEX="$GIT_DIR_PATH/memory-sync.index"
TMP_TREE="$GIT_DIR_PATH/memory-sync-worktree"

git() { /usr/bin/git -C "$STORE" "$@"; }

# ----------------------------------------------------------
# messages
# ----------------------------------------------------------

json_escape() {
  printf '%s' "$1" | LC_ALL=C /usr/bin/tr -d '\000-\011\013-\037' |
    LC_ALL=C /usr/bin/sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' |
    LC_ALL=C /usr/bin/awk '{ printf "%s%s", sep, $0; sep = "\\n" }'
}

# On exit 0 Claude Code hides stderr and shows only systemMessage to the user.
# additionalContext also tells Claude, but on Stop it would make Claude start
# another turn, so only SessionStart sends it.
warn_session() {
  local text
  printf '%s\n' "$1" > "$WARNED"
  text="$(json_escape "[memory-sync] $1")"
  printf '{"systemMessage":"%s","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$text" "$text"
}

# Stop runs after every turn, so a warning that was already shown stays quiet.
warn_turn() {
  [ "$(/bin/cat "$WARNED" 2>/dev/null)" = "$1" ] && return 0
  printf '%s\n' "$1" > "$WARNED"
  printf '{"systemMessage":"%s"}\n' "$(json_escape "[memory-sync] $1")"
}

clear_warning() { /bin/rm -f "$WARNED"; }

# ----------------------------------------------------------
# one hook at a time
# ----------------------------------------------------------

# The lock is a symlink to the owner's pid: creating it is atomic and it
# never exists without its content.
take_lock() {
  local owner deadline=$((SECONDS + LOCK_TIMEOUT))
  until /bin/ln -s "$$" "$LOCK" 2>/dev/null; do
    owner="$(/usr/bin/readlink "$LOCK" 2>/dev/null)"
    # The age limit covers a pid that another process got after a reboot.
    if [ -n "$owner" ] && { ! kill -0 "$owner" 2>/dev/null || [ -n "$(/usr/bin/find "$LOCK" -prune -mmin +2 2>/dev/null)" ]; }; then
      /bin/rm -f "$LOCK"
      continue
    fi
    [ "$SECONDS" -lt "$deadline" ] || return 1
    /bin/sleep 0.1
  done
  trap finish EXIT
  trap 'exit 0' HUP INT TERM
  drop_temp_files
}

drop_temp_files() {
  /bin/rm -f "$TMP_INDEX" "$TMP_INDEX.lock"
  if [ -e "$TMP_TREE" ]; then
    /bin/rm -rf "$TMP_TREE"
    git worktree prune 2>/dev/null
  fi
}

finish() {
  drop_temp_files
  [ "$(/usr/bin/readlink "$LOCK" 2>/dev/null)" = "$$" ] && /bin/rm -f "$LOCK"
  exit 0
}

# ----------------------------------------------------------
# store state
# ----------------------------------------------------------

has_remote() { git remote get-url origin >/dev/null 2>&1; }

# Sets BRANCH, REMOTE_BRANCH and UPSTREAM. Fails on a detached HEAD.
read_branch() {
  BRANCH="$(git symbolic-ref --quiet --short HEAD 2>/dev/null)" || return 1
  REMOTE_BRANCH="$(git config "branch.$BRANCH.merge" 2>/dev/null)"
  REMOTE_BRANCH="${REMOTE_BRANCH#refs/heads/}"
  REMOTE_BRANCH="${REMOTE_BRANCH:-$BRANCH}"
  UPSTREAM="refs/remotes/origin/$REMOTE_BRANCH"
}

unmerged_files() { git "$@" diff --name-only --diff-filter=U -z 2>/dev/null | /usr/bin/tr '\0' '\n'; }

# Succeeds and sets MESSAGE when someone is halfway a git operation here.
busy_by_hand() {
  local files finish_with
  files="$(unmerged_files)"
  if [ -d "$GIT_DIR_PATH/rebase-merge" ] || [ -d "$GIT_DIR_PATH/rebase-apply" ]; then
    finish_with="git add -A && git rebase --continue   (or go back with: git rebase --abort)"
  elif [ -f "$GIT_DIR_PATH/MERGE_HEAD" ]; then
    finish_with="git add -A && git commit   (or go back with: git merge --abort)"
  elif [ -n "$files" ] || [ -f "$GIT_DIR_PATH/CHERRY_PICK_HEAD" ] || [ -f "$GIT_DIR_PATH/REVERT_HEAD" ]; then
    finish_with="git status   (shows what is open), then git add -A && git commit"
  elif ! read_branch; then
    finish_with="git switch <branch>   (no branch is checked out)"
  else
    return 1
  fi
  MESSAGE="Memory sync is paused: a git operation is unfinished in $STORE."
  [ -z "$files" ] || MESSAGE="$MESSAGE
Files with conflicts:
$files"
  MESSAGE="$MESSAGE
To resume, fix the files if any are listed, then run:
  cd $STORE
  $finish_with"
}

# Both machines append to MEMORY.md, so keep the lines of both sides.
# info/attributes is local to the clone: nothing to commit or to conflict on.
# It outranks .gitattributes, so leave it alone when the store sets a value.
keep_both_sides_of_index() {
  case "$(git check-attr merge projects/any/MEMORY.md 2>/dev/null)" in
    *": unspecified")
      /bin/mkdir -p "$GIT_DIR_PATH/info"
      printf '\nMEMORY.md merge=union\n' >> "$GIT_DIR_PATH/info/attributes"
      ;;
  esac
}

# ----------------------------------------------------------
# network
# ----------------------------------------------------------

# Runs git with a time limit. macOS has no timeout command. Job control gives
# git its own process group, so the kill also reaches its ssh child.
net() {
  local pid deadline=$((SECONDS + NET_TIMEOUT))
  set -m
  GIT_TERMINAL_PROMPT=0 git "$@" </dev/null >/dev/null 2>&1 &
  pid=$!
  set +m
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      kill -- "-$pid" 2>/dev/null
      return 124
    fi
    /bin/sleep 0.05
  done
  wait "$pid" 2>/dev/null
}

fetch() { net fetch --quiet origin; }

push() { net push --quiet --set-upstream origin "HEAD:refs/heads/$REMOTE_BRANCH"; }

# ----------------------------------------------------------
# pull
# ----------------------------------------------------------

# Rebases local commits and uncommitted edits onto the fetched branch.
# Fails with MESSAGE set, and the store unchanged, when that is not possible.
integrate() {
  local old new edits edits_commit result

  old="$(git rev-parse --quiet --verify HEAD)" || return 0
  git rev-parse --quiet --verify "$UPSTREAM" >/dev/null || return 0
  git merge-base --is-ancestor "$UPSTREAM" "$old" && return 0

  MESSAGE="Could not pull the latest memory, so the notes stay as they are. The next session tries again.
To see the reason, run: git -C $STORE pull --rebase origin $REMOTE_BRANCH"

  # Uncommitted edits, new files included, become a commit outside any branch.
  /bin/cp "$GIT_DIR_PATH/index" "$TMP_INDEX" 2>/dev/null || return 1
  GIT_INDEX_FILE="$TMP_INDEX" git add -A 2>/dev/null || return 1
  edits="$(GIT_INDEX_FILE="$TMP_INDEX" git write-tree 2>/dev/null)" || return 1
  edits_commit="$(git commit-tree "$edits" -p "$old" -m "memory-sync: uncommitted edits" 2>/dev/null)" || return 1

  git worktree add --quiet --detach "$TMP_TREE" "$old" >/dev/null 2>&1 || return 1
  git -C "$TMP_TREE" rebase --quiet "$UPSTREAM" >/dev/null 2>&1 || { describe_conflict; return 1; }
  new="$(git -C "$TMP_TREE" rev-parse HEAD)" || return 1
  if [ "$edits" != "$(git rev-parse "$old^{tree}")" ]; then
    git -C "$TMP_TREE" cherry-pick --no-commit "$edits_commit" >/dev/null 2>&1 || { describe_conflict; return 1; }
  fi
  result="$(git -C "$TMP_TREE" write-tree 2>/dev/null)" || return 1

  # Refuses, before it writes anything, if a note changed since the snapshot.
  # The files go first: stopping here leaves pulled notes that look like local
  # edits, while moving the branch first would make them look deleted.
  GIT_INDEX_FILE="$TMP_INDEX" git read-tree -m -u "$edits" "$result" 2>/dev/null || return 1
  git update-ref -m "memory-sync: pull" HEAD "$new" "$old" 2>/dev/null || return 1
  git reset --quiet 2>/dev/null
  return 0
}

# Leaves MESSAGE alone when the failure was not a conflict.
describe_conflict() {
  local files commit_first=""
  files="$(unmerged_files -C "$TMP_TREE")"
  [ -n "$files" ] || return 0
  [ -z "$(git status --porcelain 2>/dev/null)" ] || commit_first="
  git add -A && git commit -m \"memory: local edits\""
  MESSAGE="Memory is NOT syncing: this machine and the remote changed the same notes. The pull was cancelled and your notes are unchanged.
Files with conflicts:
$files
To fix it, run:
  cd $STORE$commit_first
  git pull --rebase origin $REMOTE_BRANCH
  (edit the files, keep what you want, remove the <<<<<<< ======= >>>>>>> lines)
  git add -A && git rebase --continue
  git push origin HEAD:$REMOTE_BRANCH"
}
