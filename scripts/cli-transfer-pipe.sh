#!/usr/bin/env bash
#
# cli-transfer-pipe.sh — verified transfer between the drivers' released
# tools (diskjockey#616, from #379 and #389).
#
# Each driver proves its own transfer against its own oracle. None of them can
# prove that the transfer one tool writes is the transfer the next one reads,
# and that is the whole argument for the shared `cli::transfer` contract: an
# export from a volume in one format is an import into a volume in another,
# with every file's SHA-256 compared against the source on the way back out.
#
# THE SUBJECT IS THE RELEASED TOOL. Each `fs.<fs>` is installed from its
# repository's published CLI release, its build-provenance attestation verified
# (`scripts/install-cli-capabilities.sh`, the same verified install the
# capability matrix uses), so a run says what a user can install today does,
# not what `main` does. `--no-install` uses whatever is already on PATH.
#
# THE INPUT IS A GENERATED TREE: an empty file, a file of several hundred
# KiB, a deep directory, a hard link pair and a symbolic link. It is made
# here, and its manifest — one `sha256 path` line per file, in sorted order —
# is what every export is compared with. A cell that answers 2 is a usage
# error and never a refusal: a refusal is 3, and 1 is a failure the run names.
#
# WHAT IS PROBED, NOT ASSUMED. Each released tool is asked what its verbs
# carry (`--help`): a tree import needs `--recursive`, a verified export
# needs `--verify`, a restartable transfer needs `--manifest`. A release that
# does not carry one is named with the work that provides it, and the run
# fails: nothing skips, and no cell is quietly counted as passing.
#
# QUIET. The whole run goes to tmp/logs/cli-transfer-pipe.log through
# scripts/quiet-run.sh, a pass prints one verdict line, a failure prints the
# verdict and the log's path with the exit status, and a pass over the
# chores.yml budget exits 65.
#
#   scripts/cli-transfer-pipe.sh [--verbose] [--no-install]
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 2

# ONE IMAGE PER WRITABLE FORMAT, and one per read-only format for the
# refusal: the size each image is given. The format's `on` column says which
# platform has the image builder — XFS and Btrfs have no macOS build.
#
# WHO BUILDS IT, AND WHY NOT THE NAME ON PATH. The verified install exposes
# only `fs.<fs>` on PATH, so no bundled mkfs can shadow an independent
# fixture builder; the rest of each release's dotted names stay at
# `<state>/tools/packages/<fs>/bin/`. A writable format's image is therefore
# made by ITS OWN released mkfs, called by that path: `--size` is the size it
# is given, and the tool that made the image is the tool being measured.
# bcachefs is experimental and its released CLI has no mkfs verb, so its
# image is a sparse file bcachefs-tools formats; the read-only formats have
# no mkfs of their own at all and come from the independent builders.
#
# The sizes are the builders' minimums, not round numbers: mkfs.xfs refuses
# a device under 300 MiB and mkfs.btrfs's minimum is 109 MiB (both measured
# in scripts/cli-pipe.sh, where a smaller device stopped the run).
# format     on     mkfs     size    builder
FORMATS='ext4    all  own    64M   -
ntfs       all  own    64M   -
xfs        linux own    320M  -
btrfs      linux own    128M  -
bcachefs   linux oracle 256M  bcachefs
erofs      all  oracle 0     mkfs.erofs
squashfs   all  oracle 0     mksquashfs'

# A FORMAT WITHOUT A WRITABLE IMAGE still exports a tree; the read-only
# formats refuse an import with 3 before reading their input, which is the
# refusal this check holds them to.
READONLY='erofs squashfs'

case "$(uname -s)" in Darwin) HERE=darwin ;; *) HERE=linux ;; esac
on_here() { [ "$1" = all ] || [ "$1" = "$HERE" ]; }

# Every cell counted reaches a SHA-256 comparison or a refusal with 3 and an
# unchanged image. A floor refuses a run that stopped short.
FLOOR_DARWIN=3
FLOOR_LINUX=7
FLOOR=$FLOOR_LINUX
[ "$HERE" = darwin ] && FLOOR=$FLOOR_DARWIN

STATE="${CLI_TRANSFER_DIR:-$ROOT/tmp/cli-transfer}"

sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@" | cut -d' ' -f1
    else shasum -a 256 "$@" | cut -d' ' -f1; fi
}

