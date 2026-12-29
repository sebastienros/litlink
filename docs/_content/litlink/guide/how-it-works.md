---
title: How it works
description: Deep dive into litlink's BLAKE3 Content-Addressed Store, APFS CoW cloning, and StateIndex architecture.
---

## Architecture overview

```mermaid
flowchart TD
    W1["Main Worktree"] --> Trigger["FSEvents Watcher / litlink run / litlink sync"]
    W2["Linked Worktree A"] --> Trigger
    W3["Linked Worktree B"] --> Trigger
    Trigger --> Filter["Filter (.git/index tracked skip + min_size >= 32 KiB)"]
    Filter --> Queue["Settle & Backoff Queue (300 ms quiet window)"]
    Queue -->|"O(1) stat match"| Index["Worktree StateIndex"]
    Queue -->|"New / modified"| Hash["SIMD BLAKE3 Streaming Hasher"]
    Hash -->|"Cache miss (clone mode)"| Ingest["Reverse fclonefileat -> .git/litlink/blobs/ (no worktree swap!)"]
    Hash -->|"Cache hit"| Swap["Sibling .litlink.tmp clone + restore mode & mtime + atomic rename()"]
    Swap --> Index
```

## Why APFS CoW clones beat symlinks for `dotnet build`

Naively replacing compiled `.dll` and `.pdb` outputs with POSIX symlinks breaks real-world `.NET` workflows in two critical ways:

1. **In-place overwrites (`EACCES` or corruption):** Compilers like `csc` often open existing output files with `O_WRONLY | O_CREAT | O_TRUNC`, which follows symlinks. If the cached blob is read-only (`0444`), `dotnet build` fails with `UnauthorizedAccessException`. If it is writable, rebuilding in one worktree silently corrupts every other worktree.
2. **Broken MSBuild incremental builds:** `stat()` follows symlinks, so all worktrees see the cached blob's `mtime`. When Worktree B produces identical bytes for an assembly, its timestamp jumps backwards to Worktree A's build time, breaking MSBuild up-to-date checks.

**Copy-on-Write clones (`fclonefileat` on macOS APFS, `FICLONE` on Linux Btrfs/XFS)** eliminate both problems while delivering the same zero-extra-block disk savings:

| Property | Symlinks (`--mode symlink`) | Hardlinks (`--mode hardlink`) | CoW Clones (`--mode auto` / `clone`) |
| --- | --- | --- | --- |
| Extra data blocks on disk | None | None | **None** (shared physical extents) |
| In-place overwrite by `csc` / IDE | Fails `EACCES` on `0444` | Fails `EACCES` on `0444` | **100% transparent** (kernel CoW splits changed blocks) |
| Independent `mtime` per worktree | No (target `mtime`) | No (shared inode) | **Yes** (exact `mtime` restored via `utimensat`) |
| `git status` cleanliness | `typechange` if tracked | Clean | **Clean** (ordinary regular file) |
| Cross-volume caches | **Yes** | Same volume only | Same volume (`auto` falls back automatically) |

:::tip[Verifying physical block sharing on macOS]
Run `litlink verify` on APFS: in addition to re-hashing every blob with BLAKE3, `litlink` calls `fcntl(F_LOG2PHYS)` on every tracked worktree file and its cached blob to prove they point to the exact same physical SSD byte offset.
:::

## Zero-replacement cache misses

When a worktree produces a file hash not yet present in `.git/litlink/blobs/`, `litlink` in `clone` mode clones **from** the worktree file **into** `.git/litlink/tmp/` using `fclonefileat`, marks the cache copy `0444` (or `0555` if executable), and atomically renames it into `.git/litlink/blobs/<xx>/<blake3>`.

Because both files already share the same APFS extents, **the original worktree file is never replaced, renamed, or re-scanned by antivirus**.

## Self-echo suppression (`StateIndex`)

Because a CoW clone gets a fresh inode when swapped onto a worktree path, `rename()` triggers a follow-up `FSEvents` notification. Immediately after swapping, `litlink` records the post-swap `(dev, inode, size, mtime_ns, ctime_ns, blake3)` tuple in `<cache>/state/<worktree-id>.idx`.

When the kernel echo arrives milliseconds later, `lstat()` matches the `StateIndex` entry and is skipped in O(1) without opening or hashing the file again.

## Cache layout

```text
<cache_dir>/
├── config.toml          # Cache defaults (mode, min_size, settle_ms)
├── worktrees.toml       # Registered worktrees sharing this cache
├── blobs/
│   └── 9a/
│       └── 9a4f7c...    # Immutable 0444 content blob (no executable extension)
├── state/
│   └── <wt-id>.idx      # Per-worktree stat snapshot index
├── tmp/                 # Atomic ingestion staging (auto-cleaned on startup & gc)
├── daemon.lock          # Exclusive lock preventing duplicate daemons
├── daemon.pid           # Active watcher daemon PID
└── daemon.log           # Background daemon log
```
