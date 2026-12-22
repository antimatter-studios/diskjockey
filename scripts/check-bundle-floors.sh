#!/usr/bin/env bash
#
# check-bundle-floors.sh — refuse a committed bundle lockfile that resolves
# rust-fs-core, or an image-container crate, below the minimum this project has
# actually verified.
#
# WHY THIS EXISTS RATHER THAN RELYING ON the guards' pre-commit rust-deps-pinned.
# That hook's `cargo metadata --locked` check (part 4) asks "is this lockfile
# still valid against these manifests" -- it passes as long as the LOCKED
# rust-fs-core version still satisfies whatever the LOCKED rust-fs-btrfs
# (etc.) required when published. Before the rename, six bundles stayed
# on core 0.2.2 for eight releases because it was a valid resolution when
# locked. The check stayed green while they missed a silent-wrong-bytes
# fix in 0.2.5. Greptile caught this on #77. See diskjockey#90.
#
# So this asks a different, narrower question: not "is the lock internally
# consistent" but "does it name a version we have actually decided is the
# floor." FLOORS below holds that floor per crate, bumped by hand when a fix
# in the crate is judged to matter to this project -- the same way
# SIBLING_PINS.txt is bumped by hand for go-networkfs. It is not a general
# "warn about anything behind latest" check; that is a different, harder
# problem (a floor that always trails whatever crates.io just published is
# not a policy anyone would follow), and it is not this script's job to
# invent one -- see the note on agent-skills#34 in the issue this closes.
#
# Usage:  scripts/check-bundle-floors.sh
#         scripts/check-bundle-floors.sh --self-test
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"

# Bumped by hand, one line per crate: the crate, its floor, and why.
#
# Before the rename to rust-fs-core, core 0.2.10 included the GPT slice fix
# for silent wrong bytes from diskjockey#90 (core CHANGELOG 0.2.5). It also
# included the fixes from 0.2.8 and 0.2.9 and the oversize-slice fix from
# the pre-0.2.10 Unreleased section.
#
# rust-fs-core 0.3.17 (#587). Not a fix: a floor recording that every bundle
# and the agent's image reader now resolve ONE core. The bundles had drifted
# to two -- six on 0.3.11, XFS on 0.3.13, the agent on 0.3.14 -- so the app
# carried three cores, three stds and three copies of every image reader.
# 0.3.12 to 0.3.17 are CLI and transfer work, none of it on the read path the
# FSKit extensions use, so nothing here depends on them; what the floor buys
# is that `cargo update` in one bundle cannot quietly walk back off the
# alignment. It is a floor and not a requirement because each bundle is its own
# staticlib: one core per bundle, not one core for all of them.
#
# THE IMAGE CRATES (#277). Every bundle links all four, and the EXT4 and
# NTFS extensions open .qcow2/.vhd/.vhdx/.vmdk images through them. They sat
# one and two breaking releases behind with nothing to notice, which is the
# shape #90 was, so they have floors too. Their 0.6.1 / 0.5.1 releases carry
# no library change over the 0.6.0 / 0.5.0 floors below -- CI, docs and the
# release tooling only -- so the floors are unchanged and the manifests name
# the newer versions anyway. These fixes shipped before the crate rename:
#   VMDK  0.4.0  Concurrent writes lost data while reporting success. A
#                zeroed grain read as the descriptor. The grain-table
#                cache used the slot alone as its key.
#   VHDX  0.4.0  The reader replayed an unparseable log format and accepted
#                an unknown Required region.
#   QCOW2 0.5.0  Allocating a cluster wrote past the device's end.
#   VHD   0.4.0  create_fixed's size agrees with its CHS geometry. The
#                bundles moved to this release for the write-path fix.
# The first releases under the rust-* names carried these fixes when the
# crates were renamed on 2026-10-06 (docs/constellation/naming-discussion.md).
FLOORS=(
    "rust-fs-core 0.3.17"
    "rust-img-qcow2 0.6.0"
    "rust-img-vhd 0.6.0"
    "rust-img-vhdx 0.6.0"
    "rust-img-vmdk 0.5.0"
)