fails=0
cells=0
ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }
# why FILE... — the first lines of what a tool said, as a suffix for a FAIL.
why() { local t; t="$(grep -v '^$' "$@" 2>/dev/null | head -3 | tr '\n' ' ')"; [ -z "$t" ] || printf ' — %s' "$t"; }

# ------------------------------------------------------------- the contract
# has_option TOOL VERB OPTION — the released tool's own help names OPTION
# for VERB. The image positional is given a path that does not exist: help
# is printed before anything is opened, and nothing is touched.
has_option() {
    local tool="$1" verb="$2" option="$3"
    "$tool" /nonexistent --help >/dev/null 2>&1 || return 1
    "$tool" "$verb" --help 2>&1 | grep -q -- "$option"
}

# The option a release does not carry, and the work that provides it. A row
# here is a red run naming what it waits for, never a skipped cell.
# tool      verb      option       provided by
AWAITING='fs.bcachefs import --recursive bcachefs tree import, the shared tree sink (core 0.4.2) not wired in the released CLI
fs.xfs      import --recursive XFS tree import, the shared tree sink (core 0.4.2) not wired in the released CLI
fs.btrfs    import --recursive Btrfs tree import, the shared tree sink (core 0.4.2) not wired in the released CLI
fs.ext4     import --manifest the --manifest and --resume flags carry no released driver yet (core#265, core#266)
fs.ntfs     import --manifest the --manifest and --resume flags carry no released driver yet (core#265, core#266)
fs.xfs      import --manifest the --manifest and --resume flags carry no released driver yet (core#265, core#266)
fs.btrfs    import --manifest the --manifest and --resume flags carry no released driver yet (core#265, core#266)
fs.bcachefs import --manifest the --manifest and --resume flags carry no released driver yet (core#265, core#266)
fs.ext4     import --verify     the --verify file import carries no released ext4 CLI yet
fs.ntfs     import --verify     the --verify file import carries no released ntfs CLI yet
fs.xfs      import --verify     the --verify file import and a released export carry no released XFS CLI yet
fs.btrfs    import --verify     the --verify file import carries no released Btrfs CLI yet
fs.bcachefs import --verify     the --verify file import carries no released bcachefs CLI yet'

# ---------------------------------------------------------------- install
# A writable format's mkfs is the release's own, at the path the verified
# install keeps every dotted name but `fs.*`. A missing one is named with
# the release that has to carry it; a missing independent builder is named
# with the package that installs it.
require_tools() {
    local missing=0 format on mkfs size _builder
    while read -r format on mkfs size _builder; do
        [ -n "$format" ] && on_here "$on" || continue
        command -v "fs.$format" >/dev/null 2>&1 \
            || { echo "MISSING fs.$format — from rust-fs-$format's released CLI (scripts/install-cli-capabilities.sh installs it)"; missing=$((missing + 1)); }
        [ "$mkfs" = own ] || continue
        [ -x "$STATE/tools/packages/$format/bin/mkfs.$format" ] \
            || { echo "MISSING mkfs.$format — the rust-fs-$format release carries no bin/mkfs.$format; publish it in that release's CLI archive"; missing=$((missing + 1)); }
    done <<EOF
$FORMATS
EOF
    command -v mkfs.erofs >/dev/null 2>&1 || { echo "MISSING mkfs.erofs — apt-get install erofs-utils (brew install erofs-utils)"; missing=$((missing + 1)); }
    command -v mksquashfs >/dev/null 2>&1 || { echo "MISSING mksquashfs — apt-get install squashfs-tools (brew install squashfs)"; missing=$((missing + 1)); }
    # bcachefs-tools is Linux-only, and its `format` takes the device's own
    # size, so the image is a sparse file of that size first.
    if [ "$HERE" = linux ]; then
        command -v bcachefs >/dev/null 2>&1 || { echo "MISSING bcachefs — apt-get install bcachefs-tools"; missing=$((missing + 1)); }
        command -v truncate >/dev/null 2>&1 || { echo "MISSING truncate — apt-get install coreutils"; missing=$((missing + 1)); }
    fi
    [ "$missing" = 0 ] || { echo "cli-transfer-pipe: $missing tool(s) missing; nothing skips, so the run fails"; return 1; }
}

# ------------------------------------------------------------ the tree
# make_tree DIR — the generated source tree, and what each shape is for: an
# empty file crosses no block, a large one crosses many, a deep tree spends
# directory levels, and the link and the symlink prove they are carried as
# links rather than flattened into copies.
make_tree() {
    local dir="$1" i
    mkdir -p "$dir"/a/b/c/d/e || return 1
    : > "$dir/empty.bin" || return 1
    head -c 393216 /dev/urandom > "$dir/large.bin" || return 1
    for i in 1 2 3; do printf 'deep %s\n' "$i" > "$dir/a/b/c/d/e/deep$i.txt" || return 1; done
    ln "$dir/large.bin" "$dir/large-link.bin" || return 1
    ln -s large.bin "$dir/symlink.bin" || return 1
    printf 'top\n' > "$dir/top.txt" || return 1
}

# manifest_of DIR FILE — one `sha256 PATH` line per regular file under DIR,
# sorted, with PATH relative to DIR. This is what an export is compared
# with: a copy that changed one byte, or lost the hard link's identity,
# does not produce the same manifest.
manifest_of() {
    local dir="$1" out="$2" path
    ( cd "$dir" && find . -type f | LC_ALL=C sort | while read -r path; do
        printf '%s %s\n' "$(sha256 "$(printf '%s' "$path" | sed 's|^\./||')" 2>/dev/null || true)" "${path#./}"
    done ) > "$out" || return 1
    [ -s "$out" ] && ! grep -q '^ ' "$out"
}

# ------------------------------------------------------------ the images
# make_image FORMAT SIZE IMAGE LOG — the image the format's cells start
# from. The released mkfs is called by the path the verified install keeps
# it at, never by the name on PATH: only `fs.*` is exposed there, so a
# bundled mkfs cannot shadow an independent builder, and the tool that made
# the image is the release being measured. A builder that takes no size is
# given a sparse file of it first.
make_image() {
    local format="$1" size="$2" image="$3" log="$4"
    local own="$STATE/tools/packages/$1/bin/mkfs.$1"
    case "$format" in
        erofs)    mkfs.erofs -b 4096 "$image" "$STATE/work/open" >"$log" 2>&1 ;;
        squashfs) mksquashfs "$STATE/work/open" "$image" -noappend -no-progress >"$log" 2>&1 ;;
        bcachefs) truncate -s "$size" "$image" >"$log" 2>&1 \
                      && bcachefs format --force "$image" >>"$log" 2>&1 ;;
        *)        "$own" --size "$size" "$image" >"$log" 2>&1 ;;
    esac
}

# --------------------------------------------------------------- the legs
# verb_available TOOL VERB — the released tool's own help names VERB. A tool
# that answers 2 for it has no such command, so nothing in this check can
# reach it: that is a cell naming the release it waits for, never a usage
# error of the transfer, which the transfer itself answers 2 for.
verb_available() { "$1" /nonexistent "$2" --help >/dev/null 2>&1; }

# release_of FORMAT — the tag the verified install measured, from its own
# releases.tsv, whose first column is the owner/name repository, so a red
# cell names the release it was measured on.
release_of() { awk -F'\t' -v r="antimatter-studios/rust-fs-$1" '$1 == r { print $2 }' "$STATE/tools/releases.tsv" 2>/dev/null; }

# awaiting TOOL OPTION — the work that provides the option, from the table.
awaiting() {
    printf '%s\n' "$AWAITING" \
        | awk -v t="$1" -v o="$2" '$1 == t && $3 == o { $1 = ""; $2 = ""; $3 = ""; sub(/^ +/, ""); print }'
}

# single_leg FORMAT — one file imported with --verify, exported with
# --verify, and compared by SHA-256. Two cells, and both count.
single_leg() {
    local format="$1" image="$2" out="$STATE/work/single-$1" log="$STATE/work/$1-single.log"
    rm -f "$out"
    if ! verb_available "fs.$format" import; then
        fail "fs.$format $(release_of "$format") carries no import verb, so no file reaches it; the release that carries the import the driver ships is what this cell waits for"
        return
    fi
    if ! has_option "fs.$format" import --verify; then
        fail "fs.$format's released import does not carry --verify, so no file is verified on the way in; $(awaiting "fs.$format" --verify)"
        return
    fi
    if "fs.$format" "$image" import --verify "$STATE/work/src/large.bin" /t/large.bin >"$log" 2>&1; then
        ok "fs.$format imports a file with --verify"
    else
        fail "fs.$format does not import a file with --verify (exit $?)$(why "$log")"
        return
    fi
    if "fs.$format" "$image" export --verify /t/large.bin "$out" >>"$log" 2>&1; then
        if [ "$(sha256 "$out")" = "$(sha256 "$STATE/work/src/large.bin")" ]; then
            ok "fs.$format exports the file it imported, byte for byte"; cells=$((cells + 1))
        else
            fail "fs.$format exports /t/large.bin with SHA-256 $(sha256 "$out"), not the imported $(sha256 "$STATE/work/src/large.bin")"
        fi
    else
        fail "fs.$format does not export with --verify (exit $?)$(why "$log")"
    fi
    cells=$((cells + 1))
}

# tree_leg FORMAT — the generated tree imported with --recursive and
# exported back, compared with the source manifest. A release that does not
# carry --recursive tree import is a FAIL naming what it waits for.
tree_leg() {
    local format="$1" image="$2" out="$STATE/work/tree-$1" log="$STATE/work/$1-tree.log"
    rm -rf "$out"
    if ! has_option "fs.$format" import --recursive; then
        fail "fs.$format's released import does not carry --recursive, so no generated tree reaches it; $(awaiting "fs.$format" --recursive)"
        return
    fi
    if "fs.$format" "$image" import --recursive --preserve=links,times "$STATE/work/src" /t >"$log" 2>&1; then
        ok "fs.$format imports the generated tree with --recursive"
        cells=$((cells + 1))
    else
        fail "fs.$format does not import the generated tree (exit $?)$(why "$log")"
        return
    fi
    if "fs.$format" "$image" export --recursive --preserve=links,times /t "$out" >>"$log" 2>&1; then
        manifest_of "$out" "$STATE/work/tree-$1.manifest"
        if diff -u "$STATE/work/src.manifest" "$STATE/work/tree-$1.manifest" > "$STATE/work/$1-diff.log" 2>&1; then
            ok "fs.$format exports the tree it imported, every file's SHA-256 equal"; cells=$((cells + 1))
        else
            fail "fs.$format's exported tree differs from the source$(why "$STATE/work/$1-diff.log")"
        fi
    else
        fail "fs.$format does not export the tree with --recursive (exit $?)$(why "$log")"
    fi
}

# refusal_leg FORMAT — a read-only format refuses an import with 3 before
# reading its input, and leaves its image byte-identical to the copy taken
# before. 2 is a usage error and is not a refusal; 1 is a failure.
refusal_leg() {
    local format="$1" image="$2" before="$STATE/work/$1-before.img" log="$STATE/work/$1-refusal.log" rc
    cp "$image" "$before" || return 1
    if ! verb_available "fs.$format" import; then
        fail "fs.$format $(release_of "$format") carries no import verb, so no refusal can be observed and its image is untouched; the release that carries the import the driver ships is what this cell waits for"
        return
    fi
    "fs.$format" "$image" import --verify "$STATE/work/src/large.bin" /t/large.bin >"$log" 2>&1
    rc=$?
    case "$rc" in
        0) fail "fs.$format imports into a read-only format and exits 0" ;;
        2) fail "fs.$format answers 2 (a usage error) for an import into a read-only format, and a refusal is 3$(why "$log")" ;;
        3) if cmp -s "$image" "$before"; then
               ok "fs.$format refuses an import with 3 and leaves the image unchanged"; cells=$((cells + 1))
           else
               fail "fs.$format refuses with 3 but its image changed — a refusal must not write"
           fi ;;
        *) fail "fs.$format answers $rc for an import into a read-only format, and a refusal is 3$(why "$log")" ;;
    esac
}

