---
name: litlink
description: Deduplicate build artifacts and large untracked files across Git worktrees using the litlink CLI (APFS CoW clones, hardlinks, symlinks, FSEvents watcher, and custom CAS caches). Use when creating or managing Git worktrees, running dotnet build across worktrees, reducing multi-worktree disk usage, or checking/verifying litlink caches.
---

# litlink

`litlink` transparently deduplicates identical files (especially build outputs like `dotnet build`'s `bin/` and `obj/` directories) across Git worktrees into a Content-Addressed Store (CAS) backed by BLAKE3.

On macOS APFS (and Linux Btrfs/XFS via `FICLONE`), `--mode auto` uses Copy-on-Write clones (`fclonefileat` / `FICLONE`) so deduplicated files share physical disk extents (zero extra data blocks) while remaining regular files with independent `mtime`s, safe in-place overwrite semantics for `dotnet build`/`csc`, clean `git status`, and resilience against antivirus/Microsoft Defender scanning.

---

## Step 1: Check or Acquire `litlink`

First check if `litlink` is already available:

```sh
command -v litlink || ls "$HOME/.litlink-cli/bin/litlink" 2>/dev/null
```

On Windows PowerShell:

```powershell
Get-Command litlink -ErrorAction SilentlyContinue
```

If `litlink` is not installed, acquire the prebuilt native binary from GitHub Releases (`sebastienros/litlink`, verified via `SHA256SUMS.txt`):

- **macOS (Apple silicon `osx-arm64`) and Linux (`linux-x64`):**
  ```sh
  curl -fsSL https://github.com/sebastienros/litlink/releases/latest/download/install.sh | sh
  export PATH="$HOME/.litlink-cli/bin:$PATH"
  litlink --version
  ```
- **Windows (`win-x64`, PowerShell):**
  ```powershell
  irm https://github.com/sebastienros/litlink/releases/latest/download/install.ps1 | iex
  litlink --version
  ```
- **Fallback (build from source with Blood):**
  ```sh
  git clone https://github.com/sebastienros/litlink.git
  cd litlink && bash scripts/setup-blood.sh && export PATH="$HOME/.blood/bin:$PATH"
  blood pkg fetch && blood build litlink.main -o ./litlink
  ```

---

## Step 2: Choose the Right Workflow

### 1. Initialize a Repository Cache (One-Time per Repo)

Run inside the main repository or any linked worktree:

```sh
litlink init
```

- Automatically discovers `<common_dir>` and defaults the cache to `<common_dir>/litlink` (i.e. `<main-repo>/.git/litlink`), which is shared by all worktrees, naturally ignored by Git, and immune to `git clean -fdx`.
- If you pass a custom `--cache` path inside the main repo working tree (outside `.git/`), `litlink init` idempotently adds it to `<common_dir>/info/exclude` without touching tracked `.gitignore`.
- Defaults: `--mode auto` (APFS `clone` on macOS, `hardlink`/`symlink` fallback elsewhere), `--min-size 32KB`, and `skip_tracked = true` (skips source files in `.git/index`).

For a **custom cache** (e.g., shared across multiple repositories or on a specific folder):

```sh
litlink cache create /path/to/custom-cache --mode auto --min-size 32KB
litlink init --cache /path/to/custom-cache
```

### 2. Transparent Real-Time Interception (Recommended for Multi-Worktree Development)

Start a background watcher daemon across all worktrees of the repo:

```sh
litlink watch --daemon
litlink watch --status
```

- Uses native OS watching (`FSEvents` on macOS, `inotify` on Linux, `ReadDirectoryChangesExW` on Windows).
- When run with no explicit path, watches **all linked worktrees** by default (`--all-worktrees` is implicit; pass `--current` or `.` to watch only one worktree), automatically attaches newly added `git worktree add` directories, and runs `gc` when a worktree is removed.
- Plain `dotnet build` (or any other build tool) runs normally with zero wrapper overhead; settled outputs (`>= 32 KiB`, untracked) are deduplicated moments after creation.
- Stop cleanly anytime with:
  ```sh
  litlink watch --stop
  ```

### 3. Single-Command Build Wrapper (CI or Ad-Hoc Builds)

When you don't want a persistent daemon:

```sh
litlink run -- dotnet build
```

- Watches the worktree while the command runs, deduplicates settled files concurrently (or pass `--after-only` to defer until exit), performs a guaranteed final flush, and exits with the wrapped command's exact exit code.

### 4. On-Demand Sync (After Creating Worktrees or Existing Builds)

```sh
# Preview potential savings without modifying anything (all worktrees by default when no path is given)
litlink sync --dry-run

# Deduplicate all linked worktrees in parallel (pass --current or . for only the current worktree)
litlink sync

# Skip hashing unique-size / unique-prefix files absent from cache (faster when all worktrees are built)
litlink sync --skip-singletons
```

---

## Step 3: Inspect, Verify, and Maintain

```sh
# View cache size, logical vs physical bytes, and per-worktree savings (add --json for scripts)
litlink stats

# Verify BLAKE3 integrity of every blob and confirm physical extent sharing (F_LOG2PHYS on APFS)
litlink verify

# Reclaim blobs no longer referenced by any live worktree (e.g., after `git worktree remove`)
litlink gc
litlink gc --max-age 7d --dry-run

# Detach a worktree (or all worktrees) and materialize symlinks/hardlinks back to standalone files
litlink unsync
litlink unsync --all-worktrees --gc        # add --materialize to also re-copy CoW clones
```

---

## Configuration (`.litlink.toml`)

Resolution order: CLI flags > `LITLINK_CACHE` env var > `<worktree>/.litlink.toml` > `<main-repo>/.litlink.toml` > `<cache>/config.toml` > defaults.

```toml
cache_dir = ".git/litlink"   # Relative to main repo root, or absolute path
mode = "auto"                # auto | clone | hardlink | symlink
min_size = 32768             # Minimum file size in bytes (or "32KB", "16KB", "0")
skip_tracked = true          # Skip files tracked in .git/index (avoids source-code churn)
settle_ms = 300              # Quiet delay before replacing a modified file
max_retries = 4              # Exponential backoff retries on Defender / lock contention
include = []                 # Optional allowlist globs (e.g. ["**/bin/**", "**/obj/**"])
exclude = ["**/*.log", "**/*.tmp", "**/.DS_Store"]
```

---

## Guardrails & Troubleshooting

- **Prefer `--mode auto` (`clone` on APFS/Btrfs/XFS).** Only force `--mode symlink` when the cache lives on a different volume/partition, and note that symlink/hardlink modes point at read-only (`0444`) blobs (build tools that open outputs with `O_TRUNC` without unlinking first may hit `EACCES`, and symlinks share target `mtime`s).
- **Antivirus / Microsoft Defender contention:** `litlink` never unlinks targets before replacement (uses atomic temp-sibling `rename`), checks `(dev, ino, size, mtime, ctime)` before and after hashing (TOCTOU guard), and retries transient `EACCES`/`EBUSY`/sharing-violation errors with exponential backoff (`100ms -> 300ms -> 900ms -> 2500ms`). Check `retries` / `deferred_busy` in `litlink sync --json` or `<cache>/daemon.log` if diagnosing busy files.
- **Avoid source-code churn:** Keep `skip_tracked = true` and `min_size >= 16KB` unless you explicitly want to deduplicate large tracked binary assets (`--all-files`).
- **Always run `litlink gc`** periodically after deleting worktrees with `git worktree remove` to free orphaned blobs.
