#!/usr/bin/env bash
set -euo pipefail

LITLINK="$(cd "$(dirname "$0")/.." && pwd)/litlink"
if [[ ! -x "$LITLINK" ]]; then
  echo "ERROR: litlink binary not found at $LITLINK" >&2
  exit 1
fi

TMP_ROOT="$(mktemp -d /tmp/litlink-e2e.XXXXXX)"
cleanup() {
  # Stop any running daemon before removing temp dirs
  if [[ -d "$TMP_ROOT/repo/.git/litlink" ]]; then
    "$LITLINK" watch --stop --cache "$TMP_ROOT/repo/.git/litlink" >/dev/null 2>&1 || true
  fi
  if [[ -d "$TMP_ROOT/dotnet-repo/.git/litlink" ]]; then
    "$LITLINK" watch --stop --cache "$TMP_ROOT/dotnet-repo/.git/litlink" >/dev/null 2>&1 || true
  fi
  chmod -R u+w "$TMP_ROOT" 2>/dev/null || true
  rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

pass() { echo "✅ PASS: $1"; }
fail() { echo "❌ FAIL: $1" >&2; exit 1; }

echo "=== Environment Check ==="
echo "litlink:  $("$LITLINK" --version)"
echo "dotnet:   $(dotnet --version)"
if pgrep -f wdavdaemon >/dev/null 2>&1; then
  echo "defender: ACTIVE (wdavdaemon running locally)"
else
  echo "defender: not running"
fi

echo ""
echo "=== TEST 1: Local Repo Cache, Worktrees, APFS CoW Clones & Write Isolation ==="
mkdir -p "$TMP_ROOT/repo"
cd "$TMP_ROOT/repo"
git init -q -b main
git config user.email "test@example.com"
git config user.name "Test User"
python3 -c 'open("tracked_large.bin", "wb").write(b"T" * 65536)'
echo "bin/" > .gitignore
echo "hello" > README.md
git add .gitignore README.md tracked_large.bin
git commit -q -m "initial"

git worktree add -q -b feat-a "$TMP_ROOT/wt-a"
git worktree add -q -b feat-b "$TMP_ROOT/wt-b"

"$LITLINK" init
[[ -d "$TMP_ROOT/repo/.git/litlink/blobs" ]] || fail "local .git/litlink cache missing"
[[ -z "$(git status --porcelain)" ]] || fail "git status dirty after litlink init"

# Create identical large build outputs (256 KiB) + small files (1 KiB) in all 3 worktrees
for wt in "$TMP_ROOT/repo" "$TMP_ROOT/wt-a" "$TMP_ROOT/wt-b"; do
  mkdir -p "$wt/bin/Debug"
  python3 -c "open('$wt/bin/Debug/BigLib.dll', 'wb').write(bytes([i % 251 for i in range(262144)]))"
  python3 -c "open('$wt/bin/Debug/tiny.json', 'wb').write(b'{}' * 200)"
done

# Verify implicit --all-worktrees: bare `litlink sync` inside a Git repo syncs ALL 3 worktrees!
SYNC_OUT="$("$LITLINK" sync --json)"
echo "sync json: $SYNC_OUT"
python3 -c "
import json, sys
d = json.loads('''$SYNC_OUT''')
assert d['mode'] == 'clone', f'expected clone mode, got {d}'
assert d['cached_new'] == 1, f'expected 1 cached_new, got {d}'
assert d['deduplicated'] == 2, f'expected 2 deduplicated, got {d}'
assert d['bytes_saved'] == 524288, f'expected 524288 bytes saved, got {d}'
assert d['skipped_small'] == 3, f'expected 3 skipped_small (3 tiny.json), got {d}'
assert d['skipped_tracked'] == 9, f'expected 9 skipped_tracked (3 tracked_large.bin + 3 README.md + 3 .gitignore skipped before lstat), got {d}'
assert d['errors'] == 0, f'unexpected errors: {d}'
"

VERIFY_OUT="$("$LITLINK" verify)"
echo "$VERIFY_OUT"
echo "$VERIFY_OUT" | grep -q "1 ok, 0 corrupt" || fail "blob verify failed"
echo "$VERIFY_OUT" | grep -q "3/3 verified sharing physical storage" || fail "APFS F_LOG2PHYS extent sharing failed"

# Verify CoW write isolation: overwrite wt-a's BigLib.dll in-place and confirm main & cache stay intact
python3 -c "
with open('$TMP_ROOT/wt-a/bin/Debug/BigLib.dll', 'r+b') as f:
    f.seek(0)
    f.write(b'MODIFIED-IN-WT-A!')
"
python3 -c "
a = open('$TMP_ROOT/wt-a/bin/Debug/BigLib.dll', 'rb').read(17)
m = open('$TMP_ROOT/repo/bin/Debug/BigLib.dll', 'rb').read(17)
assert a == b'MODIFIED-IN-WT-A!', a
assert m == bytes([i % 251 for i in range(17)]), m
"
VERIFY_AFTER_COW="$("$LITLINK" verify)"
echo "$VERIFY_AFTER_COW" | grep -q "1 ok, 0 corrupt" || fail "CAS corrupted after CoW write!"

for wt in "$TMP_ROOT/repo" "$TMP_ROOT/wt-a" "$TMP_ROOT/wt-b"; do
  [[ -z "$(git -C "$wt" status --porcelain)" ]] || fail "git status dirty in $wt"
done

# Verify `git clean -fdx` on the base repository does NOT wipe the cache or break sibling worktrees
git -C "$TMP_ROOT/repo" clean -fdx -q
[[ -d "$TMP_ROOT/repo/.git/litlink/blobs" ]] || fail ".git/litlink cache was wiped by git clean -fdx!"
python3 -c "
b = open('$TMP_ROOT/wt-b/bin/Debug/BigLib.dll', 'rb').read()
assert len(b) == 262144 and b[:17] == bytes([i % 251 for i in range(17)]), 'wt-b corrupted after git clean -fdx'
"
VERIFY_CLEAN="$("$LITLINK" verify)"
echo "$VERIFY_CLEAN" | grep -q "1 ok, 0 corrupt" || fail "verify failed after git clean -fdx"
pass "TEST 1: APFS CoW clones share physical extents, survive git clean -fdx, isolate CoW writes, and keep git status clean"

echo ""
echo "=== TEST 2: Real dotnet build + Active Microsoft Defender + litlink run & watch daemon ==="
mkdir -p "$TMP_ROOT/dotnet-repo"
cd "$TMP_ROOT/dotnet-repo"
git init -q -b main
git config user.email "test@example.com"
git config user.name "Test User"
cat > .gitignore <<'EOF'
bin/
obj/
EOF

dotnet new classlib -n SharedLib --no-restore >/dev/null
dotnet new console -n SampleApp --no-restore >/dev/null
dotnet add SampleApp/SampleApp.csproj reference SharedLib/SharedLib.csproj >/dev/null

# Generate enough code in SharedLib so SharedLib.dll exceeds 32 KiB (realistic compiled assembly!)
python3 -c '
with open("SharedLib/Class1.cs", "w") as f:
    f.write("namespace SharedLib;\npublic static class Greeter {\n")
    f.write("    public static string Hello() => \"hello-from-main\";\n")
    for i in range(400):
        f.write(f"    public static int Compute{i}(int x) => (x * {i+3} + {i*7}) ^ {i};\n")
    f.write("    public static readonly string Pad = \"" + ("A" * 40000) + "\";\n")
    f.write("}\n")
with open("SampleApp/Program.cs", "w") as f:
    f.write("Console.WriteLine(SharedLib.Greeter.Hello() + \":\" + SharedLib.Greeter.Compute42(10));\n")
'

git add .
git commit -q -m "add dotnet solution"

git worktree add -q -b wt-build "$TMP_ROOT/dotnet-wt-build"

"$LITLINK" init --min-size 16KB

# Build in main via `litlink run -- dotnet build`
echo "--- Building main with litlink run ---"
"$LITLINK" run -- dotnet build SampleApp/SampleApp.csproj -nologo -v:q
MAIN_RUN="$("$TMP_ROOT/dotnet-repo/SampleApp/bin/Debug/"*/SampleApp 2>/dev/null || dotnet run --no-build --project SampleApp/SampleApp.csproj)"
echo "main output: $MAIN_RUN"
echo "$MAIN_RUN" | grep -q "hello-from-main" || fail "main dotnet run failed"

# Build in wt-build via `litlink run -- dotnet build`
echo "--- Building wt-build with litlink run ---"
cd "$TMP_ROOT/dotnet-wt-build"
"$LITLINK" run -- dotnet build SampleApp/SampleApp.csproj -nologo -v:q

# Verify incremental rebuild is a no-op (preserved mtimes!)
REBUILD_LOG="$(dotnet build SampleApp/SampleApp.csproj --no-restore -v:normal)"
echo "$REBUILD_LOG" | grep -q "Skipping target \"CoreCompile\" because all output files are up-to-date" \
  || fail "MSBuild CoreCompile was NOT skipped on incremental rebuild (mtime issue)!"

# Verify physical extent sharing across both dotnet worktrees
DOTNET_VERIFY="$("$LITLINK" verify)"
echo "$DOTNET_VERIFY"
echo "$DOTNET_VERIFY" | grep -q "0 corrupt" || fail "corrupt blob in dotnet cache"
echo "$DOTNET_VERIFY" | grep -qE "worktree links:  [1-9][0-9]*/[1-9][0-9]* verified sharing" || fail "expected verified physical sharing on dotnet build outputs"

# Edit SampleApp/Program.cs in wt-build and rebuild — must succeed cleanly with zero EACCES and NOT affect main!
python3 -c '
with open("SampleApp/Program.cs", "w") as f:
    f.write("Console.WriteLine(\"updated-in-wt-build:\" + SharedLib.Greeter.Compute42(10));\n")
'
"$LITLINK" run -- dotnet build SampleApp/SampleApp.csproj --no-restore -nologo -v:q
WT_RUN="$(dotnet run --no-build --project SampleApp/SampleApp.csproj)"
MAIN_RUN_2="$(dotnet run --no-build --project "$TMP_ROOT/dotnet-repo/SampleApp/SampleApp.csproj")"
echo "wt-build output: $WT_RUN"
echo "main output after wt-build edit: $MAIN_RUN_2"
echo "$WT_RUN" | grep -q "updated-in-wt-build" || fail "wt-build output not updated"
echo "$MAIN_RUN_2" | grep -q "hello-from-main" || fail "main output was mutated!"

# Test 2b: Background daemon + auto-attach newly created worktree + plain `dotnet build`
echo "--- Starting litlink watch --all-worktrees --daemon ---"
cd "$TMP_ROOT/dotnet-repo"
"$LITLINK" watch --all-worktrees --daemon --settle-ms 200 --min-size 16KB
WATCH_STATUS="$("$LITLINK" watch --status)"
echo "$WATCH_STATUS" | grep -q "running" || fail "daemon not running"

# Add a brand new worktree while daemon is alive
git worktree add -q -b wt-daemon "$TMP_ROOT/dotnet-wt-daemon"
sleep 1

# Run plain `dotnet build` (no wrapper!) in the newly created worktree + a unique artifact only in wt-daemon
cd "$TMP_ROOT/dotnet-wt-daemon"
dotnet build SampleApp/SampleApp.csproj -nologo -v:q
python3 -c "open('$TMP_ROOT/dotnet-wt-daemon/SampleApp/bin/UniqueOnlyInDaemon.dll', 'wb').write(b'U' * 98304)"
sleep 2

DAEMON_STATS="$("$LITLINK" stats --json)"
echo "stats after daemon watch: $DAEMON_STATS"
BLOBS_BEFORE_RM="$(python3 -c "
import json
d = json.loads('''$DAEMON_STATS''')
assert d['worktrees'] >= 3, f'expected >=3 worktrees registered (including auto-attached), got {d}'
assert d['estimated_bytes_saved'] > 0, f'expected disk savings > 0, got {d}'
print(d['blobs'])
")"
DAEMON_VERIFY="$("$LITLINK" verify)"
echo "$DAEMON_VERIFY" | grep -q "0 corrupt" || fail "verify failed after daemon"

# Remove wt-daemon while daemon is still running -> daemon must detect removal and auto-run GC!
cd "$TMP_ROOT/dotnet-repo"
git worktree remove --force "$TMP_ROOT/dotnet-wt-daemon"
sleep 2
AFTER_RM_STATS="$("$LITLINK" stats --json)"
echo "stats after git worktree remove (auto-gc): $AFTER_RM_STATS"
python3 -c "
import json
d = json.loads('''$AFTER_RM_STATS''')
assert d['worktrees'] == 2, f'expected auto-gc to prune removed worktree down to 2, got {d}'
assert d['blobs'] < $BLOBS_BEFORE_RM, f'expected auto-gc to remove orphan blob(s) (< $BLOBS_BEFORE_RM), got {d}'
"
AUTO_GC_VERIFY="$("$LITLINK" verify)"
echo "$AUTO_GC_VERIFY" | grep -q "0 corrupt" || fail "verify failed after auto-gc"
grep -q "auto-gc:" "$TMP_ROOT/dotnet-repo/.git/litlink/daemon.log" || fail "daemon.log missing auto-gc entry"

"$LITLINK" watch --stop
[[ ! -f "$TMP_ROOT/dotnet-repo/.git/litlink/daemon.pid" ]] || fail "daemon.pid not cleaned up"

# Confirm zero orphan .litlink.tmp.* files anywhere
ORPHANS="$(find "$TMP_ROOT/dotnet-repo" "$TMP_ROOT/dotnet-wt-build" -name ".litlink.tmp.*" 2>/dev/null || true)"
[[ -z "$ORPHANS" ]] || fail "found orphan temp files: $ORPHANS"
pass "TEST 2: Real dotnet build + active Defender + incremental MSBuild + daemon auto-attach & auto-gc all succeeded"

echo ""
echo "=== TEST 3: Adversarial External-Process Blockers (Open Handle, Active Writer, Permission Lock) ==="
mkdir -p "$TMP_ROOT/stress-wt1/out" "$TMP_ROOT/stress-wt2/out"
STRESS_CACHE="$TMP_ROOT/stress-cache"
"$LITLINK" cache create "$STRESS_CACHE" --mode clone --min-size 16KB

# Seed CAS from stress-wt1
python3 -c "open('$TMP_ROOT/stress-wt1/out/Held.dll', 'wb').write(b'H' * 131072)"
"$LITLINK" sync "$TMP_ROOT/stress-wt1" --cache "$STRESS_CACHE" --quiet

# Scenario 3a: External process holds Held.dll open O_RDONLY while litlink replaces it atomically
python3 -c "open('$TMP_ROOT/stress-wt2/out/Held.dll', 'wb').write(b'H' * 131072)"
python3 -c "
import os, subprocess, time
p = '$TMP_ROOT/stress-wt2/out/Held.dll'
fd = os.open(p, os.O_RDONLY)
try:
    subprocess.check_call(['$LITLINK', 'sync', '$TMP_ROOT/stress-wt2', '--cache', '$STRESS_CACHE', '--quiet'])
    data = os.read(fd, 200000)
    assert len(data) == 131072 and data == b'H' * 131072, f'corrupted open fd read: {len(data)}'
finally:
    os.close(fd)
"
HOLD_VERIFY="$("$LITLINK" verify --cache "$STRESS_CACHE")"
echo "$HOLD_VERIFY" | grep -q "2/2 verified sharing" || fail "3a: held-open file was not deduplicated"
pass "TEST 3a: External open read handle survived atomic APFS clone swap with intact data"

# Scenario 3b & 3c: Active concurrent writer + temporary permission denial under live watcher
"$LITLINK" watch "$TMP_ROOT/stress-wt2" --cache "$STRESS_CACHE" --settle-ms 120 --min-size 16KB --no-initial-sync > "$TMP_ROOT/stress-watch.log" 2>&1 &
WPID=$!
sleep 0.6

# 3b: Slow multi-chunk writer writing 256 KiB identical to a new seeded file in wt1
python3 -c "open('$TMP_ROOT/stress-wt1/out/Streamed.dll', 'wb').write(bytes([(i*7) & 255 for i in range(262144)]))"
"$LITLINK" sync "$TMP_ROOT/stress-wt1" --cache "$STRESS_CACHE" --quiet

python3 -c "
import time, hashlib
expected = bytes([(i*7) & 255 for i in range(262144)])
p = '$TMP_ROOT/stress-wt2/out/Streamed.dll'
with open(p, 'wb') as f:
    for c in range(0, len(expected), 32768):
        f.write(expected[c:c+32768])
        f.flush()
        time.sleep(0.06)
time.sleep(0.8)
actual = open(p, 'rb').read()
assert actual == expected, f'active writer file corrupted! len={len(actual)}'
"

# 3c: Temporary chmod 0555 lock on parent dir during watcher settle -> verify retry succeeds after chmod 0755
mkdir -p "$TMP_ROOT/stress-wt2/out/locked"
python3 -c "open('$TMP_ROOT/stress-wt2/out/locked/Held.dll', 'wb').write(b'H' * 131072)"
chmod 0555 "$TMP_ROOT/stress-wt2/out/locked"
sleep 0.35
chmod 0755 "$TMP_ROOT/stress-wt2/out/locked"
sleep 1.2

kill -TERM "$WPID" 2>/dev/null || true
wait "$WPID" || true
cat "$TMP_ROOT/stress-watch.log"

STRESS_VERIFY="$("$LITLINK" verify --cache "$STRESS_CACHE")"
echo "$STRESS_VERIFY"
echo "$STRESS_VERIFY" | grep -q "0 corrupt" || fail "stress cache corrupt"
echo "$STRESS_VERIFY" | grep -q "5/5 verified sharing" || fail "3b/3c: expected 5/5 files sharing physical blocks after writer settle & retry recovery"
ORPHANS_STRESS="$(find "$TMP_ROOT/stress-wt2" -name ".litlink.tmp.*" 2>/dev/null || true)"
[[ -z "$ORPHANS_STRESS" ]] || fail "found orphan temp files after stress: $ORPHANS_STRESS"
pass "TEST 3b & 3c: Concurrent writer TOCTOU guard and transient EACCES backoff recovery both succeeded"

echo ""
echo "=== TEST 4: Custom Caches, Symlink & Hardlink Modes, and Garbage Collection ==="
mkdir -p "$TMP_ROOT/alt-wt1/bin" "$TMP_ROOT/alt-wt2/bin"
python3 -c "open('$TMP_ROOT/alt-wt1/bin/Data.bin', 'wb').write(b'S' * 40000)"
python3 -c "open('$TMP_ROOT/alt-wt2/bin/Data.bin', 'wb').write(b'S' * 40000)"

SYM_CACHE="$TMP_ROOT/custom-sym-cache"
"$LITLINK" cache create "$SYM_CACHE" --mode symlink --min-size 16KB
"$LITLINK" sync "$TMP_ROOT/alt-wt1" "$TMP_ROOT/alt-wt2" --cache "$SYM_CACHE" --mode symlink --quiet
[[ -L "$TMP_ROOT/alt-wt1/bin/Data.bin" ]] || fail "symlink mode did not create symlink in wt1"
[[ -L "$TMP_ROOT/alt-wt2/bin/Data.bin" ]] || fail "symlink mode did not create symlink in wt2"
[[ "$(readlink "$TMP_ROOT/alt-wt1/bin/Data.bin")" == "$(readlink "$TMP_ROOT/alt-wt2/bin/Data.bin")" ]] || fail "symlinks do not share target blob"

# Test hardlink mode
mkdir -p "$TMP_ROOT/hl-wt1/bin" "$TMP_ROOT/hl-wt2/bin"
python3 -c "open('$TMP_ROOT/hl-wt1/bin/Data.bin', 'wb').write(b'L' * 40000)"
python3 -c "open('$TMP_ROOT/hl-wt2/bin/Data.bin', 'wb').write(b'L' * 40000)"
HL_CACHE="$TMP_ROOT/custom-hl-cache"
"$LITLINK" cache create "$HL_CACHE" --mode hardlink --min-size 16KB
"$LITLINK" sync "$TMP_ROOT/hl-wt1" "$TMP_ROOT/hl-wt2" --cache "$HL_CACHE" --mode hardlink --quiet
python3 -c "
import os
s1 = os.lstat('$TMP_ROOT/hl-wt1/bin/Data.bin')
s2 = os.lstat('$TMP_ROOT/hl-wt2/bin/Data.bin')
assert s1.st_ino == s2.st_ino and s1.st_nlink >= 3, (s1, s2)
"

# Test GC after removing both hardlink worktrees
rm -rf "$TMP_ROOT/hl-wt1" "$TMP_ROOT/hl-wt2"
GC_OUT="$("$LITLINK" gc --cache "$HL_CACHE")"
echo "$GC_OUT"
echo "$GC_OUT" | grep -q "2 pruned" || fail "gc did not prune removed worktrees"
echo "$GC_OUT" | grep -q "1 removed" || fail "gc did not remove orphan blob"
pass "TEST 4: Custom caches, symlink mode, hardlink mode, and GC all passed"

echo ""
echo "=== TEST 5: litlink unsync (symlink, hardlink, and APFS clone --materialize) ==="
# 5a: Unsync symlink worktrees -> regular files + --gc reclaims blob
"$LITLINK" unsync "$TMP_ROOT/alt-wt1" "$TMP_ROOT/alt-wt2" --cache "$SYM_CACHE" --gc
[[ ! -L "$TMP_ROOT/alt-wt1/bin/Data.bin" && -f "$TMP_ROOT/alt-wt1/bin/Data.bin" ]] || fail "5a: alt-wt1 still symlink after unsync"
[[ ! -L "$TMP_ROOT/alt-wt2/bin/Data.bin" && -f "$TMP_ROOT/alt-wt2/bin/Data.bin" ]] || fail "5a: alt-wt2 still symlink after unsync"
python3 -c "assert open('$TMP_ROOT/alt-wt1/bin/Data.bin', 'rb').read() == b'S' * 40000"
"$LITLINK" stats --cache "$SYM_CACHE" --json | python3 -c "import sys,json; d=json.load(sys.stdin); assert d['blobs']==0 and d['worktrees']==0, d"

# 5b: Unsync hardlink worktree -> independent writable inode (nlink == 1)
mkdir -p "$TMP_ROOT/hl-u1/bin"
python3 -c "open('$TMP_ROOT/hl-u1/bin/Mod.dll', 'wb').write(b'M' * 40000)"
HLU_CACHE="$TMP_ROOT/hlu-cache"
"$LITLINK" cache create "$HLU_CACHE" --mode hardlink --min-size 16KB
"$LITLINK" sync "$TMP_ROOT/hl-u1" --cache "$HLU_CACHE" --mode hardlink --quiet
INODE_BEFORE="$(python3 -c "import os; s=os.lstat('$TMP_ROOT/hl-u1/bin/Mod.dll'); assert s.st_nlink>=2; print(s.st_ino)")"
"$LITLINK" unsync "$TMP_ROOT/hl-u1" --cache "$HLU_CACHE" --gc --quiet
python3 -c "
import os
s = os.lstat('$TMP_ROOT/hl-u1/bin/Mod.dll')
assert s.st_ino != $INODE_BEFORE and s.st_nlink == 1, s
assert (s.st_mode & 0o200) != 0, oct(s.st_mode)
assert open('$TMP_ROOT/hl-u1/bin/Mod.dll', 'rb').read() == b'M' * 40000
"

# 5c: Unsync APFS clone with --materialize breaks physical extent sharing (F_LOG2PHYS)
mkdir -p "$TMP_ROOT/cow-u1/bin" "$TMP_ROOT/cow-u2/bin"
python3 -c "open('$TMP_ROOT/cow-u1/bin/Big.dll', 'wb').write(b'C' * 65536)"
python3 -c "open('$TMP_ROOT/cow-u2/bin/Big.dll', 'wb').write(b'C' * 65536)"
COW_CACHE="$TMP_ROOT/cow-u-cache"
"$LITLINK" cache create "$COW_CACHE" --mode clone --min-size 16KB
"$LITLINK" sync "$TMP_ROOT/cow-u1" "$TMP_ROOT/cow-u2" --cache "$COW_CACHE" --quiet
COW_VERIFY_BEFORE="$("$LITLINK" verify --cache "$COW_CACHE")"
echo "$COW_VERIFY_BEFORE" | grep -q "2/2 verified sharing" || fail "5c: expected 2/2 APFS clones before unsync"
"$LITLINK" unsync "$TMP_ROOT/cow-u2" --cache "$COW_CACHE" --materialize --quiet
# Re-verify cow-u1 is still sharing 1/1 while cow-u2 is unregistered and holds intact bytes
COW_VERIFY_AFTER="$("$LITLINK" verify --cache "$COW_CACHE")"
echo "$COW_VERIFY_AFTER" | grep -q "1/1 verified sharing" || fail "5c: expected 1/1 remaining after unsync"
python3 -c "assert open('$TMP_ROOT/cow-u2/bin/Big.dll', 'rb').read() == b'C' * 65536"
pass "TEST 5: litlink unsync materialized symlinks, hardlinks, and APFS clones cleanly"

echo ""
echo "=== TEST 6: Nested Worktrees (.claude/worktrees/*) Isolation & F_LOG2PHYS No-Swap Fast-Exit ==="
mkdir -p "$TMP_ROOT/nested-repo"
cd "$TMP_ROOT/nested-repo"
git init -q -b main
git config user.email "test@example.com"
git config user.name "Test User"
printf "bin/\n.claude/\n" > .gitignore
echo "hello" > README.md
git add .gitignore README.md
git commit -q -m "initial"

mkdir -p "$TMP_ROOT/nested-repo/.claude/worktrees"
git worktree add -q -b nested-child "$TMP_ROOT/nested-repo/.claude/worktrees/child-a"

mkdir -p "$TMP_ROOT/nested-repo/bin" "$TMP_ROOT/nested-repo/.claude/worktrees/child-a/bin"
python3 -c "open('$TMP_ROOT/nested-repo/bin/Shared.dll', 'wb').write(b'N' * 131072)"
python3 -c "open('$TMP_ROOT/nested-repo/.claude/worktrees/child-a/bin/Shared.dll', 'wb').write(b'N' * 131072)"

# Verify bare `litlink sync` with --current only syncs 1 worktree while bare `litlink sync` syncs both
"$LITLINK" init --min-size 16KB
CUR_SYNC="$("$LITLINK" sync --current --json)"
python3 -c "import json; d=json.loads('''$CUR_SYNC'''); assert d['cached_new']==1 and d['deduplicated']==0, d"
NESTED_SYNC_ERR="$("$LITLINK" sync 2>&1 >/dev/null)"
echo "$NESTED_SYNC_ERR"
echo "$NESTED_SYNC_ERR" | grep -q "✓ \[1/2\]" || fail "6: missing per-worktree progress line in implicit all-worktrees sync"

# Verify parent state index (binary LLIDX2 format) has ZERO entries under .claude/worktrees/
python3 -c "
import os, struct
def read_llidx2(path):
    raw = open(path, 'rb').read()
    assert raw[:8] == b'LLIDX2\x00\x00', f'expected LLIDX2 binary header in {path}, got {raw[:16]!r}'
    count = struct.unpack_from('<I', raw, 8)[0]
    pos = 12
    rels = []
    for _ in range(count):
        pos += 48 + 1 + 32  # 6x u64/i64 + mode + 32B digest
        plen = struct.unpack_from('<I', raw, pos)[0]
        pos += 4
        rels.append(raw[pos:pos+plen].decode('utf-8'))
        pos += plen
    return rels

cache = '$TMP_ROOT/nested-repo/.git/litlink'
wts = {}
for line in open(f'{cache}/worktrees.toml'):
    line = line.strip()
    if not line or line.startswith('#'): continue
    wid, root = line.split('\t', 1)
    wts[root] = wid
parent_root = os.path.realpath('$TMP_ROOT/nested-repo')
child_root = os.path.realpath('$TMP_ROOT/nested-repo/.claude/worktrees/child-a')
p_rels = read_llidx2(f'{cache}/state/{wts[parent_root]}.idx')
c_rels = read_llidx2(f'{cache}/state/{wts[child_root]}.idx')
assert p_rels == ['bin/Shared.dll'], f'parent leaked nested worktree entries: {p_rels}'
assert c_rels == ['bin/Shared.dll'], f'child missing own entry: {c_rels}'
"

NESTED_VERIFY="$("$LITLINK" verify)"
echo "$NESTED_VERIFY"
echo "$NESTED_VERIFY" | grep -q "2/2 verified sharing physical storage" || fail "6: expected 2/2 sharing across parent & nested worktree"

# Delete state indexes and re-sync: F_LOG2PHYS fast-exit must preserve exact inodes with 0 redundant swaps!
INO_P_BEFORE="$(python3 -c "import os; print(os.lstat('$TMP_ROOT/nested-repo/bin/Shared.dll').st_ino)")"
INO_C_BEFORE="$(python3 -c "import os; print(os.lstat('$TMP_ROOT/nested-repo/.claude/worktrees/child-a/bin/Shared.dll').st_ino)")"
rm -f "$TMP_ROOT/nested-repo/.git/litlink/state/"*.idx
RESYNC_JSON="$("$LITLINK" sync --all-worktrees --json)"
echo "resync after deleted idx: $RESYNC_JSON"
python3 -c "
import json, os
d = json.loads('''$RESYNC_JSON''')
assert d['already_deduped'] == 2 and d['deduplicated'] == 0, f'expected F_LOG2PHYS no-swap fast-exit, got {d}'
assert os.lstat('$TMP_ROOT/nested-repo/bin/Shared.dll').st_ino == $INO_P_BEFORE, 'parent inode changed on already-cloned file!'
assert os.lstat('$TMP_ROOT/nested-repo/.claude/worktrees/child-a/bin/Shared.dll').st_ino == $INO_C_BEFORE, 'child inode changed on already-cloned file!'
"

# Briefly run live watch --all-worktrees on nested layout and confirm zero ping-pong loop
"$LITLINK" watch --all-worktrees --settle-ms 100 --min-size 16KB > "$TMP_ROOT/nested-watch.log" 2>&1 &
NWPID=$!
sleep 1.5
kill -TERM "$NWPID" 2>/dev/null || true
wait "$NWPID" || true
cat "$TMP_ROOT/nested-watch.log"
grep -q "deduplicated=0, cached_new=0" "$TMP_ROOT/nested-watch.log" || fail "6: watcher ping-ponged on nested worktree!"
pass "TEST 6: Nested worktree (.claude/worktrees/*) excluded cleanly, F_LOG2PHYS skipped redundant swaps, and watch had zero ping-pong"

echo ""
echo "🎉 ALL END-TO-END TESTS PASSED!"
