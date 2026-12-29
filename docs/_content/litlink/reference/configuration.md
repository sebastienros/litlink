---
title: Configuration reference
description: Schema for .litlink.toml, environment variables, resolution precedence, and exit codes.
---

## Configuration precedence

Settings are merged in order from lowest to highest priority:

1. Built-in defaults
2. `<cache_dir>/config.toml`
3. `<main-repo>/.litlink.toml`
4. `<worktree-root>/.litlink.toml`
5. Environment variable `LITLINK_CACHE` (overrides `cache_dir`)
6. Explicit CLI flags (`--cache`, `--mode`, `--min-size`, `--all-files`, `--settle-ms`)

Relative `cache_dir` paths are resolved against `<main-repo>` when inside a Git repository, or the target directory otherwise.

## `.litlink.toml` schema

```toml
# Relative to main repo root, or absolute path.
# Default: "<common-dir>/litlink" (.git/litlink) inside a Git repo, or "~/.cache/litlink/default" outside Git.
cache_dir = ".git/litlink"

# Linking strategy: "auto" | "clone" | "hardlink" | "symlink"
mode = "auto"

# Minimum file size to deduplicate (integer bytes or string like "16KB", "32KB", "1MiB", "0").
min_size = 32768

# Skip files present in .git/index (source code). Set false to include tracked files.
skip_tracked = true

# Quiet delay after last filesystem event before hashing & swapping (ms or duration string like "300ms", "1s").
settle_ms = 300

# Maximum exponential-backoff retries on transient busy/lock/antivirus errors (100ms, 300ms, 900ms, 2500ms).
max_retries = 4

# Optional allowlist of gitignore-style globs. Empty means all non-excluded files are eligible.
include = []

# Gitignore-style globs always excluded from deduplication.
exclude = ["**/*.log", "**/*.tmp", "**/.DS_Store"]
```

## Environment variables

| Variable | Effect |
| --- | --- |
| `LITLINK_CACHE` | Overrides `cache_dir` from config files (still overridden by `--cache`) |
| `LITLINK_INSTALL_DIR` | Custom install root used by `install.sh` / `install.ps1` |

## Size & duration syntax

- **Sizes:** bare integer bytes (`32768`), or suffix `B`, `K`/`KB`/`KiB` (1024), `M`/`MB`/`MiB` ($1024^2$), `G`/`GB`/`GiB` ($1024^3$), case-insensitive.
- **Durations:** bare integer milliseconds (`300`), or suffix `ms`, `s`/`sec`, `m`/`min`, `h`/`hr`, `d`/`day`, case-insensitive.

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | Success (or wrapped command exited `0` in `litlink run`) |
| `1` | Runtime I/O error, verification corruption detected, or daemon stopped (`watch --status`) |
| `2` | Invalid CLI usage or configuration error |
| `<N>` | In `litlink run`, exact exit code of the wrapped command (`128 + sig` if terminated by signal) |
