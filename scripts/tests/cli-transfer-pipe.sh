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

# ------------------------------------------------- 4. the checker's own verdicts
# The released tools are not installed here, so the checker runs against stub
# tools that satisfy the contract with --no-install. A stub keeps its files in
# sidecars beside the image, never in it, so a refusal leaves the image
# byte-identical too. The contract case passes; a digest mismatch, an exit 2,
# a supported option answering 3 and a missing tool each fail the checker.
sandbox="$(mktemp -d "${TMPDIR:-/tmp}/cli-transfer-pipe-guard.XXXXXX")" || {
    fail "the checker verdict sandbox could not be made"
    sandbox=
}
if [ -n "$sandbox" ]; then
    trap 'rm -rf "$sandbox"' EXIT

    cat > "$sandbox/tool" <<'STUB'
#!/usr/bin/env bash
set -u
name="${0##*/}"
mode="${STUB_MODE:-ok}"

case "$name" in
    sleep) exit 0 ;;
    mkfs.ext4|mkfs.ntfs|mkfs.xfs|mkfs.btrfs)
        printf '%s\n' "$name" > "${!#}" || exit 1
        exit 0 ;;
    mkfs.erofs)
        printf 'erofs\n' > "${3:?}" || exit 1
        exit 0 ;;
    mksquashfs)
        printf 'squashfs\n' > "${2:?}" || exit 1
        exit 0 ;;
    bcachefs) exit 0 ;;
    fs.*) ;;
    *) exit 2 ;;
esac

fmt="${name#fs.}"
for a in "$@"; do
    if [ "$a" = --help ] || [ "$a" = -h ]; then
        printf 'Usage: %s <TARGET> <COMMAND>\nCommands: import export\n' "$name"
        printf 'Options:\n  --verify\n  --recursive\n  --manifest <FILE>\n  --preserve <WHAT>\n'
        exit 0
    fi
done

image="${1:-}" verb="${2:-}"
if [ -z "$image" ] || [ -z "$verb" ]; then exit 2; fi
shift 2
recursive=0 manifest=0 pos=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --recursive) recursive=1; shift ;;
        --manifest) manifest=1; shift; [ "$#" -gt 0 ] && shift ;;
        --manifest=*) manifest=1; shift ;;
        --preserve=*) shift ;;
        --preserve) shift; [ "$#" -gt 0 ] && shift ;;
        --verify|--replace|--json|--text) shift ;;
        --max-depth) shift; [ "$#" -gt 0 ] && shift ;;
        --*) shift ;;
        *) pos+=("$1"); shift ;;
    esac
done

if [ "$fmt" = erofs ] || [ "$fmt" = squashfs ]; then
    [ "$verb" = import ] && exit 3
    exit 3
fi

if [ "$mode" = exit2 ] && [ "$fmt" = ext4 ] && [ "$verb" = import ] &&
    [ "$recursive" = 0 ] && [ "$manifest" = 0 ]; then
    exit 2
fi
if [ "$mode" = exit3 ] && [ "$fmt" = ext4 ] && [ "$verb" = import ] &&
    [ "$recursive" = 0 ] && [ "$manifest" = 0 ]; then
    exit 3
fi

case "$verb" in
    import)
        if [ "$manifest" = 1 ]; then
            exit 0
        elif [ "$recursive" = 1 ]; then
            rm -rf "$image.tree" && mkdir -p "$image.tree" &&
                cp -a "${pos[0]:?}"/. "$image.tree"/ || exit 1
            exit 0
        else
            cp "${pos[0]:?}" "$image.file" || exit 1
            exit 0
        fi ;;
    export)
        if [ "$recursive" = 1 ]; then
            rm -rf "${pos[1]:?}" && mkdir -p "${pos[1]:?}" &&
                cp -a "$image.tree"/. "${pos[1]:?}"/ || exit 1
            exit 0
        elif [ "$mode" = corrupt ] && [ "$fmt" = ext4 ]; then
            cp "$image.file" "${pos[1]:?}" &&
                printf 'corrupt\n' >> "${pos[1]:?}" || exit 1
            exit 0
        else
            cp "$image.file" "${pos[1]:?}" || exit 1
            exit 0
        fi ;;
    *) exit 2 ;;
esac
STUB
    chmod +x "$sandbox/tool"

    make_sandbox() {
        local dir="$1" omit="${2:-}" fmt path
        rm -rf "$dir"
        mkdir -p "$dir/bin" "$dir/state/tools/packages"
        ln -s "$sandbox/tool" "$dir/bin/sleep"
        ln -s "$sandbox/tool" "$dir/bin/mkfs.erofs"
        ln -s "$sandbox/tool" "$dir/bin/mksquashfs"
        ln -s "$sandbox/tool" "$dir/bin/bcachefs"
        for fmt in ext4 ntfs xfs btrfs bcachefs erofs squashfs; do
            [ "$fmt" = "$omit" ] || ln -s "$sandbox/tool" "$dir/bin/fs.$fmt"
        done
        for fmt in ext4 ntfs xfs btrfs; do
            path="$dir/state/tools/packages/$fmt/bin"
            mkdir -p "$path"
            ln -s "$sandbox/tool" "$path/mkfs.$fmt"
        done
    }

    run_checker() {
        local dir="$sandbox/$1" mode="$2" omit="$3"
        make_sandbox "$dir" "$omit" || return 99
        PATH="$dir/bin:$PATH" STUB_MODE="$mode" CLI_TRANSFER_DIR="$dir/state" \
            bash "$SCRIPT" --run-all --no-install > "$dir/output.log" 2>&1
    }

    if run_checker contract ok ''; then
        if [ "$(tail -1 "$sandbox/contract/output.log")" = 'cli-transfer-pipe: all checks passed' ]; then
            ok "the checker passes with stub tools that satisfy its contract"
        else
            fail "the checker exited 0 with stub tools but did not finish with its all checks passed line$(why "$sandbox/contract/output.log")"
        fi
    else
        fail "the checker exited $? with stub tools that satisfy its contract$(why "$sandbox/contract/output.log")"
    fi

    check_refusal() {
        local label="$1" mode="$2" omit="$3" expected="$4" rc
        rc=0
        run_checker "$label" "$mode" "$omit" || rc=$?
        if [ "$rc" = 0 ]; then
            fail "$label: the checker exited 0 instead of failing$(why "$sandbox/$label/output.log")"
        elif grep -q -- "$expected" "$sandbox/$label/output.log"; then
            ok "$label: the checker fails naming the defect"
        else
            fail "$label: the checker omitted '$expected'$(why "$sandbox/$label/output.log")"
        fi
    }

    check_refusal "a digest mismatch" corrupt '' \
        "FAIL  fs.ext4 exports /large.bin with SHA-256"
    check_refusal "an exit 2" exit2 '' \
        "FAIL  fs.ext4 does not import a file with --verify (exit 2)"
    check_refusal "a supported option answering 3" exit3 '' \
        "FAIL  fs.ext4 does not import a file with --verify (exit 3)"
    check_refusal "a missing tool" ok ntfs "MISSING fs.ntfs"
fi

echo
if [ "$fails" -eq 0 ]; then
    echo 'cli-transfer-pipe: all checks passed'
else
    echo "cli-transfer-pipe: $fails check(s) failed" >&2
fi
exit "$((fails > 0))"
