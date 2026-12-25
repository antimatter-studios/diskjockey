#!/usr/bin/env bash
#
# check-bundle-floors.sh (test) — one rust-fs-core per bundle (diskjockey#129),
# and every floored crate at or above its floor (#277).
#
# `locked_version` printed the FIRST rust-fs-core version in a Cargo.lock and
# exited, so a second resolution was never compared and never reported. Two
# resolutions link two copies of the core's Rust runtime into one staticlib
# (the duplicate `_rust_eh_personality` the per-bundle layout exists to
# avoid), so the plurality itself is the failure -- two cores that both
# clear the floor are still refused.
#
# The script derives its root from its own path, so it is copied into a
# scratch tree with fixture lockfiles. Each run copies the current script.
#
# The image crates are floored too (#277), so every fixture lockfile carries
# them at their floors, and a case below proves each is checked.
#
#   bash scripts/tests/check-bundle-floors.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fails=0
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT

ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

pkg() { printf '[[package]]\nname = "%s"\nversion = "%s"\nsource = "registry+https://github.com/rust-lang/crates.io-index"\n\n' "$1" "$2"; }
floors="$(sed -n '/^FLOORS=(/,/^)/p' "$REPO/scripts/check-bundle-floors.sh" | grep -oE '"[a-z0-9-]+ [0-9.]+"' | tr -d '"')"
floor_of() { printf '%s\n' "$floors" | awk -v c="$1" '$1 == c { print $2 }'; }
floor="$(floor_of rust-fs-core)"
# lock <case> <core versions...>: a one-bundle tree whose lockfile resolves
# them, beside every other floored crate at its floor -- or, for one crate
# named in $OVERRIDE as "crate v1 [v2]", at those versions instead ("DROP"
# leaves it out).
#
# The tree carries a SIBLING_PINS.txt and a rust-fs-test package, because the
# script now also holds each filesystem CLI pin to the release its bundle
# links. $CLI_PIN is that pin, or "" to leave the file out; $TEST_DRIVER is
# the version the bundle resolves.
CLI_PIN="v9.9.9"
TEST_DRIVER="9.9.9"
lock() {
    local c="$1"; shift
    local d="$sandbox/$c"
    mkdir -p "$d/scripts" "$d/rust-bundles/dj-test-bundle"
    cp "$REPO/scripts/check-bundle-floors.sh" "$d/scripts/"
    {
        printf 'version = 3\n\n'
        pkg rust-fs-btrfs 0.6.2
        [ "$TEST_DRIVER" = DROP ] || pkg rust-fs-test "$TEST_DRIVER"
        local v; for v in "$@"; do pkg rust-fs-core "$v"; done
        local crate min
        while read -r crate min; do
            [ "$crate" = rust-fs-core ] && continue
            if [ "${OVERRIDE%% *}" = "$crate" ]; then
                for v in ${OVERRIDE#* }; do [ "$v" = DROP ] || pkg "$crate" "$v"; done
            else
                pkg "$crate" "$min"
            fi
        done <<<"$floors"
        pkg libc 0.2.150
    } > "$d/rust-bundles/dj-test-bundle/Cargo.lock"
    if [ -n "$CLI_PIN" ]; then
        printf '# fixture pins\nrust-fs-test %s\n' "$CLI_PIN" > "$d/SIBLING_PINS.txt"
    fi
    OUT="$(bash "$d/scripts/check-bundle-floors.sh" 2>&1)"; RC=$?
}
OVERRIDE=""
[ -n "$floor" ] && [ "$(printf '%s\n' "$floors" | wc -l)" -ge 5 ] \
    && ok "the floors are read from the script: $(printf '%s' "$floors" | tr '\n' ',')" \
    || fail "could not read FLOORS out of scripts/check-bundle-floors.sh: '$floors'"

echo "check-bundle-floors: one of each crate, at or above its floor (core $floor)"

lock single-ok "$floor"
[ "$RC" = 0 ] && ok "one core at the floor passes" || fail "one core at the floor was refused (rc=$RC): $OUT"

lock single-low 0.2.2
[ "$RC" != 0 ] && ok "control: one core below the floor is refused" || fail "control: one core below the floor passed"

lock two-low-second "$floor" 0.2.2
[ "$RC" != 0 ] && ok "a second, older core after a conforming one is refused" \
    || fail "a second core (0.2.2) after a conforming one passed unexamined"

lock two-conforming "$floor" 9.0.0
if [ "$RC" != 0 ]; then ok "two cores that both clear the floor are still refused"
else fail "two conforming cores passed: two Rust runtimes in one staticlib"; fi
case "$OUT" in
    *"$floor"*"9.0.0"*|*"9.0.0"*"$floor"*) ok "the refusal names both versions" ;;
    *) fail "the refusal does not name both versions: $OUT" ;;
