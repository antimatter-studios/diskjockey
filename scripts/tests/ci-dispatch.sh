#!/usr/bin/env bash
# ci.yml can be started by hand on any branch, and a run started that way is
# the full pipeline. A pull request's test-only commit is pushed to its own
# red/<branch> ref and CI is dispatched there with
# `gh workflow run ci.yml --ref red/<branch>`, so the run records the new tests
# failing without the fix (#405). Without `workflow_dispatch` that dispatch is
# refused; with it but with the `changes` job answering `false`, or a job gated
# on the event, the run is green for having tested nothing -- which reads
# exactly like the red it was meant to record never happening.
#
#   bash scripts/tests/ci-dispatch.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CI="$REPO/.github/workflows/ci.yml"

fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1" >&2; fails=$((fails + 1)); }

[ -f "$CI" ] || { echo "FAIL  .github/workflows/ci.yml is missing" >&2; exit 1; }

# The triggers: the keys indented one level under the top-level `on:`.
triggers="$(awk '
    /^on:/ { inside = 1; next }
    inside && /^[^ #]/ { exit }
    inside && /^  [a-z_]+:/ { sub(/^  /, ""); sub(/:.*/, ""); print }
' "$CI")"

for want in pull_request merge_group workflow_dispatch; do
    if grep -qx "$want" <<<"$triggers"; then
        ok "ci.yml runs on $want"
    else
        bad "ci.yml does not run on $want (its triggers: $(tr '\n' ' ' <<<"$triggers"))"
    fi
done

# The `changes` job's classifier, run as a dispatch would run it. A dispatch
# carries no pull request, merge group or push range, so the classifier has
# nothing to diff and must answer `true`: the full pipeline, so the Xcode build
# and the library tests run rather than being skipped as a documentation-only
# change. This executes the script in ci.yml rather than reading it, so it
# holds whatever the script becomes.
classify="$(awk '
    /^      - name: Classify the change/ { inside = 1; next }
    inside && /^        run: \|/ { body = 1; next }
    body && /^          / { sub(/^          /, ""); print; next }
    body && /^$/ { print; next }
    body { exit }
' "$CI")"

if ! grep -q 'GITHUB_OUTPUT' <<<"$classify"; then
    bad "the changes job's classifier was not found in ci.yml (step \"Classify the change\")"
else
    sandbox="$(mktemp -d)"
    trap 'rm -rf "$sandbox"' EXIT
    out="$sandbox/github-output"
    : > "$out"
    (
        cd "$sandbox" &&
            EVENT=workflow_dispatch REF=refs/heads/red/some-branch \
            PR_BASE='' PR_HEAD='' MQ_BASE='' MQ_HEAD='' PUSH_BEFORE='' PUSH_AFTER='' \
            GITHUB_OUTPUT="$out" bash -c "$classify"
    ) > "$sandbox/log" 2>&1
    rc=$?
    if [ "$rc" -eq 0 ] && grep -qx 'code=true' "$out"; then
        ok "a dispatch is classified as needing the full pipeline"
    else
        bad "a dispatch is not classified code=true (rc $rc, output: $(cat "$out"), log: $(cat "$sandbox/log"))"
    fi
fi

# A job or step gated on the event, or on the event's payload, can drop a
# dispatch from the pipeline while every check above still passes: a dispatch
# has no pull request in its payload. The one gate allowed is a condition whose
# first term is `github.event_name != 'pull_request' ||`: that term is true for
# a dispatch (and for push and merge_group), so the disjunction is true and a
# dispatch runs the job whatever follows. That is the draft guard (#623). Any
# other event gate must extend this guard to prove a dispatch still runs it.
PROVEN_PREFIX="github.event_name != 'pull_request' || "
event_gates() {
    grep -nE '^ *if:.*github\.event(_name|\.)' "$1" | while IFS= read -r line; do
        cond="${line#*if: }"
        [ "${cond#"$PROVEN_PREFIX"}" != "$cond" ] || printf '%s\n' "$line"
    done
}
gated="$(event_gates "$CI")"
if [ -z "$gated" ]; then
    ok "no job or step is gated on the event in a way that can skip a dispatch"
else
    bad "ci.yml gates on the event, which can skip a dispatch: $gated"
fi

# The exemption is no wider than its proof: an event gate that is not the
# proven disjunction is still caught, including one that only contains it.
probe="$(mktemp -d)"
for cond in "github.event_name == 'pull_request'" \
            "!github.event.pull_request.draft" \
            "always() && (github.event_name != 'pull_request' || !github.event.pull_request.draft)"; do
    printf 'jobs:\n  x:\n    if: %s\n' "$cond" >"$probe/ci.yml"
    if [ -n "$(event_gates "$probe/ci.yml")" ]; then
        ok "an unproven event gate is still caught: $cond"
    else
        bad "an unproven event gate passes: $cond"
    fi
done
rm -rf "$probe"

[ "$fails" -eq 0 ] || exit 1
echo "ci-dispatch: all checks passed"
