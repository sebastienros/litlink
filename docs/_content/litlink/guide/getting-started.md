---
title: Getting started
description: Install litlink on macOS, Linux, or Windows and start deduplicating Git worktree builds.
---

## Install

Prebuilt native binaries are published on [GitHub Releases](https://github.com/sebastienros/litlink/releases) for macOS Apple silicon (`osx-arm64`), Linux (`linux-x64`), and Windows (`win-x64`). Both installers verify `SHA256SUMS.txt` automatically.

### macOS & Linux

```sh
curl -fsSL https://github.com/sebastienros/litlink/releases/latest/download/install.sh | sh
```

### Windows (PowerShell)

```powershell
irm https://github.com/sebastienros/litlink/releases/latest/download/install.ps1 | iex
```

### Build from source

Requires the [Blood](https://blood-lang.org) compiler (`0.0.26`):

```sh
git clone https://github.com/sebastienros/litlink.git
cd litlink
bash scripts/setup-blood.sh
export PATH="$HOME/.blood/bin:$PATH"
blood pkg fetch
blood test
blood build litlink.main -o ./litlink
```

Verify the installation:

```sh
litlink --version
```

## 2-minute quickstart

### 1. Initialize a local repository cache

Run `litlink init` inside your main repository (or any linked worktree):

```sh
cd /path/to/my-repo
litlink init
```

This creates `<main-repo>/.git/litlink/` (shared across all linked worktrees via Git's common directory), so `git status` stays clean, tracked `.gitignore` is untouched, and even `git clean -fdx` will never delete the cache.

### 2. Choose how you want to intercept builds

**Option A — Background daemon (recommended for multi-worktree development):**

```sh
litlink watch --all-worktrees --daemon
litlink watch --status
```

Now run `dotnet build` (or any build tool) normally across any worktree—including brand-new worktrees you create later with `git worktree add`. Stop anytime with `litlink watch --stop`.

**Option B — Wrap a single build command:**

```sh
litlink run -- dotnet build
```

`litlink run` attaches a watcher for the duration of the command, deduplicates outputs live (or pass `--after-only`), performs a final flush, and exits with the exact exit code of `dotnet build`.

**Option C — On-demand sync across existing worktrees:**

```sh
# Preview savings without modifying files
litlink sync --all-worktrees --dry-run

# Deduplicate all linked worktrees now
litlink sync --all-worktrees
```

### 3. Inspect savings and verify integrity

```sh
litlink stats
litlink verify
```

When you delete old worktrees with `git worktree remove`, reclaim orphaned cache blobs:

```sh
litlink gc
```

To detach a worktree (or all worktrees) from the cache and materialize any symlinks or hardlinks back into standalone regular files:

```sh
litlink unsync                   # current worktree
litlink unsync --all-worktrees --gc
```