esac

vmdk="$(floor_of rust-img-vmdk)"
OVERRIDE="rust-img-vmdk 0.3.5" lock vmdk-low "$floor"
[ "$RC" != 0 ] && [[ "$OUT" == *"rust-img-vmdk 0.3.5 is below the required floor $vmdk"* ]] \
    && ok "an image crate below its floor is refused, by name" \
    || fail "rust-img-vmdk 0.3.5 against a floor of $vmdk was not refused by name (rc=$RC): $OUT"
OVERRIDE="rust-img-qcow2 $(floor_of rust-img-qcow2) 9.0.0" lock qcow2-twice "$floor"
[ "$RC" != 0 ] && [[ "$OUT" == *"resolves rust-img-qcow2 more than once"* ]] \
    && ok "an image crate resolved twice is refused: its C exports would link twice" \
    || fail "two rust-img-qcow2 resolutions passed (rc=$RC): $OUT"
OVERRIDE="rust-img-vhdx DROP"
lock vhdx-missing "$floor"
[ "$RC" != 0 ] && [[ "$OUT" == *"rust-img-vhdx not found in Cargo.lock"* ]] \
    && ok "control: a lockfile missing a floored crate is refused, by name" \
    || fail "a lockfile without rust-img-vhdx passed"
OVERRIDE=""

# THE CLI PIN IS THE RELEASE THE BUNDLE LINKS. The matrix runs the pinned
# binary and records what the driver can do, so a pin ahead of the bundle
# credits the app with capabilities its linked library lacks, and one behind
# hides capabilities it has. Both pass silently, so both are refused here.
echo
echo "check-bundle-floors: each filesystem CLI pin names the release its bundle links"

CLI_PIN="v9.9.9" lock cli-pin-matches "$floor"
[ "$RC" = 0 ] && [[ "$OUT" == *"each filesystem CLI pin names the release"* ]] \
    && ok "a pin equal to the linked release passes" \
    || fail "a matching CLI pin was refused (rc=$RC): $OUT"

CLI_PIN="v9.9.10" lock cli-pin-ahead "$floor"
[ "$RC" != 0 ] && [[ "$OUT" == *"pins rust-fs-test's CLI at v9.9.10, but the bundle links 9.9.9"* ]] \
    && ok "a pin ahead of the linked release is refused, naming both" \
    || fail "a CLI pin ahead of the bundle passed (rc=$RC): $OUT"

CLI_PIN="v9.9.8" lock cli-pin-behind "$floor"
[ "$RC" != 0 ] && ok "a pin behind the linked release is refused" \
    || fail "a CLI pin behind the bundle passed (rc=$RC): $OUT"

# A bundle whose driver has no CLI pin is skipped -- but the tree must still
# have compared something, so this case carries a second, pinned bundle. A
# one-bundle tree with no pins at all is the control below.
CLI_PIN="" lock cli-pin-absent "$floor"
mkdir -p "$sandbox/cli-pin-absent/rust-bundles/dj-other-bundle"
{ cat "$sandbox/cli-pin-absent/rust-bundles/dj-test-bundle/Cargo.lock"; pkg rust-fs-other 1.0.0; } \
    > "$sandbox/cli-pin-absent/rust-bundles/dj-other-bundle/Cargo.lock"
