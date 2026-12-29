---
title: Introduction
description: Why litlink exists and how it eliminates build-artifact duplication across Git worktrees.
---

Git worktrees let you check out multiple branches simultaneously (or run parallel AI coding agents across isolated workspaces) while sharing one `.git` object database.

However, **build outputs are not shared**. Every worktree running `dotnet build`, `cargo build`, or `npm install` recreates gigabytes of identical `.dll`, `.pdb`, native host, and package files on disk.

**litlink** solves this transparently:

- **Zero-copy APFS & reflink deduplication (`--mode auto`)**: On macOS APFS (`fclonefileat`) and Linux Btrfs/XFS (`FICLONE`), identical files share the exact same physical storage blocks while remaining normal files with independent `mtime`s and copy-on-write safety.
- **Native background interception**: `litlink watch --all-worktrees --daemon` uses macOS `FSEvents`, Linux `inotify`, or Windows `ReadDirectoryChangesExW` to deduplicate newly created build artifacts automatically—including worktrees added later via `git worktree add`.
- **Smart filtering by default**: Reads `.git/index` directly in pure Blood (zero `git` subprocesses) to skip tracked source files and files smaller than `32 KiB`, avoiding churn on code edits while capturing nearly all build storage.
- **Built for real antivirus**: Designed and verified against active Microsoft Defender (`wdavdaemon`), using atomic temp-sibling swaps, TOCTOU guards, and exponential backoff on transient locks.
- **Fast and tiny**: Written in [Blood](https://github.com/anomalyco/blood) — a `1.6 MB` native binary with `~2.1 MiB` peak RSS, zero garbage collection, and SIMD BLAKE3 hashing.

## Next steps

- [Getting started](/litlink/guide/getting-started/) — install `litlink` and run your first deduplicated build in 2 minutes.
- [How it works](/litlink/guide/how-it-works/) — understand APFS CoW clones vs. symlinks/hardlinks, BLAKE3 CAS layout, and `F_LOG2PHYS` verification.
- [Defender & concurrency safety](/litlink/guide/defender-and-safety/) — see how `litlink` stays safe alongside Microsoft Defender and active compilers.
- [Agent skill & plugin](/litlink/guide/agent-skill/) — register `litlink` in Antigravity, Claude Code, or Cursor so coding agents use it automatically.
