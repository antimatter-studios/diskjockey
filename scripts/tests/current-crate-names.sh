#!/usr/bin/env bash
# DiskJockey #620: the bundle inputs and build tooling describe crates by their
# published names so maintainers can find the packages the app links.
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

check_names "build scripts and bundle manifests" '\bam-(fs-|img-|disk-|partitions\b|lzo1x\b)' \
    scripts/add-fs-target.rb scripts/build-blk.probe.sh scripts/check-bundle-floors.sh \
    rust-bundles/*/Cargo.toml
check_names "bundle lockfiles" '^name = "am-' rust-bundles/*/Cargo.lock

if (( fails == 0 )); then
    echo "current-crate-names.sh: all checks passed"
fi
exit $(( fails > 0 ))
