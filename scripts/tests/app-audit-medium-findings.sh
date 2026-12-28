#!/usr/bin/env bash
#
# app-audit-medium-findings.sh — guards the three Medium app-side audit fixes:
#
#   1. launch sweep only removes DiskJockey-owned symlink names and unlinks
#      instead of recursively removing a potentially swapped directory;
#   2. hdiutil slices are mapped to probed partitions by byte range, with
#      exact coverage, rather than slice number minus one;
#   3. crafted GPT partition entry sizes are bounded before reading.
#
# TEXT ONLY. Runs in the ubuntu `Shell scripts` job; it builds nothing.
#
#   bash scripts/tests/app-audit-medium-findings.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SYMLINK="$REPO/DiskJockeyApplication/Services/SymlinkManager.swift"
SERVICE="$REPO/DiskJockeyApplication/Services/FSKitMountService.swift"
PROBE="$REPO/DiskJockeyApplication/Services/SwiftPartitionProbe.swift"
MAP="$REPO/DiskJockeyLibrary/PartitionSliceMap.swift"
fails=0
ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1" >&2; fails=$((fails + 1)); }

for f in "$SYMLINK" "$SERVICE" "$PROBE"; do
    [ -f "$f" ] || { echo "no ${f#"$REPO/"}: this guard has nothing to read" >&2; exit 1; }
done

# 1. Symlink sweep: scoped to persisted mount names, validated names, unlink.
if grep -q 'removeItem(' "$SYMLINK"; then
    fail "SymlinkManager still uses removeItem (recursive removal can follow a swapped directory)"
else
    ok "SymlinkManager removes links with unlink, not removeItem"
fi
if grep -q 'allowedNames' "$SYMLINK" && grep -q 'DirectMountRegistryStore' "$SYMLINK"; then
    ok "SymlinkManager sweep is scoped to persisted mount symlink names"
else
    fail "SymlinkManager sweep is not scoped to persisted mount symlink names"
fi
if grep -q 'isValidName' "$SYMLINK" && grep -q 'unlinkIfSymlink' "$SYMLINK"; then
    ok "SymlinkManager validates names and checks lstat before unlinking"
else
    fail "SymlinkManager does not validate names/check lstat before unlinking"
fi

# 2. hdiutil slice mapping by byte range and exact coverage.
if grep -q 'sliceByIndex\[n - 1\]' "$SERVICE" || grep -q 'sliceNumber(of:' "$SERVICE"; then
    fail "FSKitMountService still maps hdiutil slices by slice number minus one"
else
    ok "FSKitMountService no longer assumes slice number equals partition index"
fi
if [ -f "$MAP" ] && grep -q 'PartitionSliceMap' "$SERVICE" \
   && grep -q 'IOBSDNameMatching' "$SERVICE"; then
    ok "hdiutil slice mapping uses IOKit media ranges through PartitionSliceMap"
else
    fail "hdiutil slice mapping does not use partition byte ranges"
fi

# 3. GPT entry array bounds.
if grep -q 'maxGPTEntrySize' "$PROBE" && grep -q 'entrySize <= ' "$PROBE" \
   && ! grep -q 'count: Int(entrySize)' "$PROBE"; then
    ok "SwiftPartitionProbe bounds GPT entry size and reads a fixed-size entry prefix"
else
    fail "SwiftPartitionProbe does not bound GPT entry size/read length"
fi

if [ "$fails" -gt 0 ]; then
    echo "app-audit-medium-findings: $fails check(s) failed" >&2
    exit 1
fi
echo "app-audit-medium-findings: all checks passed"
