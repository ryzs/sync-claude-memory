# Path encoding

Claude Code derives the project directory name under `~/.claude/projects/`
from the absolute path of the project, by replacing three characters:
`/`, `_`, and `.` all become `-`. Hyphens stay as hyphens.

| Absolute path | Encoded |
|---|---|
| `/Users/alice/code/my-project` | `-Users-alice-code-my-project` |
| `/Users/bob_dev/work/api.gateway` | `-Users-bob-dev-work-api-gateway` |
| `/Users/alice/code/my_project` | `-Users-alice-code-my-project` |

The encoding is **lossy** - you cannot reliably go from encoded back to
original. Was that hyphen a `/`, `_`, `.`, or just a hyphen? You can't tell.

That is exactly why this tool exists. The username in the absolute path
varies per machine, so the encoded directory varies per machine, so you
cannot just sync `~/.claude/projects/` directly across machines.

`memory-map.toml` stores the path **relative to `$HOME`** plus a stable
project key. Each machine resolves `$HOME/<path>` itself, encodes it, and
symlinks the encoded directory's `memory/` subfolder to a shared store
keyed by the stable project name.

## Verifying encoding manually

```sh
printf '%s' "/Users/alice/code/my_project" | tr '/_.' '---'
# -> -Users-alice-code-my-project
```

## Related Claude Code bugs

- [#54066](https://github.com/anthropics/claude-code/issues/54066) - underscores in paths split memory across two `~/.claude/projects/` keys (data loss)
- [#54255](https://github.com/anthropics/claude-code/issues/54255) - path encoding scheme changed between versions, fragmenting memory
- [#53336](https://github.com/anthropics/claude-code/issues/53336) - project memory drops when session cwd differs from project root
- [#45447](https://github.com/anthropics/claude-code/issues/45447) - absolute paths in project folder names break portability