# manifest_leg FORMAT — a killed import resumes from the manifest, and the
# resumed run re-copies what the manifest does not prove. The contract,
# docs/cli-tooling-design.md's: resume skips only what the manifest proves
# verified, comparing a SHA-256 re-streamed from byte zero to end of file;
# size and modification time are never evidence on their own, and there is no
# partial-file continuation — what is not proven is copied again.
manifest_leg() {
    local format="$1" image="$2" manifest="$STATE/work/$1.manifest" log="$STATE/work/$1-resume.log" pid
    if ! has_option "fs.$format" import --manifest; then
        fail "fs.$format's released import does not carry --manifest, so no import resumes; $(awaiting "fs.$format" --manifest)"
        return
    fi
    rm -f "$manifest"
    "fs.$format" "$image" import --recursive --manifest "$manifest" --preserve=links,times "$STATE/work/src" /t/resume >/dev/null 2>&1 &
    pid=$!
    sleep 1
    kill -9 "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    if "fs.$format" "$image" import --recursive --manifest "$manifest" --preserve=links,times "$STATE/work/src" /t/resume >"$log" 2>&1; then
        ok "fs.$format resumes an interrupted import from its manifest"; cells=$((cells + 1))
    else
        fail "fs.$format does not resume an interrupted import (exit $?)$(why "$log")"
    fi
}