printf 'rust-fs-other v1.0.0\n' >> "$sandbox/cli-pin-absent/SIBLING_PINS.txt"
OUT="$(bash "$sandbox/cli-pin-absent/scripts/check-bundle-floors.sh" 2>&1)"; RC=$?
[ "$RC" = 0 ] && ok "a bundle whose driver has no CLI pin is skipped, not failed" \
    || fail "a bundle with no CLI pin failed (rc=$RC): $OUT"

# The control for the whole loop: nothing compared must not read as a pass.
mkdir -p "$sandbox/no-pins/scripts" "$sandbox/no-pins/rust-bundles/dj-test-bundle"
cp "$REPO/scripts/check-bundle-floors.sh" "$sandbox/no-pins/scripts/"
cp "$sandbox/cli-pin-matches/rust-bundles/dj-test-bundle/Cargo.lock" \
   "$sandbox/no-pins/rust-bundles/dj-test-bundle/Cargo.lock"
OUT="$(bash "$sandbox/no-pins/scripts/check-bundle-floors.sh" 2>&1)"; RC=$?
[ "$RC" != 0 ] && [[ "$OUT" == *"nothing was checked"* ]] \
    && ok "control: no CLI pin compared at all is refused, not passed" \
    || fail "a tree with no CLI pin anywhere passed having compared nothing (rc=$RC): $OUT"

TEST_DRIVER="DROP" CLI_PIN="v9.9.9" lock cli-driver-missing "$floor"
[ "$RC" != 0 ] && [[ "$OUT" == *"no rust-fs-test in Cargo.lock"* ]] \
    && ok "a pin with no linked release to compare is refused, by name" \
    || fail "a CLI pin with no driver in the lockfile passed (rc=$RC): $OUT"
TEST_DRIVER="9.9.9"
CLI_PIN="v9.9.9"

# A DRIVER FLOOR BINDS ITS OWN BUNDLE ONLY (#600, #612). The EROFS bundle sat
# at 0.4.1, without the 0.5.0 and 0.6.0 reader fixes, while the image readers
# it links were on an older core. The case is this repository's own lockfile
# with the driver put back at 0.4.1, so it also proves the floor is looked up
# by the real bundle's name.
echo
echo "check-bundle-floors: the EROFS bundle stays at or above the reader fixes"

erofs_lock() { # erofs_lock <case> <version>
    local d="$sandbox/$1"
    mkdir -p "$d/scripts" "$d/rust-bundles/dj-erofs-bundle"
    cp "$REPO/scripts/check-bundle-floors.sh" "$d/scripts/"
    awk -v v="$2" '
        $0 == "name = \"rust-fs-erofs\"" { print; hit = 1; next }
        hit && /^version = / { print "version = \"" v "\""; hit = 0; next }
        { print }
    ' "$REPO/rust-bundles/dj-erofs-bundle/Cargo.lock" > "$d/rust-bundles/dj-erofs-bundle/Cargo.lock"
    printf 'rust-fs-erofs v%s\n' "$2" > "$d/SIBLING_PINS.txt"
    OUT="$(bash "$d/scripts/check-bundle-floors.sh" 2>&1)"; RC=$?
}
erofs_lock erofs-0.4.1 0.4.1
[ "$RC" != 0 ] && [[ "$OUT" == *"dj-erofs-bundle: rust-fs-erofs 0.4.1 is below the required floor"* ]] \
    && ok "rust-fs-erofs 0.4.1 is refused, by name" \
    || fail "the EROFS bundle at rust-fs-erofs 0.4.1 was not refused by name (rc=$RC): $OUT"
erofs_lock erofs-newer 99.0.0
[ "$RC" = 0 ] && ok "control: the same lockfile with a newer driver passes" \
    || fail "the EROFS lockfile with a newer driver was refused (rc=$RC): $OUT"

bash "$REPO/scripts/check-bundle-floors.sh" --self-test >/dev/null 2>&1 \
    && ok "--self-test still passes" || fail "--self-test fails"

echo
if [ "$fails" = 0 ]; then
    echo "check-bundle-floors: all checks passed"
else
    echo "check-bundle-floors: $fails check(s) failed" >&2
fi
exit "$fails"
