#!/usr/bin/env bash
#
# agents-floors.sh — the floors AGENTS.md states are the ones enforced (#672).
#
# AGENTS.md's floors table said 85 / 542 / 48 while the tiers enforced
# 90 / 720 / 91, so an agent reading the guide could take a run far below the
# real floor as acceptable. The tier table at the top of chores.yml is the one
# record of the floors. What is asserted:
#
#   - each tier's script enforces the floor chores.yml records for it, so the
#     table AGENTS.md points at is the truth;
#   - each job's row in AGENTS.md either repeats that floor exactly or gives no
#     number, and then the section names chores.yml;
#   - no count of cases or files in the prose around the table is anything but
#     one of those floors;
#   - .github-guard's comments, which explain the same jobs, name chores.yml,
#     and a floor stated in a job's entry is that job's (#674: they said 160
#     and 215 while the tiers enforced 90 and 720).
#
#   bash scripts/tests/agents-floors.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fails=0
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT

ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

# floor_of <chores.yml> <tier>: the floor in that tier's row, its last column.
floor_of() {
    grep -E "^#[[:space:]]+$2[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]" "$1" | head -1 |
        sed -nE 's/.*[[:space:]]([0-9]+) (cases|files)[[:space:]]*$/\1/p'
}

# problems <AGENTS.md> <chores.yml>: one line per disagreement, none if none.
problems() {
    local section job tier floor row cell n floors=" "
    section="$(awk '/^##/ { on = /^### The floors/ } on' "$1" | sed -E 's/#[0-9]+//g; s/([0-9]),([0-9])/\1\2/g')"
    [ -n "$section" ] || { echo "no '### The floors' section"; return; }
    while IFS=: read -r job tier; do
        floor="$(floor_of "$2" "$tier")"
        [ -n "$floor" ] || { echo "chores.yml's table has no floor for $tier"; continue; }
        floors="$floors$floor "
        row="$(printf '%s\n' "$section" | grep -F "| \`$job\` |" | head -1)"
        [ -n "$row" ] || { echo "no row for $job"; continue; }
        cell="$(printf '%s\n' "$row" | cut -d'|' -f3)"
        for n in $(printf '%s\n' "$cell" | grep -oE '[0-9]+'); do
            [ "$n" = "$floor" ] || echo "$job says $n, chores.yml says $floor"
        done
        case "$cell:$section" in
            *[0-9]*:*|*:*chores.yml*) ;;
            *) echo "$job gives no floor and the section does not name chores.yml" ;;
        esac
    done <<'JOBS'
Build & Test:app
Library tests:library
Shell scripts:scripts
JOBS
    for n in $(printf '%s\n' "$section" | grep -v '^|' | tr '\n' ' ' |
               grep -oE '[0-9]+ +([a-z-]+ +)?(cases|files)|floor (of|is|at) +[0-9]+' | grep -oE '[0-9]+'); do
        case "$floors" in *" $n "*) ;; *) echo "the prose says $n, which is no tier's floor" ;; esac
    done
}

# guard_problems <.github-guard> <chores.yml>: the same, for its comments. Each
# paragraph or `#   <job>   — ...` entry becomes one line, so a floor wrapped
# over two lines is still seen and is held to the job it is written under.
guard_problems() {
    local text job tier floor n floors=" "
    text="$(awk '
        !/^[[:space:]]*#/ { print ""; next }
        { sub(/^[[:space:]]*#/, "") }
        /^[[:space:]]*$/ { print ""; next }
        /^   [^ ].*   *— / { print "" }
        { printf "%s ", $0 }
        END { print "" }' "$1" | sed -E 's/#[0-9]+//g; s/([0-9]),([0-9])/\1\2/g; s/ +/ /g')"
    stated() { grep -oE '[0-9]+[ -]([a-z-]+ )?(cases?|files?)|floor( of| is| at|:)? [0-9]+' | grep -oE '[0-9]+'; }
    case "$text" in *chores.yml*) ;; *) echo "the comments do not name chores.yml" ;; esac
    while IFS=: read -r job tier; do
        floor="$(floor_of "$2" "$tier")"
        [ -n "$floor" ] || { echo "chores.yml's table has no floor for $tier"; continue; }
        floors="$floors$floor "
        printf '%s\n' "$text" | grep -qF " $job — " || { echo "no entry for $job"; continue; }
        for n in $(printf '%s\n' "$text" | grep -F " $job — " | stated); do
            [ "$n" = "$floor" ] || echo "$job says $n, chores.yml says $floor"
        done
    done <<'JOBS'
Build & Test:app
Library tests:library
Shell scripts:scripts
JOBS
    for n in $(printf '%s\n' "$text" | grep -vE '^ (Build & Test|Library tests|Shell scripts) — ' | stated); do
        case "$floors" in *" $n "*) ;; *) echo "the comments say $n, which is no tier's floor" ;; esac
    done
}

