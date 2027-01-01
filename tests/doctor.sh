#!/usr/bin/env bash
# Runs doctor against a temporary store.
#
# Usage: tests/doctor.sh

set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/memory-doctor-test.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT

passed=0
failed=0

# doctor_on <name> <cloned|missing>: reads the index from stdin, sets OUT and CODE.
doctor_on() {
  export HOME="$ROOT/$1" CLAUDE_MEMORY_STORE="$ROOT/$1/store"
  mkdir -p "$CLAUDE_MEMORY_STORE/projects/demo"
  cat > "$CLAUDE_MEMORY_STORE/projects/demo/MEMORY.md"
  printf '[demo]\npath = "code/demo"\n' > "$CLAUDE_MEMORY_STORE/memory-map.toml"
  [ "$2" = missing ] || mkdir -p "$HOME/code/demo"
  "$REPO_DIR/bin/sync-claude-memory" sync >/dev/null
  OUT="$("$REPO_DIR/bin/sync-claude-memory" doctor 2>&1)"
  CODE=$?
}

has() { case "$OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
lacks() { ! has "$1"; }
exits() { [ "$CODE" -eq "$1" ]; }

check() {
  local label="$1"; shift
  if "$@"; then
    printf 'ok    %s\n' "$label"; passed=$((passed + 1))
  else
    printf 'FAIL  %s\n%s\n' "$label" "$OUT"; failed=$((failed + 1))
  fi
}

doctor_on repeated cloned <<'EOF'
# Index
- [One](one.md) - old
- [Two](two.md) - only once
- [One, renamed](one.md) - new
EOF
check "a repeated note is listed with its lines" has "MEMORY.md lists one.md more than once (lines 2, 4)"
check "a note listed once is not reported" lacks "lists two.md"
check "a repeated note is counted as a warning" has "doctor: 1 warning(s)"
check "a repeated note does not fail doctor" exits 0

doctor_on cross_reference cloned <<'EOF'
- [One](one.md) - see [Two](two.md)
- [Two](two.md) - see [One](one.md)
Read [One](one.md) first.
EOF
check "links outside the entry itself are not repeats" has "all checks passed"

doctor_on not_cloned missing <<'EOF'
- [One](one.md)
- [One](one.md)
EOF
check "the index of a project that is not cloned is checked" has "lists one.md more than once (lines 1, 2)"
check "a project that is not cloned still fails doctor" exits 1

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
