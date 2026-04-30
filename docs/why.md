# Why this tool exists

Claude Code keeps per-project memory under
`~/.claude/projects/<encoded-absolute-path>/memory/`. The encoded path
embeds your absolute project location, which embeds your username.

That makes `~/.claude/projects/` not portable across machines:

- `/Users/alice/code/my-project` -> `-Users-alice-code-my-project`
- `/Users/bob/code/my-project`   -> `-Users-bob-code-my-project`

Same project. Different directory. So you can't just symlink
`~/.claude/projects/` into Dropbox / iCloud / a dotfiles repo and call it
done. The encoded folder name only matches on the machine that produced it.

This tool decouples the **stable project identity** (a key like `my-project`)
from the **per-machine encoded path**, and uses symlinks so Claude Code
keeps reading and writing in its native location while the actual content
lives in one shared, portable git repo.

## The bigger problem

There is active demand for cross-machine Claude Code workflows that the
official tool does not yet solve:

| Issue | Ask |
|---|---|
| [#22648](https://github.com/anthropics/claude-code/issues/22648) | Account-level settings sync across devices |
| [#44659](https://github.com/anthropics/claude-code/issues/44659) | `/export-profile` and `/import-profile` commands bundling all config |
| [#45447](https://github.com/anthropics/claude-code/issues/45447) | Home-relative paths instead of absolute paths in project folder names |
| [#49657](https://github.com/anthropics/claude-code/issues/49657) | Multi-device chat and progress sync |
| [#51816](https://github.com/anthropics/claude-code/issues/51816) | Cross-device sync, "one assistant, two screens" |

And path-encoding bugs:

| Issue | Problem |
|---|---|
| [#54066](https://github.com/anthropics/claude-code/issues/54066) | Underscores split memory across two keys (data loss) |
| [#54255](https://github.com/anthropics/claude-code/issues/54255) | Encoding scheme changed between versions, fragmenting memory |
| [#53336](https://github.com/anthropics/claude-code/issues/53336) | Memory drops when session cwd differs from project root |

This tool is a narrow, purpose-built workaround for one slice: the
per-project memory directory. It does not try to sync conversation history,
plans, hooks, or settings.

## How it differs from `thedotmack/claude-mem`

`claude-mem` is an in-session memory persistence plugin for a single machine.
It uses tree-sitter to enrich what Claude remembers within and across
sessions on one device.

`sync-claude-memory` is a cross-machine sync layer for the per-project
memory directory. It is layer-agnostic - works alongside `claude-mem`,
or alone with vanilla Claude Code.

Different problem. Different layer. They are complementary, not competitive.
