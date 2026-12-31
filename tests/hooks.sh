#!/usr/bin/env bash
# Runs the sync hooks against a bare remote and two clones in a temp folder.
#
# Usage:
#   tests/hooks.sh                      # test ./hooks
#   tests/hooks.sh test_offline ...     # only these tests
#   HOOKS_DIR=/other/hooks tests/hooks.sh

set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
HOOKS_DIR="${HOOKS_DIR:-$REPO_DIR/hooks}"

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/memory-sync-test.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_SSH GIT_SSH_COMMAND XDG_CONFIG_HOME CLAUDE_MEMORY_STORE
export HOME="$ROOT/home"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
export CLAUDE_MEMORY_NET_TIMEOUT=2
mkdir -p "$HOME/.claude/hooks"
ln -s "$HOOKS_DIR/memory-sync-pull.sh" "$HOOKS_DIR/memory-sync-push.sh" "$HOME/.claude/hooks/"
git config --global user.name Tester
git config --global user.email tester@example.invalid
git config --global init.defaultBranch main

NOTE=projects/demo/note.md
INDEX=projects/demo/MEMORY.md

# ----------------------------------------------------------
# helpers
# ----------------------------------------------------------

# Fresh remote plus clones A and B that share one note and one index.
setup() {
  T="$ROOT/$1"; A="$T/a"; B="$T/b"
  mkdir -p "$T"
  git init -q --bare "$T/remote.git"
  git clone -q "$T/remote.git" "$A" 2>/dev/null
  mkdir -p "$A/projects/demo"
  printf 'title\nbody\n' > "$A/$NOTE"
  printf -- '- [One](one.md)\n' > "$A/$INDEX"
  save "$A" base
  git -C "$A" push -q -u origin main
  git clone -q "$T/remote.git" "$B"
}

save() { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; }

publish() { save "$1" "$2" && git -C "$1" push -q; }

# hook pull|push <store>: sets OUT (stdout), CODE and TOOK (seconds).
hook() {
  local start=$SECONDS
  OUT="$(CLAUDE_MEMORY_STORE="$2" "$HOME/.claude/hooks/memory-sync-$1.sh" </dev/null 2>/dev/null)"
  CODE=$?
  TOOK=$((SECONDS - start))
}

remote_file() { git -C "$T/remote.git" show "main:$1" 2>/dev/null; }

