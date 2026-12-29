---
title: CLI reference
description: Complete reference for every litlink subcommand and flag.
---

```text
litlink <command> [options]
```

## `litlink init`

Initializes a local repo cache (default `<common-dir>/litlink`, i.e. `.git/litlink`, which is immune to `git clean -fdx`), registers the current worktree, and probes filesystem CoW support. If a custom `--cache` path sits inside the working tree outside `.git/`, it is automatically added to `<common_dir>/info/exclude`.

```sh
litlink init [dir] [--cache <dir>] [--mode auto|clone|hardlink|symlink] [--min-size 32KB] [--settle-ms 300] [--all-files] [--write-config]
```

- `--write-config`: Writes `.litlink.toml` into the main repository root (automatically written when `--cache` is explicitly specified).

## `litlink cache`

Creates or inspects standalone custom caches.

```sh
litlink cache create <dir> [--mode auto|clone|hardlink|symlink] [--min-size 32KB] [--all-files]
litlink cache info [--cache <dir>] [--json]
```

## `litlink sync`

Scans worktrees in parallel across worker threads (including hidden and gitignored directories like `bin/` and `obj/`, while pruning `.git/`, `<cache_dir>`, and nested worktrees like `.claude/worktrees/*`) and deduplicates eligible files. When run inside a Git repository with no explicit paths, it syncs **all linked Git worktrees** by default.

```sh
litlink sync [path...] [--cache <dir>] [--mode <mode>] [--min-size <size>] [--all-files] [--all-worktrees] [--current] [--jobs <N>] [--skip-singletons] [--dry-run] [--json] [--quiet]
```

- `--all-worktrees`: Sync all linked Git worktrees (implicit when no explicit `[path...]` is given).
- `--current`: Sync only the current worktree (equivalent to `litlink sync .`).
- `--jobs, -j <N>`: Number of parallel worker threads (default: auto, up to 12).
- `--skip-singletons`: Skip hashing unique-size (and large unique head+tail prefix) files absent from cache.
- Shows a live TTY progress spinner (`stderr`, suppressed with `--quiet` or `--json`) and per-worktree completion lines when syncing multiple worktrees.

Alias: `litlink dedup`.

## `litlink unsync`

Detaches one or more worktrees from the cache: materializes any symlinks and hardlinks (and optionally APFS/reflink CoW clones when `--materialize` is passed) back into standalone writable regular files via atomic sibling replacement, removes `<cache>/state/<worktree-id>.idx`, and unregisters the worktree from `worktrees.toml`.

```sh
litlink unsync [path...] [--cache <dir>] [--all-worktrees] [--materialize] [--gc] [--dry-run] [--json] [--quiet]
```

- `--all-worktrees`: Unsync all linked Git worktrees of the current repository.
- `--materialize`: Force full byte copies for APFS/reflink CoW clones too (by default CoW clones are detached in place without copying bytes since they are already independent files).
- `--gc`: Immediately run garbage collection after unsyncing to reclaim now-unreferenced blobs.
- Alias: `litlink unlink`.

## `litlink watch`

Runs the native OS recursive filesystem watcher (`FSEvents` on macOS, `inotify` on Linux, `ReadDirectoryChangesExW` on Windows).

```sh
# Foreground watcher across all worktrees
litlink watch --all-worktrees

# Detached background daemon
litlink watch --all-worktrees --daemon
litlink watch --status
litlink watch --stop
```

Options:
- `--all-worktrees`: Watches all existing linked worktrees plus `<common_dir>/worktrees/` to auto-attach newly created worktrees and automatically run `gc` whenever a worktree is removed (implicit when no explicit `[path...]` is given).
- `--current`: Watch only the current worktree (equivalent to `litlink watch .`).
- `--no-initial-sync`: Skip the initial deduplication pass at startup.
- `--settle-ms <duration>`: Quiet delay before hashing/swapping a modified file (default `300ms`).
- `--daemon`: Detach into a background process with exclusive `<cache>/daemon.lock`, PID file `<cache>/daemon.pid`, and log `<cache>/daemon.log`.
- `--status`: Prints daemon running state, PID, cache path, and log path (exit `0` if running, `1` if stopped).
- `--stop`: Sends `SIGTERM` to the active daemon and waits for clean shutdown and `StateIndex` flush.
- `--verbose` / `-v`: Also log each individual deduplicated or cached file path in addition to the periodic `[HH:MM:SS]` activity summaries.

## `litlink run`

Wraps a command with live FSEvents interception during execution and a guaranteed final flush/dedup pass on exit. Exits with the wrapped command's exact exit code.

```sh
litlink run [--cache <dir>] [--mode <mode>] [--min-size <size>] [--after-only] [--quiet] -- <command> [args...]
```

- `--after-only`: Buffers dirty paths during execution and performs all deduplication only after `<command>` exits.

## `litlink stats`

Reports cache blob count, physical storage used, live worktrees, total logical bytes deduplicated, and estimated disk space saved.

```sh
litlink stats [--cache <dir>] [--json]
```

Alias: `litlink status`.

## `litlink verify`

Re-hashes every blob in `<cache>/blobs/` with BLAKE3 to detect corruption, and verifies that registered worktree files share physical storage with their cache blobs (`F_LOG2PHYS` on APFS, inode match for hardlinks, target match for symlinks).

```sh
litlink verify [--cache <dir>]
```

Exits with `1` if any blob is corrupt.

## `litlink gc`

Prunes deleted worktrees from `worktrees.toml` and removes unreferenced blobs from `<cache>/blobs/` (plus stale `tmp/` staging files).

```sh
litlink gc [--cache <dir>] [--max-age 0ms] [--dry-run]
```

- `--max-age <duration>`: Preserve recently created unreferenced blobs younger than this grace window (e.g. `7d`, `24h`).
