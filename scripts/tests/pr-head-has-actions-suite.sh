#!/usr/bin/env bash
#
# pr-head-has-actions-suite.sh — a pull request head that GitHub Actions never
# ran is refused, because ci-ok cannot refuse it (#612, from #603).
#
# A pull request linked into a stack once stopped getting pull_request runs:
# #601's head d67db5d carried only the vercel and greptile-apps suites, and
# `gh pr view` read it as CLEAN, since a pull request with no checks has no
# failing checks. ci-ok is an aggregate inside the run, so a run that never
# starts cannot fail it. scripts/check-actions-suite.sh asks the head commit's
# check suites instead.
#
# The fixtures are the API's answers for the two #601 heads, recorded
# 2026-12-11 from `gh api repos/antimatter-studios/diskjockey/commits/<sha>/check-suites`
# and cut to the fields the checker reads. Nothing here touches the network:
# AM_SUITES_FETCH replaces the gh call.
#
#   bash scripts/tests/pr-head-has-actions-suite.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="$REPO/scripts/check-actions-suite.sh"
FIXTURES="$REPO/scripts/tests/fixtures"
fails=0
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT

ok() { echo "ok — $1"; }
fail() { echo "FAIL — $1" >&2; fails=$((fails + 1)); }

# The stub prints the fixture named for the sha's first seven characters, from
# the sandbox first and then the recorded fixtures, and records the arguments
# it was called with. An unknown sha fails the fetch.
stub="$sandbox/fetch"
cat > "$stub" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$sandbox/calls"
f="$sandbox/check-suites-\${2:0:7}.json"
[ -f "\$f" ] || f="$FIXTURES/check-suites-\${2:0:7}.json"
[ -f "\$f" ] || { echo "stub: no fixture for \$2" >&2; exit 1; }
cat "\$f"
STUB
chmod +x "$stub"
printf '{"total_count":0,"check_suites":[]}\n' > "$sandbox/check-suites-0000000.json"

run() { # run <sha> -> sets out, rc
    out="$(AM_SUITES_FETCH="$stub" bash "$BIN" antimatter-studios/diskjockey "$1" 2>&1)"
    rc=$?
}

if [ ! -f "$BIN" ]; then
    fail "scripts/check-actions-suite.sh exists (the checker #612 asks for)"
else
    # The recorded red: vercel and greptile-apps only.
    run d67db5d66506e5e2dd6d79b88d8fa75d157781a8
    [ "$rc" = 1 ] && ok "d67db5d, no github-actions suite, exits 1" \
        || fail "d67db5d should exit 1, exited $rc: $out"
    case "$out" in
        *d67db5d*) ok "the refusal names the sha" ;;
        *) fail "the refusal does not name the sha: $out" ;;
    esac
    case "$out" in
        *vercel*greptile-apps*|*greptile-apps*vercel*) ok "the refusal names the suites it did see" ;;
        *) fail "the refusal does not name vercel and greptile-apps: $out" ;;
    esac

    # The recorded green: two github-actions suites beside the same two apps.
    # One of them concluded failure; a failed run is still a run, and its
    # verdict is the required checks' business, not this one's.
    run b59faaeedeb0c2218cb6a1b460ab9e62b25338ae
    [ "$rc" = 0 ] && ok "b59faae, two github-actions suites, exits 0" \
        || fail "b59faae should exit 0, exited $rc: $out"

    # No suites at all is the same absence.
    run 0000000000000000000000000000000000000000
    [ "$rc" = 1 ] && ok "a commit with no suites at all exits 1" \
        || fail "no suites should exit 1, exited $rc: $out"

    # A fetch that fails is not an answer: it must not pass, and it must not
    # be confused with an absent suite.
    run 1111111111111111111111111111111111111111
    [ "$rc" = 2 ] && ok "a failed fetch exits 2" \
        || fail "a failed fetch should exit 2, exited $rc: $out"

    # The fetch is asked about exactly this repository and sha.
    first="$(head -n1 "$sandbox/calls" 2>/dev/null)"
    [ "$first" = "antimatter-studios/diskjockey d67db5d66506e5e2dd6d79b88d8fa75d157781a8" ] \
        && ok "the fetch is called with the repository and the sha" \
        || fail "the fetch was called with [$first]"

    # Usage errors are status 2, not a verdict.
    out="$(AM_SUITES_FETCH="$stub" bash "$BIN" 2>&1)"; rc=$?
    [ "$rc" = 2 ] && ok "no arguments exits 2" || fail "no arguments exited $rc"
fi

if [ "$fails" -gt 0 ]; then
    echo "pr-head-has-actions-suite.sh: $fails check(s) failed" >&2
    exit 1
fi
echo "pr-head-has-actions-suite.sh: all checks passed"