check() {
  local label="$1"; shift
  "$@" >/dev/null 2>&1 || { printf '      not ok: %s\n' "$label"; FAILED=1; }
}
not() { ! "$@"; }
same() { [ "$1" = "$2" ]; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
rebasing() { [ -d "$1/.git/rebase-merge" ] || [ -d "$1/.git/rebase-apply" ]; }
marked() { grep -rqE '^(<<<<<<<|>>>>>>>)' "$1/projects"; }

valid_json() {
  if command -v jq >/dev/null 2>&1; then printf '%s' "$1" | jq -e .systemMessage; else has "$1" '{"systemMessage":"'; fi
}
# The user sees systemMessage; nothing else a hook prints on exit 0 reaches them.
check_warns() {
  check "warning is valid systemMessage JSON" valid_json "$OUT"
  check "warning mentions $1" has "$OUT" "$1"
}

make_note_conflict() {
  printf 'title\nbody from b\n' > "$B/$NOTE"; publish "$B" b
  printf 'title\nbody from a\n' > "$A/$NOTE"
}

# ----------------------------------------------------------
# tests
# ----------------------------------------------------------

test_pull_gets_remote_notes() {
  echo new > "$B/projects/demo/new.md"; publish "$B" b
  hook pull "$A"
  check "exit 0" same "$CODE" 0
  check "silent" same "$OUT" ""
  check "note arrived" same "$(cat "$A/projects/demo/new.md")" new
}

test_pull_conflict_is_cancelled() {
  make_note_conflict; save "$A" a
  local head; head="$(git -C "$A" rev-parse HEAD)"
  hook pull "$A"
  check "exit 0" same "$CODE" 0
  check "no rebase left" not rebasing "$A"
  check "no markers" not marked "$A"
  check "HEAD unchanged" same "$(git -C "$A" rev-parse HEAD)" "$head"
  check "on main" same "$(git -C "$A" symbolic-ref --short HEAD)" main
  check "note unchanged" same "$(cat "$A/$NOTE")" "$(printf 'title\nbody from a')"
  check_warns "$NOTE"
  check_warns "git pull --rebase"
  check "Claude is told too" has "$OUT" '"hookEventName":"SessionStart","additionalContext":"'
  hook pull "$A"
  check_warns "$NOTE"
}

test_pull_conflict_keeps_uncommitted_edits() {
  make_note_conflict; save "$A" a
  echo draft > "$A/projects/demo/draft.md"
  git -C "$A" add projects/demo/draft.md
  echo '- [Draft](draft.md)' >> "$A/$INDEX"
  local before; before="$(git -C "$A" status --porcelain; git -C "$A" diff)"
  hook pull "$A"
  check "no rebase left" not rebasing "$A"
  check "no markers" not marked "$A"
  check "edits unchanged" same "$(git -C "$A" status --porcelain; git -C "$A" diff)" "$before"
  check "draft kept" same "$(cat "$A/projects/demo/draft.md")" draft
  check "no stash left" same "$(git -C "$A" stash list)" ""
  check_warns "$NOTE"
}

test_pull_conflict_with_uncommitted_edit() {
  make_note_conflict
  local head; head="$(git -C "$A" rev-parse HEAD)"
  hook pull "$A"
  check "exit 0" same "$CODE" 0
  check "no markers" not marked "$A"
  check "HEAD unchanged" same "$(git -C "$A" rev-parse HEAD)" "$head"
  check "edit kept" same "$(cat "$A/$NOTE")" "$(printf 'title\nbody from a')"
  check "edit still uncommitted" same "$(git -C "$A" status --porcelain)" " M $NOTE"
  check "no stash left" same "$(git -C "$A" stash list)" ""
  check_warns "$NOTE"
}

test_pull_conflict_with_untracked_note() {
  echo b > "$B/projects/demo/same.md"; publish "$B" b
  echo a > "$A/projects/demo/same.md"
  hook pull "$A"
  check "note kept" same "$(cat "$A/projects/demo/same.md")" a
  check "still untracked" same "$(git -C "$A" status --porcelain)" "?? projects/demo/same.md"
  check_warns projects/demo/same.md
}

test_warning_with_an_odd_file_name() {
  local odd='projects/demo/a "b" \ é.md'
  echo b > "$B/$odd"; publish "$B" b
  echo a > "$A/$odd"
  hook pull "$A"
  check_warns 'a \"b\" \\ é.md'
}

test_pull_keeps_edits_uncommitted() {
  echo '- [B](b.md)' >> "$B/$INDEX"; echo b > "$B/projects/demo/b.md"; publish "$B" b
  echo '- [A](a.md)' >> "$A/$INDEX"; echo a > "$A/projects/demo/a.md"
  hook pull "$A"
  check "silent" same "$OUT" ""
  check "remote note arrived" test -f "$A/projects/demo/b.md"
  check "both index lines" same "$(sort "$A/$INDEX")" "$(printf -- '- [A](a.md)\n- [B](b.md)\n- [One](one.md)' | sort)"
  check "HEAD is the remote" same "$(git -C "$A" rev-parse HEAD)" "$(git -C "$B" rev-parse HEAD)"
  check "edits uncommitted" same "$(git -C "$A" status --porcelain)" "$(printf ' M %s\n?? projects/demo/a.md' "$INDEX")"
}

test_pull_when_the_same_edit_is_on_the_remote() {
  echo same > "$B/projects/demo/same.md"; publish "$B" b
  echo same > "$A/projects/demo/same.md"
  hook pull "$A"
  check "silent" same "$OUT" ""
  check "HEAD is the remote" same "$(git -C "$A" rev-parse HEAD)" "$(git -C "$B" rev-parse HEAD)"
  check "clean" same "$(git -C "$A" status --porcelain)" ""
}

test_index_keeps_both_sides() {
  printf -- '- [B](b.md)' >> "$B/$INDEX"; publish "$B" b
  printf -- '- [A](a.md)' >> "$A/$INDEX"
  hook push "$A"
  check "exit 0" same "$CODE" 0
  check "silent" same "$OUT" ""
  check "no markers" not marked "$A"
  check "one line per entry on the remote" same "$(remote_file "$INDEX" | sort)" "$(printf -- '- [A](a.md)\n- [B](b.md)\n- [One](one.md)' | sort)"
}

test_new_index_on_both_sides() {
  mkdir "$A/projects/two" "$B/projects/two"
  echo '- [B](b.md)' > "$B/projects/two/MEMORY.md"; publish "$B" b
  echo '- [A](a.md)' > "$A/projects/two/MEMORY.md"
  hook push "$A"
  check "silent" same "$OUT" ""
  check "both lines on the remote" same "$(remote_file projects/two/MEMORY.md | sort)" "$(printf -- '- [A](a.md)\n- [B](b.md)')"
}

test_index_merge_setting_of_the_user_wins() {
  echo 'MEMORY.md merge=text' > "$A/.gitattributes"
  hook push "$A"
  check "setting kept" has "$(git -C "$A" check-attr merge "$INDEX")" "merge: text"
}

test_push_conflict_is_cancelled() {
  make_note_conflict
  hook push "$A"
  check "exit 0" same "$CODE" 0
  check "no rebase left" not rebasing "$A"
  check "no markers" not marked "$A"
  check "edit committed locally" same "$(git -C "$A" show "HEAD:$NOTE")" "$(printf 'title\nbody from a')"
  check "remote note unchanged" same "$(remote_file "$NOTE")" "$(printf 'title\nbody from b')"
  check_warns "$NOTE"
  hook push "$A"
  check "a turn does not repeat the same warning" same "$OUT" ""
  hook pull "$A"
  check_warns "$NOTE"
}

test_sync_resumes_after_the_conflict_is_solved() {
  make_note_conflict
  hook push "$A"
  git -C "$A" pull -q --rebase >/dev/null 2>&1
  printf 'title\nbody from both\n' > "$A/$NOTE"
  git -C "$A" add "$NOTE"
  GIT_EDITOR=true git -C "$A" rebase --continue >/dev/null 2>&1
  hook push "$A"
  check "silent" same "$OUT" ""
  check "solved note on the remote" same "$(remote_file "$NOTE")" "$(printf 'title\nbody from both')"
}

test_rebase_of_a_person_is_left_alone() {
  make_note_conflict; save "$A" a
  git -C "$A" pull -q --rebase >/dev/null 2>&1
  local before name; before="$(git -C "$A" status; cat "$A/$NOTE")"
  for name in pull push; do
    hook "$name" "$A"
    check "$name: exit 0" same "$CODE" 0
    check "$name: rebase still there" rebasing "$A"
    check "$name: state unchanged" same "$(git -C "$A" status; cat "$A/$NOTE")" "$before"
    [ "$name" = pull ] && check_warns "rebase --continue"
  done
}

test_markers_without_a_rebase_are_not_committed() {
  make_note_conflict
  git -C "$A" stash -q; git -C "$A" pull -q; git -C "$A" stash pop >/dev/null 2>&1
  local head; head="$(git -C "$A" rev-parse HEAD)"
  hook push "$A"
  check "nothing committed" same "$(git -C "$A" rev-parse HEAD)" "$head"
  check_warns "$NOTE"
}

test_push_sends_leftover_commits() {
  echo left > "$A/projects/demo/left.md"; save "$A" left
  hook push "$A"
  check "exit 0" same "$CODE" 0
  check "commit on the remote" same "$(remote_file projects/demo/left.md)" left
}

test_first_push_without_upstream() {
  git init -q --bare "$T/empty.git"
  git -C "$A" remote remove origin
  git -C "$A" remote add origin "$T/empty.git"
  hook push "$A"
  check "silent" same "$OUT" ""
  check "pushed" same "$(git -C "$T/empty.git" rev-parse main)" "$(git -C "$A" rev-parse HEAD)"
}

# A pre-push hook lets B win the race <n> times.
lose_race() {
  cat > "$A/.git/hooks/pre-push" <<HOOK
#!/usr/bin/env bash
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
n=\$(cat "$T/races" 2>/dev/null || echo 0)
[ "\$n" -lt $1 ] || exit 0
echo \$((n + 1)) > "$T/races"
cd "$B" && echo "\$n" > "projects/demo/race\$n.md" && git add -A && git commit -q -m race && git push -q
HOOK
  chmod +x "$A/.git/hooks/pre-push"
}

test_rejected_push_is_retried() {
  lose_race 1
  echo a > "$A/projects/demo/a.md"
  hook push "$A"
  check "silent" same "$OUT" ""
  check "own note on the remote" same "$(remote_file projects/demo/a.md)" a
  check "other note on the remote" same "$(remote_file projects/demo/race0.md)" 0
}

test_rejected_push_is_retried_only_once() {
  lose_race 9
  echo a > "$A/projects/demo/a.md"
  hook push "$A"
  check "exit 0" same "$CODE" 0
  check "two attempts" same "$(cat "$T/races")" 2
  check "note committed" git -C "$A" cat-file -e HEAD:projects/demo/a.md
  check_warns push
}

test_offline() {
  local name
  mv "$T/remote.git" "$T/gone.git"
  echo a > "$A/projects/demo/a.md"
  for name in pull push; do
    hook "$name" "$A"
    check "$name: exit 0" same "$CODE" 0
    check_warns reach
  done
  check "note committed" git -C "$A" cat-file -e HEAD:projects/demo/a.md
  mv "$T/gone.git" "$T/remote.git"
  hook push "$A"
  check "sent once online" same "$(remote_file projects/demo/a.md)" a
}

test_offline_with_a_hanging_connection() {
  local name
  printf '#!/bin/sh\nexec sleep 12\n' > "$T/ssh"; chmod +x "$T/ssh"
  git -C "$A" config core.sshCommand "$T/ssh"
  git -C "$A" remote set-url origin ssh://example.invalid/remote.git
  echo a > "$A/projects/demo/a.md"
  for name in pull push; do
    hook "$name" "$A"
    check "$name: exit 0" same "$CODE" 0
    check "$name: quick (${TOOK}s)" test "$TOOK" -le 5
  done
  check "note committed" git -C "$A" cat-file -e HEAD:projects/demo/a.md
}

test_hooks_at_once() {
  local i name
  for i in 1 2 3; do echo "b$i" > "$B/projects/demo/b$i.md"; done
  echo '- [B](b.md)' >> "$B/$INDEX"; publish "$B" b
  for i in 1 2 3; do
    echo "a$i" > "$A/projects/demo/a$i.md"; echo "- [A$i](a$i.md)" >> "$A/$INDEX"
    for name in pull push; do
      ( hook "$name" "$A"; printf '%s%s\n' "$CODE" "$OUT" >> "$T/results" ) &
    done
  done
  wait
  check "all exit 0 and silent" same "$(sort -u "$T/results")" 0
  check "no rebase left" not rebasing "$A"
  check "no markers" not marked "$A"
  check "clean" same "$(git -C "$A" status --porcelain)" ""
  check "local and remote match" same "$(git -C "$A" rev-parse HEAD)" "$(git -C "$T/remote.git" rev-parse main)"
  check "all notes on the remote" same "$(git -C "$T/remote.git" ls-tree --name-only main projects/demo/ | wc -l | tr -d ' ')" 8
  check "all index lines" same "$(remote_file "$INDEX" | wc -l | tr -d ' ')" 5
}

test_killed_hook_does_not_stop_the_sync() {
  # The pre-rebase hook kills the sync hook halfway its pull.
  printf '#!/usr/bin/env bash\n[ -f "%s/pid" ] && kill -9 "$(cat "%s/pid")" && sleep 1\nexit 0\n' "$T" "$T" > "$A/.git/hooks/pre-rebase"
  chmod +x "$A/.git/hooks/pre-rebase"
  echo b > "$B/projects/demo/b.md"; publish "$B" b
  echo a > "$A/projects/demo/a.md"; save "$A" a
  bash -c 'echo $$ > "$1/pid"; CLAUDE_MEMORY_STORE="$2" exec "$HOME/.claude/hooks/memory-sync-pull.sh"' _ "$T" "$A" >/dev/null 2>&1
  rm -f "$T/pid"
  sleep 1.2
  check "store not left in a rebase" not rebasing "$A"
  hook push "$A"
  check "silent" same "$OUT" ""
  check "own note on the remote" same "$(remote_file projects/demo/a.md)" a
  check "other note arrived" test -f "$A/projects/demo/b.md"
}

test_no_store_or_no_remote() {
  hook pull "$T/none"; check "pull without a store" same "$CODE$OUT" 0
  hook push "$T/none"; check "push without a store" same "$CODE$OUT" 0
  git -C "$A" remote remove origin
  echo a > "$A/projects/demo/a.md"
  hook pull "$A"; check "pull without a remote" same "$CODE$OUT" 0
  hook push "$A"; check "push without a remote" same "$CODE$OUT" 0
  check "note committed" git -C "$A" cat-file -e HEAD:projects/demo/a.md
}

# ----------------------------------------------------------
# main
# ----------------------------------------------------------
JOBS="${JOBS:-6}"
mkdir "$ROOT/logs"

run_test() {
  FAILED=0
  setup "$1"
  "$1"
  [ "$FAILED" -eq 0 ] && : > "$ROOT/logs/$1.ok"
}

# Tests share nothing but the read-only HOME, so they run in batches.
tests="${*:-$(declare -F | sed -n 's/^declare -f \(test_.*\)/\1/p')}"
running=0
for t in $tests; do
  ( run_test "$t" ) > "$ROOT/logs/$t.log" 2>&1 &
  running=$((running + 1))
  if [ "$running" -ge "$JOBS" ]; then wait; running=0; fi
done
wait

passed=0
failed=0
for t in $tests; do
  if [ -f "$ROOT/logs/$t.ok" ]; then
    printf 'ok    %s\n' "$t"; passed=$((passed + 1))
  else
    printf 'FAIL  %s\n' "$t"; failed=$((failed + 1))
    cat "$ROOT/logs/$t.log"
  fi
done
printf '\n%d passed, %d failed in %ds\n' "$passed" "$failed" "$SECONDS"
[ "$failed" -eq 0 ]
