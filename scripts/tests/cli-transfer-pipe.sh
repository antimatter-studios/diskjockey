#!/usr/bin/env bash
#
# cli-transfer-pipe.sh — the cross-driver verified transfer check is wired
# (diskjockey#616, from #379 and #389).
#
# The criterion: scripts/cli-transfer-pipe.sh exports a generated tree from
# every released fs.<fs> and imports it into every writable format with
# --verify --manifest, comparing each file's SHA-256 with the source; an
# import into a read-only format answers 3 before reading input and leaves
# the image byte-identical; a resumed run after a killed import re-copies only
# what the manifest does not prove; and every cell of
# docs/constellation/cli-transfer-capabilities.tsv is held to its release.
#
# The checker itself needs the released tools and their images, so it runs in
# its own advisory workflow. What this guard CAN prove, with nothing
# installed, is that the checker exists, that it declares the contract the
# issue names, and that nothing quietly substitutes a weaker one. A checker
# that is missing fails here, naming the work that provides it: nothing skips.
#
#   bash scripts/tests/cli-transfer-pipe.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$REPO/scripts/cli-transfer-pipe.sh"
TSV="$REPO/docs/constellation/cli-transfer-capabilities.tsv"

fails=0
ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

# ------------------------------------------------------------- 0. the subject
if [ ! -f "$SCRIPT" ]; then
    fail "scripts/cli-transfer-pipe.sh does not exist, so the verified transfer between released tools (#616, #379, #389) is unchecked; rust-fs-core ships export with --verify (core#273) and the drivers ship import (ext4#554, ntfs#844), and XFS has no transfer verb yet"
    echo
    echo "cli-transfer-pipe: $fails check(s) failed" >&2
    exit "$((fails > 0))"
fi
ok "scripts/cli-transfer-pipe.sh exists"

bash -n "$SCRIPT" 2>/dev/null \
    && ok "scripts/cli-transfer-pipe.sh parses" \
    || fail "scripts/cli-transfer-pipe.sh does not parse as bash"

# -------------------------------------------------------- 1. the contract itself
grep -q -- '--verify' "$SCRIPT" \
    && ok "the checker uses --verify" \
    || fail "scripts/cli-transfer-pipe.sh never passes --verify"
grep -q -- '--manifest' "$SCRIPT" \
    && ok "the checker uses --manifest" \
    || fail "scripts/cli-transfer-pipe.sh never passes --manifest"
grep -q 'sha256\|shasum -a 256' "$SCRIPT" \
    && ok "the checker compares SHA-256 digests" \
    || fail "scripts/cli-transfer-pipe.sh compares no SHA-256 digest"
grep -q 'export' "$SCRIPT" && grep -q 'import' "$SCRIPT" \
    && ok "the checker names both export and import" \
    || fail "scripts/cli-transfer-pipe.sh does not name both export and import"

# A read-only destination refuses with 3 before reading its input, and the
# refusal leaves the image byte-identical: both are stated in the checker, not
# left to whichever tool answers.
grep -q 'erofs' "$SCRIPT" && grep -q 'squashfs' "$SCRIPT" \
    && ok "the checker names the read-only formats it refuses into" \
    || fail "scripts/cli-transfer-pipe.sh does not name EROFS and SquashFS as read-only destinations"
grep -q '\bcmp\b' "$SCRIPT" \
    && ok "the checker compares the image against a copy taken before" \
    || fail "scripts/cli-transfer-pipe.sh does not prove the image is unchanged by a refusal"

# Resume skips a whole file only when its size and modification time match;
# a checker that claims partial-file continuation would be a different contract.
grep -qi 'resume' "$SCRIPT" \
    && ok "the checker states its resume semantics" \
    || fail "scripts/cli-transfer-pipe.sh does not state what resume skips"

# ------------------------------------------------------------ 2. the capabilities
if [ ! -f "$TSV" ]; then
    fail "docs/constellation/cli-transfer-capabilities.tsv does not exist, so no cell is held to a release"
else
    ok "docs/constellation/cli-transfer-capabilities.tsv exists"
    rows="$(grep -c . "$TSV")"
    [ "$rows" -ge 2 ] \
        && ok "the capabilities table has $rows rows" \
        || fail "the capabilities table has $rows rows; each format has one"
fi

# ---------------------------------------------------------------- 3. the wiring
if command -v ruby >/dev/null 2>&1; then
    ruby -ryaml -e '
        d = YAML.safe_load(File.read(ARGV[0]), aliases: true)
        t = (d["tasks"] || {})["test:cli-transfer-pipe"] or exit 1
        exit(Array(t["cmds"]).any? { |c| c.to_s.include?("scripts/cli-transfer-pipe.sh") } ? 0 : 1)
    ' "$REPO/chores.yml" 2>/dev/null \
        && ok "chore test:cli-transfer-pipe runs scripts/cli-transfer-pipe.sh" \
        || fail "chores.yml has no test:cli-transfer-pipe task running scripts/cli-transfer-pipe.sh"
else
    fail "ruby is required to read chores.yml, and it is missing"
fi

# The workflow that runs the checker is advisory: it tests other repositories'
# releases, so it can never report a required check.
if grep -rqs 'scripts/cli-transfer-pipe.sh' "$REPO/.github/workflows"; then
    ok "a workflow runs scripts/cli-transfer-pipe.sh"
else
    fail "no workflow runs scripts/cli-transfer-pipe.sh"
fi

echo
if [ "$fails" -eq 0 ]; then
    echo 'cli-transfer-pipe.sh: all checks passed'
else
    echo "cli-transfer-pipe.sh: $fails check(s) failed" >&2
fi
exit "$((fails > 0))"
