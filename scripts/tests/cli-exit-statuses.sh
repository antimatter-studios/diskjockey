#!/usr/bin/env bash
# The CLI contract names one exit status per kind of answer, for fs.<fs> too.
#
# fsck.* had its statuses written down; fs.<fs> did not, and the drivers
# drifted: a non-empty `rmdir` exited 1 from fs.ext4 and 3 from fs.btrfs, so a
# script driving both could not tell a refusal from a failure (#390). The
# contract's table is what every driver is held to, so it has to name each
# status, and the refusal a volume's state causes has to be its own row,
# covering every namespace verb.
#
# The statuses are rust-fs-core's: `cli::output` exports one `EXIT_*`
# constant per row. An operation that completed with data it could not
# recover exits 5, `partial` (rust-fs-core#357), and its row names the
# constant; a refusal exits 4, `refused`, and that row names its constant too.
# Both directions are held: every constant in the core checkout beside this one
# ($FS_CORE_ROOT, else ../rust-fs-core) must have a row carrying its value,
# and every `cli::output::EXIT_*` constant the doc names must be one the core
# checkout exports, so a doc that names a status nobody ships reads exactly
# like one that ships (#627). Both failures are proven against a scratch copy,
# because a gate that cannot fail is indistinguishable from no gate.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DOC="$REPO/docs/cli-tooling-design.md"
OUTPUT="${FS_CORE_ROOT:-$REPO/../rust-fs-core}/src/cli/output.rs"

fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1" >&2; fails=$((fails + 1)); }

row() { grep -E "^ *\| *\`?$1\`? *\|" "$2" | head -n 1; }

# verify DOC OUTPUT: every assertion, each printing ok/FAIL, and the count it
# found as the exit status. The count is kept in the caller so the scratch
# copies can be held to the same assertions without printing theirs.
verify() {
    local doc="$1" output="$2" saved="$fails" n
    fails=0

    for status in 0:success 1:failed 2:usage 3:unsupported 4:refused 5:partial; do
        local code="${status%%:*}" name="${status#*:}" line
        line="$(row "$code" "$doc")"
        if [ -n "$line" ] && grep -qi "$name" <<<"$line"; then
            ok "the fs.<fs> exit table names $code as $name"
        else
            bad "the fs.<fs> exit table has no $code ($name) row: '${line}'"
        fi
    done

    local refused
    refused="$(row 4 "$doc")"
    for verb in rm rmdir mv ln mkdir truncate 'write --at'; do
        if grep -qF "\`$verb\`" <<<"$refused"; then
            ok "the refused row covers \`$verb\`"
        else
            bad "the refused row does not name \`$verb\`"
        fi
    done

    for pair in 4:EXIT_REFUSED 5:EXIT_PARTIAL; do
        local code="${pair%%:*}" constant="${pair#*:}"
        if grep -qF "\`cli::output::$constant\`" <<<"$(row "$code" "$doc")"; then
            ok "the $code row names \`cli::output::$constant\`"
        else
            bad "the $code row does not name \`cli::output::$constant\`"
        fi
    done

    if [ ! -f "$output" ]; then
        bad "$output does not exist: check rust-fs-core out beside this repository, or set FS_CORE_ROOT"
    else
        local constants
        constants="$(grep -E '^pub const EXIT_[A-Z_]+: u8 = [0-9]+;' "$output")"
        if [ -z "$constants" ]; then
            bad "$output exports no EXIT_* constant"
        fi
        local _ name _ _ value
        while read -r _ _ name _ _ value; do
            [ -n "${name:-}" ] || continue
            name="${name%:}" value="${value%;}"
            if [ -n "$(row "$value" "$doc")" ]; then
                ok "core's $name ($value) has a row in the fs.<fs> exit table"
            else
                bad "core's $name ($value) has no row in the fs.<fs> exit table"
            fi
        done <<<"$constants"

        # The direction nothing checked: the doc naming a status the core
        # checkout cannot return read exactly like a status it can.
        local named constant
        named="$(grep -oE 'cli::output::EXIT_[A-Z_]+' "$doc" | sed 's/.*:://' | sort -u)"
        if [ -z "$named" ]; then
            bad "the doc names no \`cli::output::EXIT_*\` constant"
        fi
        while read -r constant; do
            [ -n "${constant:-}" ] || continue
            if grep -qE "^pub const ${constant}: u8 = [0-9]+;" "$output"; then
                ok "the doc's $constant is exported by core"
            else
                bad "the doc names $constant and $output does not export it"
            fi
        done <<<"$named"
    fi

    n="$fails"
    fails="$saved"
    return "$n"
}

verify "$DOC" "$OUTPUT"
fails=$?

# The same assertions against a scratch copy, so each direction is shown to
# fail rather than assumed to: the doc and a core exporting the same five
# constants pass, and each side losing one of them is refused.
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/core/src/cli"
cp "$DOC" "$TMP/doc.md"
CORE="$TMP/core/src/cli/output.rs"
cat > "$CORE" <<'RS'
pub const EXIT_FAILED: u8 = 1;
pub const EXIT_USAGE: u8 = 2;
pub const EXIT_UNSUPPORTED: u8 = 3;
pub const EXIT_REFUSED: u8 = 4;
pub const EXIT_PARTIAL: u8 = 5;
RS

expect() {
    local what="$1" want="$2" rc
    verify "$TMP/doc.md" "$CORE" >/dev/null 2>&1
    rc=$?
    case "$want" in
        zero)    [ "$rc" -eq 0 ] && ok "$what" || bad "$what: expected a pass, got $rc failure(s)" ;;
        nonzero) [ "$rc" -ne 0 ] && ok "$what" || bad "$what: expected a failure, got a pass" ;;
    esac
}

expect "a doc and a core that agree pass in the scratch copy" zero

grep -v '^pub const EXIT_REFUSED: u8 = 4;$' "$CORE" > "$TMP/output.rs"
mv "$TMP/output.rs" "$CORE"
expect "a doc naming a constant the core copy does not export is refused" nonzero
cat > "$CORE" <<'RS'
pub const EXIT_FAILED: u8 = 1;
pub const EXIT_USAGE: u8 = 2;
pub const EXIT_UNSUPPORTED: u8 = 3;
pub const EXIT_REFUSED: u8 = 4;
pub const EXIT_PARTIAL: u8 = 5;
RS

grep -vE '^ *\| *5 *\|' "$TMP/doc.md" > "$TMP/doc.md.edit"
mv "$TMP/doc.md.edit" "$TMP/doc.md"
expect "a constant the core copy exports with no doc row is refused" nonzero

[ "$fails" -eq 0 ] || exit 1
echo "cli-exit-statuses: all checks passed"
