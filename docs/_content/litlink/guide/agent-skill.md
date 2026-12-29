---
title: Agent skill & plugin
description: Register the litlink plugin in Antigravity, Claude Code, Cursor, and other AI coding agents.
---

AI coding agents frequently spin up multiple parallel Git worktrees to work on features, PR reviews, and experiments simultaneously. Without deduplication, 5–10 agent worktrees can quickly consume tens of gigabytes of identical `bin/` and `obj/` build outputs.

The `sebastienros/litlink` repository ships directly as a **multi-agent plugin** containing the [`litlink` skill](https://github.com/sebastienros/litlink/blob/main/skills/litlink/SKILL.md), teaching agents how to:

1. Detect whether `litlink` is installed, and acquire the SHA-256-verified binary from GitHub Releases for macOS, Linux, or Windows if missing.
2. Initialize a local gitignored cache (`litlink init`) or custom cache.
3. Run `litlink watch --all-worktrees --daemon` or wrap builds with `litlink run -- dotnet build`.
4. Verify savings (`litlink stats`), check integrity (`litlink verify`), and garbage-collect deleted worktrees (`litlink gc`).

## Plugin manifests included in the repository

| Manifest | Supported Agents |
| --- | --- |
| `plugin.json` + `skills/litlink/SKILL.md` | Antigravity |
| `.claude-plugin/plugin.json` & `.claude-plugin/marketplace.json` | Claude Code |
| `.plugin/plugin.json` + `skills/litlink/SKILL.md` | OpenCode, Copilot CLI, Cursor & generic plugin loaders |

## Registering the plugin

### Antigravity

Clone or copy the plugin bundle into `~/.gemini/config/plugins/litlink/`:

```sh
git clone --depth 1 https://github.com/sebastienros/litlink.git /tmp/litlink-plugin
mkdir -p ~/.gemini/config/plugins/litlink/skills/litlink ~/.gemini/config/plugins/litlink/assets
cp /tmp/litlink-plugin/plugin.json ~/.gemini/config/plugins/litlink/
cp /tmp/litlink-plugin/assets/logo.svg ~/.gemini/config/plugins/litlink/assets/
cp /tmp/litlink-plugin/skills/litlink/SKILL.md ~/.gemini/config/plugins/litlink/skills/litlink/
cp /tmp/litlink-plugin/README.md ~/.gemini/config/plugins/litlink/
rm -rf /tmp/litlink-plugin
```

### Claude Code

Register the repository marketplace and install the `litlink` plugin:

```sh
claude plugin marketplace add sebastienros/litlink
claude plugin install litlink@litlink
```

### Standalone skill (any `SKILL.md`-compatible agent)

Copy `skills/litlink/SKILL.md` directly into your agent's global or project skills folder (e.g., `~/.agents/skills/litlink/SKILL.md`):

```sh
mkdir -p ~/.agents/skills/litlink
curl -fsSL https://raw.githubusercontent.com/sebastienros/litlink/main/skills/litlink/SKILL.md \
  -o ~/.agents/skills/litlink/SKILL.md
```
