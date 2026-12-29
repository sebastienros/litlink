---
title: Defender & concurrency safety
description: How litlink avoids conflicts with Microsoft Defender, antivirus scanners, and concurrent compilers.
---

Corporate workstations running **Microsoft Defender for Endpoint** (`wdavdaemon` / `wdavdaemon_enterprise` on macOS, `MsMpEng.exe` on Windows) inspect freshly compiled `.dll`, `.exe`, and native binaries immediately after a build writes them—often holding open file handles during scanning.

`litlink` is explicitly engineered and tested locally against active Microsoft Defender so builds never fail and files are never corrupted.

## Five layers of safety

### 1. Zero `ENOENT` window (atomic sibling swap)

`litlink` **never** calls `unlink(target)` followed by creating a link. Instead, every replacement is staged into a hidden sibling temp file `<dir>/.litlink.tmp.<pid>.<seq>` in the same directory and published with a single atomic `rename(2)`.

- Concurrent build workers never see a missing file.
- If Defender holds an open read descriptor to the old inode while scanning it, POSIX atomic `rename` succeeds immediately; Defender finishes scanning its open inode intact and the OS reclaims the old blocks when Defender closes the descriptor.

### 2. Three-point TOCTOU protection for active writers

Before replacing a file, `litlink` verifies that `(dev, inode, size, mtime_ns, ctime_ns)` is identical at three checkpoints:

1. Initial `lstat(path)` vs `fstat(fd)` after opening `O_RDONLY | O_NOFOLLOW`.
2. Post-hash `fstat(fd)` and `lstat(path)` after streaming BLAKE3.
3. Final `lstat(path)` immediately before `rename(sibling_tmp, path)`.

If a compiler or editor modifies the file at any point during hashing or staging, `litlink` immediately aborts the swap, removes `.litlink.tmp.*`, and reschedules the path—guaranteeing an active writer's output is never truncated or overwritten.

### 3. Quiet settle window

In `watch` and `run` modes, modified paths enter a per-path settle queue (`--settle-ms 300` by default). Rapid bursts of writes reset the path's timer so `litlink` only hashes and swaps once writes quiet down.

### 4. Bounded exponential backoff on transient locks

If Defender or another external process temporarily blocks access (`EACCES`, `EPERM`, `EBUSY`, `EAGAIN`, `ETXTBSY`, or Windows `ERROR_SHARING_VIOLATION` / `ERROR_LOCK_VIOLATION`):

- `litlink` cleans up any staging temp file immediately (`defer`).
- The path is retried with exponential backoff (`100ms → 300ms → 900ms → 2500ms`, configurable via `max_retries`).
- If still locked after all retries, `litlink` increments `deferred_busy` and moves on cleanly without crashing or disturbing the build.

### 5. Reduced antivirus scan churn

- On cache misses in `clone` mode, `litlink` reverse-clones the file into `.git/litlink/blobs/` without renaming or rewriting the worktree file.
- Cached blobs have no executable extension (`.dll` / `.exe` / `.dylib`) and are stored read-only (`0444`).
- `.litlink.tmp.*` and `<cache_dir>` are excluded from the watcher to guarantee zero feedback loops.

## Automated adversarial verification

`scripts/e2e_verify.sh` in the repository verifies all of these guarantees on real APFS with Microsoft Defender active:

- Real multi-project `dotnet build` + incremental `CoreCompile` skip + CoW edit/rebuild isolation.
- External process holding `O_RDONLY` file descriptors open across atomic clone swaps.
- Slow multi-chunk concurrent writer racing against the live watcher.
- Temporary `chmod 0555` directory lock forcing `EACCES` during settle and verifying automatic recovery after permissions return.
