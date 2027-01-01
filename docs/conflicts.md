# Resolving sync conflicts

Memory is stored as markdown files. Two machines changing the same lines of a
note between syncs produces a git conflict.

## What the hooks do

- Both hooks pull in a temporary worktree inside `.git` and update your notes
  only when the result is clean. On a conflict nothing changes: local commits
  and uncommitted edits stay, and no conflict markers reach your notes.
- Claude Code shows a `[memory-sync]` warning with the conflicting files and
  the commands to fix it. It comes back at every session start until the
  conflict is solved. During a session it shows once, not after every turn.
- Until then the push hook keeps committing locally, but pushes nothing.
- A rebase or merge that you started yourself is never touched. The hooks
  pause and remind you to finish it.

## Standard resolution

```sh
cd ~/claude-memory
git add -A && git commit -m "memory: local edits"   # only with uncommitted edits
git pull --rebase
# fix conflicts in projects/<key>/<file>.md
git add -A && git rebase --continue
git push
```

To start over, run `git rebase --abort`. The hooks resume by themselves once
the rebase is finished.

## MEMORY.md

Each new note adds a line at the end of `MEMORY.md`, so two machines would
conflict there often. The hooks set `merge=union` for this file only: git keeps
the lines of both sides. If both sides edited the same line you get both
versions, and a line removed next to an edit can come back. `sync-claude-memory
doctor` lists notes that appear more than once, with their line numbers. Remove
the extra one by hand.

The setting lives in `.git/info/attributes` of the store. Each hook adds it
when it is missing, so existing stores get it on every machine without a manual
step. A committed `.gitattributes` would only help a machine after it pulled
that commit, and that pull can be the one that conflicts. If your store sets
its own `merge` value for `MEMORY.md` in `.gitattributes`, the hooks keep it.

## Avoiding conflicts

- The hooks pull at session start and before each push, which keeps most
  workflows conflict-free. Several sessions on one machine take turns.
- Conflicts are likeliest when you switch machines mid-task and Claude
  writes to the same memory file from two sides.
- For high-frequency multi-machine work, consider Syncthing for the
  `~/claude-memory/projects/` directory instead of git, with git only for
  versioning the `memory-map.toml` and the README.

## What's safe to delete

| You delete | Effect |
|---|---|
| A whole `projects/<key>/` directory | That project's memory is gone permanently. The symlink on each machine becomes a broken link until next sync (which recreates an empty dir). |
| `MEMORY.md` inside a project | Claude rebuilds the index next time it writes a memory entry. |
| Individual `*.md` notes | Claude simply lacks that piece of context next time. |
