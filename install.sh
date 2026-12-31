#!/usr/bin/env bash
# Installer for sync-claude-memory.
#
# What it does:
#   1. Symlinks bin/sync-claude-memory -> ~/.local/bin/sync-claude-memory
#   2. Symlinks the pull and push hooks -> ~/.claude/hooks/
#   3. If $CLAUDE_MEMORY_STORE (default ~/claude-memory) doesn't exist,
#      offers to scaffold an empty store with a starter memory-map.toml
#   4. Prints the settings.json snippet to wire up the hooks (does NOT
#      edit your settings.json - paste it yourself)
#
# Re-runnable. Existing correct symlinks are skipped. Existing files
# get a `.backup-<timestamp>` sibling before being replaced.

set -euo pipefail

# Resolve the repo directory. When invoked via `curl ... | bash` there is
# no script file on disk, so $0 is "bash" or "/dev/stdin" and dirname gives
# us nonsense. Detect that case by checking for bin/sync-claude-memory next
# to us, and bootstrap by cloning the repo and re-execing.
REPO_URL="${SYNC_CLAUDE_MEMORY_REPO:-https://github.com/ryzs/sync-claude-memory.git}"
DEFAULT_CLONE_DIR="$HOME/sync-claude-memory"

bootstrap_from_curl() {
  local clone_dir="${SYNC_CLAUDE_MEMORY_DIR:-$DEFAULT_CLONE_DIR}"
  printf "  [\033[34m..\033[0m] running via curl | bash - cloning %s -> %s\n" "$REPO_URL" "${clone_dir/#$HOME/~}"

  if [ -d "$clone_dir/.git" ]; then
    /usr/bin/git -C "$clone_dir" pull --quiet --ff-only || true
  elif [ -e "$clone_dir" ]; then
    printf "  [\033[31m!!\033[0m] %s exists and is not a git checkout - aborting bootstrap\n" "$clone_dir"
    exit 1
  else
    /usr/bin/git clone --quiet --depth 1 "$REPO_URL" "$clone_dir"
  fi

  exec /usr/bin/env bash "$clone_dir/install.sh" "$@"
}

# $0 in a curl | bash run is typically "bash" or "/dev/stdin"; in either
# case there's no install.sh on disk to dirname. The robust check is
# whether bin/sync-claude-memory sits next to us.
SCRIPT_DIR_GUESS="$(cd "$(/usr/bin/dirname -- "${BASH_SOURCE[0]:-$0}" 2>/dev/null || echo .)" 2>/dev/null && pwd -P || true)"
if [ -z "$SCRIPT_DIR_GUESS" ] || [ ! -f "$SCRIPT_DIR_GUESS/bin/sync-claude-memory" ]; then
  bootstrap_from_curl "$@"
fi

REPO_DIR="$SCRIPT_DIR_GUESS"
TS="$(date +%Y%m%d-%H%M%S)"
STORE="${CLAUDE_MEMORY_STORE:-$HOME/claude-memory}"
BIN_DIR="$HOME/.local/bin"
HOOKS_DIR="$HOME/.claude/hooks"

info()    { printf "  [\033[34m..\033[0m] %s\n" "$1"; }
ok()      { printf "  [\033[32mOK\033[0m] %s\n" "$1"; }
warn()    { printf "  [\033[33m!!\033[0m] %s\n" "$1"; }

link_one() {
  local src="$1"
  local dst="$2"
  /bin/mkdir -p "$(dirname "$dst")"

  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
    ok "already linked: ${dst/#$HOME/~}"
    return
  fi
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    local backup="${dst}.backup-${TS}"
    warn "backing up ${dst/#$HOME/~} -> ${backup/#$HOME/~}"
    /bin/mv "$dst" "$backup"
  fi
  /bin/ln -s "$src" "$dst"
  ok "linked: ${dst/#$HOME/~} -> ${src/#$HOME/~}"
}

# 1. CLI binary
/bin/chmod +x "$REPO_DIR/bin/sync-claude-memory"
link_one "$REPO_DIR/bin/sync-claude-memory" "$BIN_DIR/sync-claude-memory"

# 2. Hooks
/bin/chmod +x "$REPO_DIR/hooks"/*.sh
link_one "$REPO_DIR/hooks/memory-sync-pull.sh" "$HOOKS_DIR/memory-sync-pull.sh"
link_one "$REPO_DIR/hooks/memory-sync-push.sh" "$HOOKS_DIR/memory-sync-push.sh"

# 3. Memory store scaffold
if [ ! -d "$STORE" ]; then
  printf "\n"
  warn "memory store not found at ${STORE/#$HOME/~}"
  printf "  Scaffold an empty git-backed store there now? [y/N] "
  read -r reply
  if [ "$reply" = "y" ] || [ "$reply" = "Y" ]; then
    /bin/mkdir -p "$STORE/projects"
    /usr/bin/git -C "$STORE" init -q
    /bin/cp "$REPO_DIR/examples/memory-map.toml.example" "$STORE/memory-map.toml"
    /bin/cp "$REPO_DIR/examples/.gitignore.example" "$STORE/.gitignore"
    ok "scaffolded ${STORE/#$HOME/~}"
    info "    edit ${STORE/#$HOME/~}/memory-map.toml to add your projects"
    info "    then (optionally) add a private remote:"
    info "    git -C ${STORE/#$HOME/~} remote add origin <your-private-repo-url>"
  else
    info "skipping scaffold - create $STORE yourself when ready"
  fi
fi

# 4. Settings snippet
printf "\n"
ok "install complete"
printf "\n"
info "Add the following to ~/.claude/settings.json under \"hooks\" to enable auto pull/push:"
cat <<'JSON'

  "hooks": {
    "SessionStart": [
      { "hooks": [ { "type": "command", "command": "~/.claude/hooks/memory-sync-pull.sh" } ] }
    ],
    "Stop": [
      { "hooks": [ { "type": "command", "command": "~/.claude/hooks/memory-sync-push.sh" } ] }
    ]
  }

JSON
info "Make sure $BIN_DIR is on your PATH."
info "Then run:  sync-claude-memory"