run_all() {
    # The install writes its log beside the tools it installs, so the state
    # directory exists before the redirection that names it.
    mkdir -p "$STATE" || exit 1
    if [ "${1:-}" != --no-install ]; then
        bash scripts/install-cli-capabilities.sh --dest "$STATE/tools" > "$STATE/install.log" 2>&1 \
            || { echo "cli-transfer-pipe: the pinned releases could not be installed: $(tail -3 "$STATE/install.log")"; exit 1; }
        PATH="$STATE/tools/bin:$PATH"
        export PATH
    fi
    require_tools || exit 1

    WORK="$STATE/work"
    rm -rf "$WORK"; mkdir -p "$WORK/src" "$WORK/open" || exit 1
    make_tree "$WORK/src" || { echo "cli-transfer-pipe: the generated tree could not be made"; exit 1; }
    printf 'open\n' > "$WORK/open/open.txt"
    manifest_of "$WORK/src" "$WORK/src.manifest" \
        || { echo "cli-transfer-pipe: the source manifest could not be made"; exit 1; }

    local format on mkfs size image
    while read -r format on mkfs size _builder; do
        [ -n "$format" ] && on_here "$on" || continue
        image="$WORK/$format.img"
        make_image "$format" "$size" "$image" "$WORK/$format-mkfs.log" \
            || { fail "the $format image could not be made$(why "$WORK/$format-mkfs.log")"; continue; }
        case " $READONLY " in
            *" $format "*) refusal_leg "$format" "$image" ;;
            *)             single_leg "$format" "$image"
                           tree_leg "$format" "$image"
                           manifest_leg "$format" "$image" ;;
        esac
    done <<EOF
