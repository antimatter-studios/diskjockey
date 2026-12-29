#!/usr/bin/env bash
# Execute capability rows against prepared images. Published tables always
# use the exact attested releases from SIBLING_PINS.txt.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
usage() {
    echo 'usage: scripts/cli-capability-matrix.sh --matrix FILE --images DIR [--install] [--verbose]' >&2
    echo '       scripts/cli-capability-matrix.sh --published FILE --images DIR [--verbose]' >&2
    echo '       scripts/cli-capability-matrix.sh --measure NEW_FILE --images DIR [--verbose]' >&2
    exit 2
}
fails=0
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

# TSV arguments are literal fields, never shell code. Reject empty fields
# before read: IFS whitespace would otherwise collapse adjacent tabs.
parse_row() {
    local line="$1"
    fields=()
    if [[ "$line" == $'\t'* || "$line" == *$'\t' || "$line" == *$'\t\t'* || "$line" == *$'\r'* ]]; then
        fail "row $number: empty fields or CR characters"; return 1
    fi
    IFS=$'\t' read -r -a fields <<< "$line"
    if [ "${#fields[@]}" -lt 5 ]; then
        fail "row $number: expected tool, fixture, exit, stdin and at least one argument"; return 1
    fi
    if ! [[ "${fields[0]}" =~ ^fs\.[a-z0-9][a-z0-9.-]*$ ]]; then
        fail "row $number: invalid tool name ${fields[0]}"; return 1
    fi
    if ! [[ "${fields[1]}" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
        fail "row $number: fixture must be a filename inside --images"; return 1
    fi
    if [ "$mode" != measure ]; then
        case "${fields[2]}" in 0|1|2|3) ;; *) fail "row $number: measured exit must be 0, 1, 2 or 3"; return 1 ;; esac
    fi
    if [ "${fields[3]}" != - ] && ! [[ "${fields[3]}" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
        fail "row $number: stdin must be - or a filename inside --images"; return 1
    fi
}

missing_image() {
    local tool="$1" fixture="$2" driver builder
    driver="${tool#fs.}"
    builder="scripts/$driver-capability-fixture.sh"
    if [ "$fixture" = "$driver.img" ] && [ -f "$ROOT/$builder" ]; then
        fail "row $number: missing image $fixture; run bash $builder --dest NEW_DIR, then use --images NEW_DIR"
    else
        fail "row $number: missing image $fixture; build the independent fixtures (#402)"
    fi
}

run_all() {
    local matrix="$1" images="$2" install="${3:-0}" mode="${4:-rows}"
    local work pins tool line number=0 rows=0 ran=0 measured=0 rc input image before out err prior
    local -a fields unavailable
    if [ "$mode" = measure ]; then
        if [ -e "$matrix" ] || [ -L "$matrix" ]; then
            fail "measurement output already exists: $matrix; use --measure NEW_FILE"
            return 1
        fi
    else
        [ -f "$matrix" ] || { fail "missing matrix $matrix"; return 1; }
    fi
    [ -d "$images" ] || { fail "missing image directory $images; build the independent fixtures (#402)"; return 1; }
    command -v jq >/dev/null 2>&1 || { fail 'missing jq; install jq to validate shared JSON errors'; return 1; }
    WORK="$(mktemp -d)" || return 1
    work="$WORK"
    # The directory is owned by this invocation and contains only its copies.
    trap 'rm -rf "$WORK"' EXIT
    pins="$ROOT/SIBLING_PINS.txt"
    if [ "$mode" != rows ]; then
        cp "$pins" "$work/pins.txt" || return 1
        pins="$work/pins.txt"
        if [ "$mode" = measure ]; then
            awk -v mode=measure -f "$ROOT/scripts/cli-capability-rows.awk" "$pins" > "$work/matrix.tsv" || return 1
            : > "$work/measured.tsv" || return 1
        else
            cp "$matrix" "$work/published.tsv" || return 1
            awk -f "$ROOT/scripts/cli-capability-rows.awk" "$pins" "$work/published.tsv" > "$work/matrix.tsv" || return 1
        fi
    else
        cp "$matrix" "$work/matrix.tsv" || return 1
    fi
    IFS= read -r line < "$work/matrix.tsv" || [ -n "$line" ] || { fail 'empty matrix'; return 1; }
    [ "$line" = $'tool\tfixture\texit\tstdin\targv...' ] \
        || { fail 'matrix header must be tool<TAB>fixture<TAB>exit<TAB>stdin<TAB>argv...'; return 1; }

    # Check the entire matrix before starting any command, so a missing
    # prerequisite cannot turn a prefix of the matrix into a passing run.
    while IFS= read -r line || [ -n "$line" ]; do
        number=$((number + 1))
        [ "$number" = 1 ] && continue
        case "$line" in ''|\#*) continue ;; esac
        parse_row "$line" || continue
        rows=$((rows + 1))
        prior="$fails"
        if [ "$install" = 1 ]; then
            case "${fields[0]}" in
                fs.ext4|fs.ntfs|fs.xfs|fs.btrfs|fs.bcachefs|fs.erofs|fs.squashfs) ;;
                *) fail "row $number: no pinned release for ${fields[0]}; add its capability installer mapping (#488)" ;;
            esac
        else
            command -v "${fields[0]}" >/dev/null 2>&1 \
                || fail "row $number: missing tool ${fields[0]}; use --install for its pinned release (#488)"
        fi
        [ -f "$images/${fields[1]}" ] \
            || missing_image "${fields[0]}" "${fields[1]}"
        if [ "${fields[3]}" != - ] && [ ! -f "$images/${fields[3]}" ]; then
            fail "row $number: missing stdin fixture ${fields[3]}"
        fi
        if [ "$fails" != "$prior" ]; then
            unavailable[number]=1
        fi
    done < "$work/matrix.tsv"
    [ "$rows" -gt 0 ] || { fail 'matrix contains no operations'; return 1; }
    if [ "$mode" = measure ]; then
        [ "$rows" = 70 ] || { fail "measurement requires 70 rows, found $rows"; return 1; }
    else
        [ "$fails" = 0 ] || return 1
    fi

    if [ "$install" = 1 ]; then
        bash "$ROOT/scripts/install-cli-capabilities.sh" --dest "$work/tools" --pins "$pins" || return 1
        export PATH="$work/tools/bin:$PATH"
        # The private installation is removed on exit; retain its exact
        # release identities and digests in the capability run's log.
        cat "$work/tools/releases.tsv" || return 1
    fi
    number=0
    out="$work/stdout" err="$work/stderr"
    while IFS= read -r line || [ -n "$line" ]; do
        number=$((number + 1))
        [ "$number" = 1 ] && continue
        case "$line" in ''|\#*) continue ;; esac
        # Missing prerequisites already failed preflight. Collect the other
        # measurements so a missing seed does not hide their results.
        [ "${unavailable[$number]:-}" = 1 ] && continue
        parse_row "$line" || return 1
        # A supported mutation must not affect the next operation's fixture.
        image="$work/target-$number.img" before="$work/before-$number.img"
        if ! cp "$images/${fields[1]}" "$image" || ! chmod u+w "$image" || ! cp "$image" "$before"; then
            fail "row $number: could not copy the image"; return 1
        fi
        input=/dev/null
        [ "${fields[3]}" = - ] || input="$images/${fields[3]}"
        tool="${fields[0]}"
        [ "$install" != 1 ] || tool="$work/tools/bin/$tool"
        rc=0
        "$tool" "$image" "${fields[@]:4}" < "$input" > "$out" 2> "$err" || rc=$?
        ran=$((ran + 1))
        prior="$fails"
        if [ "$mode" = measure ]; then
            case "$rc" in
                0|1|2|3) ;;
                *) fail "row $number: ${fields[0]} ${fields[*]:4} exited $rc (measured exit must be 0, 1, 2 or 3)" ;;
            esac
        elif [ "$rc" != "${fields[2]}" ]; then
            fail "row $number: ${fields[0]} ${fields[4]} exited $rc, expected ${fields[2]} (the measured exit is recorded in the matrix)"
        fi
        if [ "$rc" != 0 ]; then
            cmp -s "$image" "$before" || fail "row $number: exit $rc operation changed the image"
            [ ! -s "$out" ] || fail "row $number: exit $rc operation wrote to stdout"
            jq -e -s --argjson code "$rc" 'length == 1 and (.[0] | type == "object" and
                (.error | type == "string" and length > 0) and .code == $code)' "$err" >/dev/null 2>&1 \
                || fail "row $number: exit $rc is not one shared JSON error with code $rc"
        fi
        if [ "$fails" != "$prior" ]; then
            sed -n '1,3p' "$err" | cut -c1-300 | sed 's/^/driver stderr: /'
        fi
        if [ "$mode" = measure ]; then
            if [ "$fails" = "$prior" ]; then
                printf '%s\t%s\n' "$number" "$rc" >> "$work/measured.tsv" || return 1
                measured=$((measured + 1))
            fi
            printf 'ran row %s: %s %s (exit %s)\n' "$number" "${fields[0]}" "${fields[*]:4}" "$rc"
        else
            printf 'ran row %s: %s %s (exit %s, expected %s)\n' "$number" "${fields[0]}" "${fields[4]}" "$rc" "${fields[2]}"
        fi
        # Large filesystem images must not accumulate across all matrix rows.
        rm -f "$image" "$before" || { fail "row $number: could not clean up its image copies"; return 1; }
    done < "$work/matrix.tsv"
    [ "$ran" = "$rows" ] || fail "only $ran of $rows matrix operations ran"
    echo "ran $ran capability operation(s) (matrix requires $rows)"
    if [ "$mode" = measure ]; then
        awk -v mode=render -f "$ROOT/scripts/cli-capability-rows.awk" "$pins" "$work/measured.tsv" > "$work/table.tsv" || return 1
        (set -C; cat "$work/table.tsv" > "$matrix") || return 1
        echo "recorded $measured of $rows capability measurements in $matrix"
        [ "$measured" = "$rows" ] || fail 'capability measurements are incomplete'
    fi
    [ "$fails" = 0 ]
}