echo "agents-floors: AGENTS.md states the floors the tiers enforce"

for tier in scripts library app; do
    want="$(floor_of "$REPO/chores.yml" "$tier")"
    got="$(sed -nE 's/^FLOOR=([0-9]+).*/\1/p; s/^if \[ .* -lt ([0-9]+) \]; then$/\1/p' "$REPO/scripts/test-$tier.sh" | head -1)"
    if [ -n "$want" ] && [ "$got" = "$want" ]; then ok "$tier: the script enforces chores.yml's floor, $want"
    else fail "$tier: chores.yml records floor '${want:-none}' where scripts/test-$tier.sh enforces '${got:-none}'"; fi
done

found="$(problems "$REPO/AGENTS.md" "$REPO/chores.yml")"
if [ -z "$found" ]; then ok "AGENTS.md's floors section agrees with chores.yml"
else while IFS= read -r line; do fail "AGENTS.md floors: $line"; done <<<"$found"; fi

found="$(guard_problems "$REPO/.github-guard" "$REPO/chores.yml")"
if [ -z "$found" ]; then ok ".github-guard's comments agree with chores.yml"
else while IFS= read -r line; do fail ".github-guard: $line"; done <<<"$found"; fi

# ------------------------------------------------- the check itself, driven
cat > "$sandbox/chores.yml" <<'TABLE'
#   scripts    10    20   5 / 6 (7 files)    25% / 25%  31 files
#   library    10    20   5 / 6              25% / 25%  32 cases
#   app        10    20   5 / 6 (raw)        25% / 25%  33 cases
TABLE
# expect <none|text> <what> <app cell> <library cell> <scripts cell> <prose>
expect() {
    local out
    printf '### The floors, and why\n\n| job | floor | from |\n|---|---|---|\n| `Build & Test` | %s | x |\n| `Library tests` | %s | x |\n| `Shell scripts` | %s | x |\n\n%s\n\n### Next\n\n99 cases\n' \
        "$3" "$4" "$5" "$6" > "$sandbox/AGENTS.md"
    out="$(problems "$sandbox/AGENTS.md" "$sandbox/chores.yml")"
    case "$1:$out" in
        none:) ok "$2" ;;
        none:*) fail "$2, but got: $out" ;;
        *) if [ "$out" = "$1" ]; then ok "$2"; else fail "$2, but got: ${out:-nothing}"; fi ;;
    esac
}
expect none "equal numbers are accepted" "33 cases" "32 cases" "31 files" "See #196."
expect none "no numbers are accepted when chores.yml is named" app library scripts 'See `chores.yml`.'
expect "Library tests says 30, chores.yml says 32" "a stale number in a row is refused, chores.yml named or not" app "30 cases" scripts 'See `chores.yml`.'
expect "the prose says 30, which is no tier's floor" "a stale number in the prose is refused" app library scripts $'See `chores.yml`: 30\nexecuted cases.'
expect "Build & Test gives no floor and the section does not name chores.yml" "a row with neither is refused" app "32 cases" "31 files" "Nothing."

# expect_guard <none|text> <what> <Build & Test's entry> <opening paragraph>
expect_guard() {
    local out
    printf '# %s\n#\n#   Build & Test   — %s\n#   Library tests  — library.\n#   Shell scripts  — scripts.\n#\n[checks]\n\trequired = Build & Test\n' \
        "$4" "$3" > "$sandbox/.github-guard"
    out="$(guard_problems "$sandbox/.github-guard" "$sandbox/chores.yml")"
    [ "$1" != none ] || set -- "" "$2"
    if [ "$out" = "$1" ]; then ok "$2"; else fail "$2, but got: ${out:-nothing}"; fi
}
expect_guard none ".github-guard: no numbers are accepted when chores.yml is named" "the app (#205)." "See chores.yml."
expect_guard none ".github-guard: the job's own floor is accepted" "a floor of 33." "See chores.yml."
expect_guard "Build & Test says 30, chores.yml says 33" ".github-guard: a stale floor wrapped over two lines is refused" $'the floor of\n#                    30 (x).' "See chores.yml."
expect_guard "Build & Test says 32, chores.yml says 33" ".github-guard: another job's floor is refused" "at least 32 executed cases." "See chores.yml."
expect_guard "the comments say 30, which is no tier's floor" ".github-guard: a stale floor outside the entries is refused" "the app." "See chores.yml: 30 files."
expect_guard "the comments do not name chores.yml" ".github-guard: comments that do not name chores.yml are refused" "the app." "Nothing."

echo
if [ "$fails" -eq 0 ]; then
    echo 'agents-floors: all checks passed'
else
    echo "agents-floors: $fails check(s) failed" >&2
fi
exit "$((fails > 0))"