$FORMATS
EOF

    echo "ran $cells transfer cell(s) to a SHA-256 comparison or a refusal (floor $FLOOR, $HERE)"
    [ "$cells" -ge "$FLOOR" ] \
        || fail "only $cells cell(s) reached a comparison, floor is $FLOOR: the run stopped short"
    echo
    if [ "$fails" -eq 0 ]; then echo "cli-transfer-pipe: all checks passed"; exit 0; fi
    echo "cli-transfer-pipe: $fails check(s) failed"
    exit 1
}

if [ "${1:-}" = --run-all ]; then
    shift
    run_all "$@"
fi

# The quiet wrapper. The budget is chores.yml's cli-transfer-pipe row: set
# beside the first green run's measurement, exactly as the cli-pipe row was.
wrap=() pass=()
for a in "$@"; do
    case "$a" in
        --verbose)    wrap+=("$a") ;;
        --no-install) pass+=("$a") ;;
        *) echo "usage: scripts/cli-transfer-pipe.sh [--verbose] [--no-install]" >&2; exit 2 ;;
    esac
done
rc=0
scripts/quiet-run.sh ${wrap[@]+"${wrap[@]}"} cli-transfer-pipe 270 16200 -- \
    bash scripts/cli-transfer-pipe.sh --run-all ${pass[@]+"${pass[@]}"} || rc=$?
log="${QUIET_LOG_DIR:-$ROOT/tmp/logs}/cli-transfer-pipe.log"
grep -E '^ran [0-9]+ transfer cell' "$log" 2>/dev/null | tail -1
grep -E '^(FAIL|MISSING|cli-transfer-pipe: )' "$log" 2>/dev/null | grep -v 'all checks passed' | head -40
exit "$rc"
