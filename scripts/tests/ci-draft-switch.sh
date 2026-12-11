#!/usr/bin/env bash
# A draft pull request takes no macOS runner, and marking it ready for review
# starts its full pipeline (#623).
#
# Every constellation pull request opens as a draft, and only the one promoted
# per repository should run the pipeline. GitHub's default pull_request types
# are opened, synchronize and reopened, so without ready_for_review a draft
# turned ready starts nothing; and GitHub starts a draft's run like any other,
# so the jobs that take a runner on their own (`changes` and `Shell scripts`,
# which need nothing) must be false for a draft. `Library tests` and
# `Build & Test` need `changes`, so they are skipped with it.
#
# `converted_to_draft` is listed as in the rest of the family: converting a
# pull request back to a draft starts no run unless the type is named, and the
# run that skips every job is what cancels the pipeline already running.
#
# ci-ok keeps `if: always()` with no draft guard. A skipped required check
# reads as passing, so for a draft it runs, finds every leg skipped, and
# fails: a draft is never green. push, merge_group and workflow_dispatch are
# not pull requests, so the guard is true for them and their runs, and the
# ci-ok the merge queue reads, are unchanged.
#
#   bash scripts/tests/ci-draft-switch.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CI="$REPO/.github/workflows/ci.yml"
GUARD="github.event_name != 'pull_request' || !github.event.pull_request.draft"

fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1" >&2; fails=$((fails + 1)); }

[ -f "$CI" ] || { echo "FAIL  .github/workflows/ci.yml is missing" >&2; exit 1; }

# pull_request.types, from `    types: [...]` directly under `  pull_request:`.
types="$(awk '
    /^on:/ { on = 1; next }
    on && /^[^ #]/ { exit }
    on && /^  pull_request:/ { pr = 1; next }
    pr && /^  [a-z_]+:/ { exit }
    pr && /^    types:/ { sub(/^    types: *\[/, ""); sub(/\].*/, ""); gsub(/ /, ""); gsub(/,/, "\n"); print; exit }
' "$CI")"

for want in opened synchronize reopened ready_for_review converted_to_draft; do
    if grep -qx "$want" <<<"$types"; then
        ok "pull_request.types names $want"
    else
        bad "pull_request.types does not name $want (it names: $(tr '\n' ' ' <<<"${types:-<the defaults>}"))"
    fi
done

# A job's `if:`, the line directly under `  <job>:` at four spaces of indent.
job_if() {
    awk -v job="$1" '
        $0 == "  " job ":" { inside = 1; next }
        inside && /^  [a-zA-Z_-]+:$/ { exit }
        inside && /^    if: / { sub(/^    if: /, ""); print; exit }
    ' "$CI"
}
job_needs() {
    awk -v job="$1" '
        $0 == "  " job ":" { inside = 1; next }
        inside && /^  [a-zA-Z_-]+:$/ { exit }
        inside && /^    needs: / { sub(/^    needs: /, ""); print; exit }
    ' "$CI"
}

# The jobs that take a runner on their own carry the guard.
for job in changes scripts; do
    cond="$(job_if "$job")"
    if [ "$cond" = "$GUARD" ]; then
        ok "jobs.$job is skipped for a draft"
    else
        bad "jobs.$job is not skipped for a draft (if: ${cond:-<none>}; want: $GUARD)"
    fi
done

# The macOS legs need changes, so they skip with it.
for job in library-tests test; do
    needs="$(job_needs "$job")"
    if [ "$needs" = "changes" ]; then
        ok "jobs.$job needs changes, so a draft skips it"
    else
        bad "jobs.$job does not need changes (needs: ${needs:-<none>}), so a draft could start it"
    fi
done

# ci-ok runs for a draft and is not green.
cond="$(job_if ci-ok)"
if [ "$cond" = "always()" ]; then
    ok "jobs.ci-ok runs whatever its legs did, including for a draft"
else
    bad "jobs.ci-ok is not if: always() (if: ${cond:-<none>}); a skipped ci-ok reads as passing"
fi
if bash "$REPO/scripts/check-ci-results.sh" "skipped skipped skipped skipped" "" >/dev/null 2>&1; then
    bad "check-ci-results.sh passes a run whose every leg was skipped, so a draft's ci-ok is green"
else
    ok "check-ci-results.sh fails a run whose every leg was skipped"
fi

if [ "$fails" -gt 0 ]; then
    echo "ci-draft-switch.sh: $fails check(s) failed" >&2
    exit 1
fi
echo "ci-draft-switch.sh: all checks passed"
