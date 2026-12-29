---
title: Custom caches & filtering
description: Configure local per-repository caches, shared multi-repo caches, size thresholds, and glob rules.
---

## Default local repository cache

When you run `litlink init` inside a Git repository or linked worktree, `litlink`:

1. Uses pure-Blood `pkg/git` discovery to locate `<common_dir>` (the shared `.git` directory of the main repository).
2. Defaults the cache directory to `<common_dir>/litlink` (i.e. `<main-repo>/.git/litlink`).
3. Because the cache lives inside `.git/`, it is naturally ignored by Git, automatically shared across all worktrees, and **immune to `git clean -fdx`**.

Every linked worktree of that repository automatically resolves to the exact same `<common_dir>/litlink` cache without extra flags. If you instead specify a custom cache inside the working tree (e.g. `litlink init --cache .litlink-cache`), `litlink` automatically adds it to `<common_dir>/info/exclude`.

## Creating custom caches

You can create custom caches anywhere—for example, a dedicated cache folder inside a repo, or a shared cache spanning multiple repositories on the same APFS/Btrfs/XFS volume:

```sh
# Create an explicit custom cache
litlink cache create ~/caches/dotnet-shared --mode auto --min-size 32KB

# Bind a repository to that cache (writes .litlink.toml in the main repo root)
cd /path/to/repo-a
litlink init --cache ~/caches/dotnet-shared

# Or pass --cache ad-hoc on any command
litlink sync --all-worktrees --cache ~/caches/dotnet-shared
```

You can also set `LITLINK_CACHE=/path/to/cache` in your shell or CI environment.

:::note[Same-volume requirement for APFS CoW clones]
APFS `clonefile` and Linux `FICLONE` require the cache and the worktrees to live on the same volume/mount. If you place a custom cache on a separate volume, `--mode auto` automatically falls back to `--mode symlink`.
:::

## Filtering to avoid churn

By default, `litlink` skips:

- **All Git-tracked files** (`skip_tracked = true`), loaded directly from `.git/index` in milliseconds. This keeps source code edits completely untouched and prevents needless hashing churn.
- **Files smaller than `32 KiB`** (`min_size = 32768`), skipping tiny marker, props, and JSON files while deduplicating >95% of build disk usage (`.dll`, `.pdb`, native apphosts, `.wasm`, `.node`, `.rlib`, `.a`, packages).
- **Internal paths**: `.git/`, `<cache_dir>`, `.litlink.toml`, `.litlink.tmp.*`, and default exclude globs (`**/*.log`, `**/*.tmp`, `**/.DS_Store`).

### Customizing with `.litlink.toml`

Place a `.litlink.toml` file in the main repository root (or per worktree):

```toml
cache_dir = ".git/litlink"
mode = "auto"
min_size = "16KB"
skip_tracked = true
settle_ms = 300
include = ["**/bin/**", "**/obj/**", "**/artifacts/**"]
exclude = ["**/*.log", "**/*.tmp", "**/*.cache"]
```

To also deduplicate large tracked binary assets (such as `.png`, `.onnx`, or test fixtures), pass `--all-files` or set `skip_tracked = false`.
