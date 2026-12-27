#!/usr/bin/env bash
# DiskJockey #620: the bundle inputs and build tooling describe crates by their
# published names so maintainers can find the packages the app links, and the
# guard rejects the retired `am-` prefix in any current crate declaration.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
fails=0

ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

check_names() {
    local description="$1" pattern="$2" rc
    shift 2
    grep -nHE "$pattern" "$@"
    rc=$?
    case "$rc" in
        0) fail "$description contain former crate names" ;;
        1) ok "$description use the published crate names" ;;
        *) fail "could not check $description (grep exit $rc)" ;;
    esac
}

# Any `am-` crate is retired, not only the names that existed when the
# migration happened.
CRATE_NAME='\bam-[a-z0-9][a-z0-9-]*'
LOCK_NAME='^name = "am-'

check_names "build scripts and bundle manifests" "$CRATE_NAME" \
    scripts/add-fs-target.rb scripts/build-blk.probe.sh scripts/check-bundle-floors.sh \
    rust-bundles/*/Cargo.toml
check_names "bundle lockfiles" "$LOCK_NAME" rust-bundles/*/Cargo.lock

if printf '%s\n' \
    'am-fs-core = "0.2"' \
    'name = "am-lz4-flex"' \
    'am-disk-partitions = { path = "../disk-partitions" }' |
    grep -qE "$CRATE_NAME"; then
    ok "the manifest pattern rejects any am- crate name"
else
    fail "the manifest pattern does not reject an am- crate name"
fi
if printf '%s\n' 'name = "rust-fs-core"' 'name = "rust-lz4-flex"' |
    grep -qE "$CRATE_NAME"; then
    fail "the manifest pattern rejects a published crate name"
else
    ok "the manifest pattern accepts published crate names"
fi
if printf '%s\n' 'name = "am-fs-core"' | grep -qE "$LOCK_NAME"; then
    ok "the lockfile pattern rejects any am- package name"
else
    fail "the lockfile pattern does not reject an am- package name"
fi
if printf '%s\n' 'name = "rust-fs-core"' | grep -qE "$LOCK_NAME"; then
    fail "the lockfile pattern rejects a published package name"
else
    ok "the lockfile pattern accepts published package names"
fi

if (( fails == 0 )); then
    echo "current-crate-names: all checks passed"
fi
exit $(( fails > 0 ))