if [ "${1:-}" = --run-all ]; then
    [ "$#" = 3 ] || [ "$#" = 4 ] || usage
    run_all "$2" "$3" "${4:-0}"
    exit $?
fi
if [ "${1:-}" = --run-published ]; then
    [ "$#" = 3 ] || usage
    run_all "$2" "$3" 1 published
    exit $?
fi
if [ "${1:-}" = --run-measure ]; then
    [ "$#" = 3 ] || usage
    run_all "$2" "$3" 1 measure
    exit $?
fi
matrix='' published='' measure='' images='' install=0 verbose=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --matrix) [ "$#" -ge 2 ] || usage; matrix="$2"; shift 2 ;;
        --published) [ "$#" -ge 2 ] || usage; published="$2"; shift 2 ;;
        --measure) [ "$#" -ge 2 ] || usage; measure="$2"; shift 2 ;;
        --images) [ "$#" -ge 2 ] || usage; images="$2"; shift 2 ;;
        --install) install=1; shift ;;
        --verbose) verbose=(--verbose); shift ;;
        *) usage ;;
    esac
done
[ -n "$images" ] || usage
if [ -n "$measure" ]; then
    [ -z "$matrix$published" ] || usage
    runner=(--run-measure "$measure" "$images")
elif [ -n "$published" ]; then
    [ -z "$matrix" ] || usage
    runner=(--run-published "$published" "$images")
else
    [ -n "$matrix" ] || usage
    runner=(--run-all "$matrix" "$images" "$install")
fi
# Initial ceiling: 70 applicable driver/operation cells plus preflight diagnostics.
# The workflow integration (#403) will record its released-tool measurement.
rc=0
"$ROOT/scripts/quiet-run.sh" ${verbose[@]+"${verbose[@]}"} cli-capability-matrix 200 30000 -- \
    bash "$ROOT/scripts/cli-capability-matrix.sh" "${runner[@]}" || rc=$?
exit "$rc"
