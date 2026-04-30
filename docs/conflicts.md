# Resolving sync conflicts

Memory is stored as markdown files. Two machines writing the same memory
file between pulls produces a normal git merge conflict on the next push.

## Standard resolution

```sh
cd ~/claude-memory
git pull --rebase
# fix conflicts in projects/<key>/<file>.md
git add .
git rebase --continue
git push
```

Memory files are markdown with YAML frontmatter. The conflict is usually
whitespace, near-duplicate notes, or two parallel additions to `MEMORY.md`.
Keep both, dedupe by hand, move on.

## When the auto-push hook is mid-rebase

If `memory-sync-push.sh` ran while a rebase was in progress, it bails out
with a warning instead of pushing. Finish the rebase manually:

```sh
cd ~/claude-memory
git status                    # see what's pending
git rebase --continue         # or --abort if you want to start over
git push
```

The hook will resume on the next session Stop.

## Avoiding conflicts

- The auto pull (SessionStart) + auto push (Stop) hooks keep most workflows
  conflict-free as long as you only run one Claude session at a time.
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
