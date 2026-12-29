#!/usr/bin/env bash
#
# residual-security-checklist.sh — guards for the concrete low/informational
# hardening items tracked in diskjockey#697.
#
# TEXT ONLY. Runs in the ubuntu `Shell scripts` job; it builds nothing.
#
#   bash scripts/tests/residual-security-checklist.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PBX="$REPO/DiskJockey.xcodeproj/project.pbxproj"
fails=0
ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1" >&2; fails=$((fails + 1)); }

command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 1; }

# 1. App-side XPC peer requirement pins the agent identifier, and the Xcode
#    target builds with that identifier in every configuration.
if python3 - "$PBX" "$REPO/DiskJockeyApplication/Services/DJAgentClient.swift" <<'PY'
import re, sys
pbx = open(sys.argv[1]).read()
swift = open(sys.argv[2]).read()
m = re.search(r'/\* DiskJockeyAgent \*/ = \{\n\t+isa = PBXNativeTarget;(.*?)\n\t+name = DiskJockeyAgent;', pbx, re.S)
if not m:
    raise SystemExit("DiskJockeyAgent target not found")
cl = re.search(r'buildConfigurationList = ([0-9A-F]{24})', m.group(1))
lst = re.search(re.escape(cl.group(1)) + r' /\*.*?\*/ = \{\n\t+isa = XCConfigurationList;\n\t+buildConfigurations = \((.*?)\);', pbx, re.S)
ids = re.findall(r'([0-9A-F]{24}) /\* (\w+) \*/', lst.group(1))
identifiers = []
for cid, name in ids:
    blk = re.search(re.escape(cid) + r' /\* \w+ \*/ = \{\n\t+isa = XCBuildConfiguration;\n\t+buildSettings = \{(.*?)\n\t+\};', pbx, re.S)
    bid = re.search(r'PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);', blk.group(1)) if blk else None
    identifiers.append((name, bid.group(1).strip('"') if bid else None))
if not identifiers:
    raise SystemExit("DiskJockeyAgent build configurations not found")
for name, ident in identifiers:
    if not ident:
        raise SystemExit("DiskJockeyAgent %s has no PRODUCT_BUNDLE_IDENTIFIER" % name)
if len({i for _, i in identifiers}) != 1:
    raise SystemExit("DiskJockeyAgent configurations disagree on PRODUCT_BUNDLE_IDENTIFIER: %r" % identifiers)
ident = identifiers[0][1]
req = re.search(r'agentRequirement:\s*String\s*\{\s*"(.*?)"\s*\}', swift, re.S)
if not req:
    raise SystemExit("DJAgentClient.agentRequirement not found")
text = req.group(1).replace('\\"', '"')
if ('identifier "%s"' % ident) not in text:
    raise SystemExit("DJAgentClient requirement does not pin identifier %s: %s" % (ident, text))
if 'anchor apple generic' not in text or 'certificate leaf[subject.OU]' not in text:
    raise SystemExit("DJAgentClient requirement lost its anchor/team checks: %s" % text)
PY
then ok "the app pins the agent's bundle identifier (matching the Xcode target) alongside anchor and team"
else fail "app-side XPC requirement does not pin the agent identifier built by the Xcode target"
fi

# 2. App-Group repair IPC refuses symbolic links instead of following them.
if grep -q 'O_NOFOLLOW' "$REPO/DiskJockeyLibrary/RepairWatcher.swift" \
    && grep -q 'S_ISREG' "$REPO/DiskJockeyLibrary/RepairWatcher.swift"; then
    ok "RepairWatcher opens request files with O_NOFOLLOW and requires a regular file"
else
    fail "RepairWatcher can follow a symlink planted in the shared App Group"
fi

# 3. EXT4 startFormat holds OperationLock and clamps the label to the 16-byte
#    ext4 superblock field.
if grep -q 'case format' "$REPO/DiskJockeyLibrary/OperationLock.swift" \
    && grep -q 'tryAcquire(.format)' "$REPO/DiskJockeyEXT4/EXT4Maintenance.swift" \
    && grep -q 'FilesystemFormatLabel.clamped' "$REPO/DiskJockeyEXT4/EXT4Maintenance.swift" \
    && grep -q 'opLock.finish' "$REPO/DiskJockeyEXT4/EXT4Maintenance.swift"; then
    ok "EXT4 startFormat locks the volume and clamps its label to 16 UTF-8 bytes"
else
    fail "EXT4 startFormat runs unlocked or does not clamp the 16-byte label"
fi

# 4. The OAuth loopback listener survives speculative/probe connections and
#    wrong-state callbacks instead of latching the first TCP connection.
LISTENER="$REPO/DiskJockeyApplication/Services/OAuth/OAuthLoopbackListener.swift"
COORDINATOR="$REPO/DiskJockeyApplication/Services/OAuth/OAuthCoordinator.swift"
if grep -q 'private let expectedState: String?' "$LISTENER" \
    && grep -q 'params\["state"\] == expectedState' "$LISTENER" \
    && grep -q 'private var connections: \[NWConnection\]' "$LISTENER" \
    && grep -q 'respondAndDiscard' "$LISTENER" \
    && ! grep -q 'if connection != nil' "$LISTENER" \
    && [ "$(grep -c 'OAuthLoopbackListener(expectedState: state)' "$COORDINATOR")" -eq 3 ]; then
    ok "OAuth loopback ignores probes and wrong-state callbacks until the matching redirect"
else
    fail "OAuth loopback can be aborted by the first local connection or a wrong-state callback"
fi

if [ "$fails" -gt 0 ]; then
    echo "residual-security-checklist: $fails check(s) failed" >&2
    exit 1
fi
echo "residual-security-checklist: all checks passed"
