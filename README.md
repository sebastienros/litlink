# litlink

[![Build](https://github.com/sebastienros/litlink/actions/workflows/build.yml/badge.svg)](https://github.com/sebastienros/litlink/actions/workflows/build.yml)
[![Release](https://img.shields.io/github/v/release/sebastienros/litlink)](https://github.com/sebastienros/litlink/releases/latest)
[![Docs](https://github.com/sebastienros/litlink/actions/workflows/docs.yml/badge.svg)](https://sebastienros.github.io/litlink/)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

A fast, low-memory CLI tool and background filesystem watcher written in **[Blood](https://github.com/anomalyco/blood)** that transparently deduplicates identical files (especially build outputs like `dotnet build`'s `bin/` and `obj/` directories) across Git worktrees using a BLAKE3 Content-Addressed Store (CAS).

**Documentation & Demo Video:** [sebastienros.github.io/litlink](https://sebastienros.github.io/litlink/) (built with [Bouze](https://github.com/sebastienros/bouze) from [`docs/`](docs/)).

## Install

Prebuilt native binaries are published on [GitHub Releases](https://github.com/sebastienros/litlink/releases) for macOS Apple silicon (`osx-arm64`), Linux (`linux-x64`), and Windows (`win-x64`).

**macOS & Linux:**

```sh
curl -fsSL https://github.com/sebastienros/litlink/releases/latest/download/install.sh | sh
```

**Windows (PowerShell):**

```powershell
irm https://github.com/sebastienros/litlink/releases/latest/download/install.ps1 | iex
```

## Quickstart

```sh
# 1. Initialize a local gitignored cache inside your main repository
cd /path/to/my-repo
litlink init

# 2a. Start a background watcher daemon across all worktrees (auto-attaches new worktrees!)
litlink watch --all-worktrees --daemon
litlink watch --status

# 2b. Or wrap an individual build command
litlink run -- dotnet build

# 3. Inspect savings and verify BLAKE3 + physical extent sharing (F_LOG2PHYS on APFS)
litlink stats
litlink verify

# 4. Garbage-collect orphaned blobs after removing old worktrees
litlink gc

# 5. Detach worktree(s) and materialize links back into standalone files
litlink unsync --all-worktrees --gc
```

## Why `litlink`?

- **Zero-copy APFS CoW Clones by default (`--mode auto`)**: On macOS APFS (`fclonefileat`) and Linux Btrfs/XFS (`FICLONE`), deduplicated files share physical SSD blocks while remaining regular files with independent `mtime`s, safe in-place overwrite semantics for `dotnet build`/`csc`, and a clean `git status`. Supports `--mode clone|hardlink|symlink`.
- **Native background interception**: `litlink watch --all-worktrees --daemon` uses `FSEvents` (macOS), `inotify` (Linux), or `ReadDirectoryChangesExW` (Windows), automatically attaches newly created `git worktree add` directories, and runs `gc` automatically when a worktree is removed.
- **Custom or local per-repo caches**: Defaults to `<common-dir>/litlink` (i.e. `.git/litlink` — naturally ignored by Git, shared across all worktrees, and immune to `git clean -fdx`), or point `--cache` / `LITLINK_CACHE` / `.litlink.toml` at any custom cache path.
- **Zero source-code churn**: Skips Git-tracked source files (reading `.git/index` directly in pure Blood with zero `git` subprocesses) and small files (`< 32 KiB`) by default.
- **Antivirus / Microsoft Defender resilient**: Reverse-clones cache misses without renaming worktree files, stages swaps via sibling temp files + atomic `rename()`, verifies `(dev, ino, size, mtime, ctime)` before and after hashing (TOCTOU guard), and retries transient `EACCES`/`EBUSY`/sharing-violation errors with exponential backoff.
- **Tiny footprint**: `1.6 MB` native binary, `~2.1 MiB` peak RSS, zero garbage collection.

## AI Coding Agent Plugin & Skill

This repository is also a ready-to-register **multi-agent plugin** ([`plugin.json`](plugin.json), [`.claude-plugin/`](.claude-plugin/), [`.plugin/`](.plugin/), and [`skills/litlink/SKILL.md`](skills/litlink/SKILL.md)) teaching AI coding agents (Antigravity, Claude Code, Cursor, OpenCode) how to acquire and operate `litlink` across parallel worktrees. See [Agent skill & plugin docs](https://sebastienros.github.io/litlink/guide/agent-skill/).

## Build from Source

Requires the [Blood](https://blood-lang.org) toolchain (`0.0.26`):

```sh
bash scripts/setup-blood.sh
export PATH="$HOME/.blood/bin:$PATH"
blood pkg fetch
blood check
blood test
blood build litlink.main -o ./litlink
./scripts/e2e_verify.sh
```

## Releases

Releases are triggered automatically by pushing a semantic version tag (`vX.Y.Z` or `vX.Y.Z-preview.1`) pointing to a commit on `main`:

```sh
git tag v0.1.0
git push origin v0.1.0
```