# DRIVER FLOORS bind one bundle each: dj-<fs>-bundle links rust-fs-<fs>, and no
# other bundle does.
#
# rust-fs-erofs 0.6.0 (#600). The bundle was held at 0.4.1 until the image
# readers were released on the same core generation, and so lacked:
#   0.5.1  an inlined compressed tail did not set ztailpacking, so Linux 6.1
#          returned an I/O error for the file (rust-fs-erofs#266).
#   0.6.0  a compact inode's mtime read as zero, not the superblock's build
#          time (rust-fs-erofs#252); a compressed file whose xattrs end 4 bytes
#          past a boundary failed to decompress (rust-fs-erofs#256).
DRIVER_FLOORS=(
    "rust-fs-erofs 0.6.0"
)

# Compare two dotted-numeric versions field by field. Returns 0 (true) if
# $1 >= $2.
#
# NOT A STRING COMPARISON. "0.2.9" > "0.2.10" as strings -- the '9' sorts
# after the '1' -- which is exactly backwards, and a version-floor check
# built on `[[ "$v" > "$min" ]]` would pass a genuinely stale 0.2.9 against
# a 0.2.10 floor while looking correct on every version pair someone
# actually tries by hand (single-digit patch numbers). See --self-test.
version_ge() {
    local a="$1" b="$2"
    local -a af bf
    IFS='.' read -r -a af <<<"$a"
    IFS='.' read -r -a bf <<<"$b"
    local i n
    n=${#af[@]}
    [ "${#bf[@]}" -gt "$n" ] && n=${#bf[@]}
    for ((i = 0; i < n; i++)); do
        local av=${af[i]:-0} bv=${bf[i]:-0}
        if ((10#$av > 10#$bv)); then
            return 0
        elif ((10#$av < 10#$bv)); then
            return 1
        fi
    done
    return 0 # equal
}

# Every version resolved for crate $2 in one Cargo.lock, one per line.
# Empty if the package is not present at all -- a bundle that stopped
# depending on it entirely is not this script's problem to diagnose further,
# and a non-empty-required check downstream will refuse to treat that as a pass.
#
# ALL OF THEM, NOT THE FIRST (#129). This printed the first match and
# exited, so a second `[[package]]` block -- one crate on 0.2, another on
# 0.3 -- was never compared or reported. A lockfile holds one block per
# resolved version, and two resolutions link two copies of the core's Rust
# runtime into one staticlib: the duplicate `_rust_eh_personality` this
# per-bundle layout exists to prevent.
locked_versions() {
    local lockfile="$1" crate="$2"
    awk -v want="name = \"$crate\"" '
        /^\[\[package\]\]/ { hit = 0 }
        $0 == want { hit = 1; next }
        hit && /^version = / { v = $0; gsub(/^version = "|"$/, "", v); print v; hit = 0 }
    ' "$lockfile"
}

if [ "${1:-}" = "--self-test" ]; then
    fail=0
    check() {
        local a="$1" b="$2" want="$3" got
        if version_ge "$a" "$b"; then got=true; else got=false; fi
        if [ "$got" != "$want" ]; then
            echo "SELF-TEST FAILED: version_ge($a, $b) = $got, want $want" >&2
            fail=1
        fi
    }
    # THE TRAP ITSELF: single-digit patch below a double-digit one. A
    # string comparison gets every one of these backwards.
    check "0.2.9" "0.2.10" false
    check "0.2.10" "0.2.9" true
    check "0.9.9" "0.10.0" false
    check "1.2.3" "1.2.3" true
    check "1.2.3" "1.2.4" false
    check "1.2.4" "1.2.3" true
    check "2.0.0" "1.99.99" true
    check "0.2.2" "0.2.10" false
    check "0.2.10" "0.2.2" true
    # A missing field defaults to 0, so a bare "1.2" compares as "1.2.0".
    check "1.2" "1.2.0" true
    check "1.2" "1.2.1" false
    if [ "$fail" -eq 0 ]; then
        echo "version_ge behaves correctly on every case, including the string-compare trap"
    fi
    exit "$fail"
fi

fail=0
found_any=0
for bundle in "$root"/rust-bundles/dj-*-bundle; do
    lockfile="$bundle/Cargo.lock"
    [ -f "$lockfile" ] || continue
    found_any=1
    name=$(basename "$bundle")
    fs=${name#dj-}; fs=${fs%-bundle}
    floors=("${FLOORS[@]}")
    for floor in "${DRIVER_FLOORS[@]}"; do
        if [ "${floor% *}" = "rust-fs-$fs" ]; then floors+=("$floor"); fi
    done
    for floor in "${floors[@]}"; do
        crate="${floor% *}"
        minimum="${floor#* }"
        versions=$(locked_versions "$lockfile" "$crate")
        if [ -z "$versions" ]; then
            echo "[deps] $name: $crate not found in Cargo.lock -- cannot verify the pin" >&2
            fail=1
            continue
        fi
        # ONE RESOLUTION PER BUNDLE, checked before the floor: two that both
        # clear it are still two copies in one staticlib -- two Rust runtimes
        # for the core, and every #[no_mangle] export twice for an image crate.
        # Looping the floor check over each would pass exactly the lockfile
        # this refuses.
        if [ "$(printf '%s\n' "$versions" | wc -l | tr -d ' ')" -gt 1 ]; then
            echo "[deps] $name: Cargo.lock resolves $crate more than once: $(printf '%s\n' "$versions" | tr '\n' ' ')" >&2
            echo "       One per bundle. Align the sibling crates' $crate requirements, then cargo update -p $crate." >&2
            fail=1
            continue
        fi
        v="$versions"
        if ! version_ge "$v" "$minimum"; then
            echo "[deps] $name: $crate $v is below the required floor $minimum" >&2
            echo "       Fix: raise $crate in $bundle/Cargo.toml, (cd $bundle && cargo update -p $crate) && git add $lockfile" >&2
            fail=1
        fi
    done
done

# Non-emptiness first. A glob that matched nothing would report success
# having checked zero bundles -- an empty result read as a clean bill of
# health is the same shape of mistake this issue itself is about.
if [ "$found_any" -eq 0 ]; then
    echo "[deps] no rust-bundles/dj-*-bundle directories found -- nothing was checked" >&2
    exit 1
fi

# THE CLI PIN IS THE RELEASE THE BUNDLE LINKS. scripts/install-cli-capabilities.sh
# downloads whatever tag SIBLING_PINS.txt names and cli-capability-matrix.sh
# runs it, recording what the driver can do. A tag ahead of the bundle credits
# the app with capabilities its linked library does not have; one behind hides
# capabilities it does. Both are silent -- the matrix passes either way -- so
# the two are compared here, by name.
#
# Only for the crates that have a CLI release, which is every filesystem
# driver and no image crate.
cli_pins=0
for bundle in "$root"/rust-bundles/dj-*-bundle; do
    lockfile="$bundle/Cargo.lock"
    [ -f "$lockfile" ] || continue
    name=$(basename "$bundle")
    # dj-<fs>-bundle -> rust-fs-<fs>
    fs=${name#dj-}; fs=${fs%-bundle}
    crate="rust-fs-$fs"
    case "$crate" in
        rust-fs-agent | rust-fs-image-reader) continue ;;
    esac
    [ -f "$root/SIBLING_PINS.txt" ] || continue
    pin=$(awk -v want="$crate" '$1 == want { print $2 }' "$root/SIBLING_PINS.txt")
    [ -n "$pin" ] || continue # a bundle whose driver has no CLI pin
    cli_pins=$((cli_pins + 1))
    linked=$(locked_versions "$lockfile" "$crate")
    if [ -z "$linked" ]; then
        echo "[deps] $name: no $crate in Cargo.lock to compare the CLI pin with" >&2
        fail=1
        continue
    fi
    if [ "v$linked" != "$pin" ]; then
        echo "[deps] $name: SIBLING_PINS.txt pins $crate's CLI at $pin, but the bundle links $linked" >&2
        echo "       The capability matrix runs the pinned release, so it would report a" >&2
        echo "       different driver from the one the app ships. Pin the release this" >&2
        echo "       bundle links, or move the bundle to $pin." >&2
        fail=1
    fi
done

# A loop that matched no CLI pin reports success having compared nothing.
if [ "$cli_pins" -eq 0 ]; then
    echo "[deps] no filesystem bundle was compared with a SIBLING_PINS.txt CLI pin -- nothing was checked" >&2
    exit 1
fi

if [ "$fail" -eq 0 ]; then
    echo "all bundle lockfiles pin each crate once, at or above its floor: ${FLOORS[*]} ${DRIVER_FLOORS[*]}"
    echo "and each filesystem CLI pin names the release its bundle links ($cli_pins bundles)"
fi
exit "$fail"
