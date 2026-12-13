#!/usr/bin/env bash
#
# pr-heads-have-actions-suite.sh — something asks the checker that refuses a
# pull request head GitHub Actions never ran (#630, from #603 and #612).
#
# scripts/check-actions-suite.sh answers the question for one head, and
# scripts/tests/pr-head-has-actions-suite.sh is its only caller: no chore
# task, no workflow step and no am-* command runs it. So the answer #603
# needed exists, is tested, and is asked by nothing — the shape of a gate that
# cannot fail, because a lane reads `statusCheckRollup` and an empty rollup
# reads as CLEAN.
#
# This drives the caller that #630 asks for, scripts/check-pr-heads.sh, over
# three projects. Nothing here touches the network: AM_PR_HEADS_FETCH replaces
# the per-project pull request list and AM_SUITES_FETCH replaces the per-head
# check-suite call, the seam scripts/check-actions-suite.sh already has.
#
#   bash scripts/tests/pr-heads-have-actions-suite.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="$REPO/scripts/check-pr-heads.sh"
CHORES="$REPO/chores.yml"
FIXTURES="$REPO/scripts/tests/fixtures"
fails=0
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT

ok() { echo "ok — $1"; }
fail() { echo "FAIL — $1" >&2; fails=$((fails + 1)); }

# The recorded #601 heads, from the check-suites fixtures #624 added: d67db5d
# carried only vercel and greptile-apps, and b59faae carried github-actions
# beside them.
RED_SHA=d67db5d66506e5e2dd6d79b88d8fa75d157781a8
GREEN_SHA=b59faaeedeb0c2218cb6a1b460ab9e62b25338ae

# Heads with no suites at all: the second project's promoted head, and the two
# drafts, which carry their own shas so a read of one is distinguishable.
NOTHING_SHA=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
DRAFT_A_SHA=dddddddddddddddddddddddddddddddddddddddd
DRAFT_B_SHA=ffffffffffffffffffffffffffffffffffffffff
printf '{"total_count":0,"check_suites":[]}\n' > "$sandbox/check-suites-eeeeeee.json"
printf '{"total_count":0,"check_suites":[]}\n' > "$sandbox/check-suites-ddddddd.json"
printf '{"total_count":0,"check_suites":[]}\n' > "$sandbox/check-suites-fffffff.json"

# The per-project pull request list: <number> TAB <ready|draft> TAB <head> TAB <url>.
# A project with no file is a fetch that failed.
heads="$sandbox/heads"
cat > "$heads" <<STUB
#!/usr/bin/env bash
f="$sandbox/\${1//\//_}.tsv"
[ -f "\$f" ] || { echo "stub: cannot read the pull requests of \$1" >&2; exit 1; }
cat "\$f"
STUB
chmod +x "$heads"

printf '601\tdraft\t%s\thttps://github.com/antimatter-studios/diskjockey/pull/601\n' "$DRAFT_A_SHA" \
    > "$sandbox/antimatter-studios_diskjockey.tsv"
printf '610\tready\t%s\thttps://github.com/antimatter-studios/diskjockey/pull/610\n' "$RED_SHA" \
    >> "$sandbox/antimatter-studios_diskjockey.tsv"
printf '76\tdraft\t%s\thttps://github.com/antimatter-studios/rust-img-qcow2/pull/76\n' "$DRAFT_B_SHA" \
    > "$sandbox/antimatter-studios_rust-img-qcow2.tsv"
printf '77\tready\t%s\thttps://github.com/antimatter-studios/rust-img-qcow2/pull/77\n' "$NOTHING_SHA" \
    >> "$sandbox/antimatter-studios_rust-img-qcow2.tsv"
printf '5\tready\t%s\thttps://github.com/antimatter-studios/rust-fs-core/pull/5\n' "$GREEN_SHA" \
    > "$sandbox/antimatter-studios_rust-fs-core.tsv"

# The per-head suites: the sandbox fixture first, then the recorded ones.
suites="$sandbox/suites"
cat > "$suites" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$sandbox/suite-calls"
f="$sandbox/check-suites-\${2:0:7}.json"
[ -f "\$f" ] || f="$FIXTURES/check-suites-\${2:0:7}.json"
[ -f "\$f" ] || { echo "stub: no fixture for \$2" >&2; exit 1; }
cat "\$f"
STUB
chmod +x "$suites"

run() { # run <args...> -> sets out, rc
    out="$(AM_PR_HEADS_FETCH="$heads" AM_SUITES_FETCH="$suites" bash "$BIN" "$@" 2>&1)"
    rc=$?
}

if [ ! -f "$BIN" ]; then
    fail "scripts/check-pr-heads.sh exists, so the checker is asked by something (#630)"
elif [ ! -x "$BIN" ]; then
    fail "scripts/check-pr-heads.sh is executable"
else
    ok "scripts/check-pr-heads.sh exists"
    grep -q 'check-actions-suite\.sh' "$BIN" \
        && ok "the caller runs scripts/check-actions-suite.sh" \
        || fail "scripts/check-pr-heads.sh does not name scripts/check-actions-suite.sh"

    # The checker is asked from a task, not only from its own guard and a
    # comment: #630's first acceptance criterion.
    if grep -qE '^  pr:heads:' "$CHORES" && grep -q 'scripts/check-pr-heads\.sh' "$CHORES"; then
        ok "chores.yml's pr:heads task runs the caller"
    else
        fail "chores.yml has no pr:heads task running scripts/check-pr-heads.sh"
    fi

    # Two projects, each with a promoted head that has no run at all, and one
    # head that does: the rows named are those two, and nothing else.
    run --project diskjockey --project rust-img-qcow2 --project rust-fs-core
    [ "$rc" = 1 ] && ok "two heads with no run exit 1" \
        || fail "two heads with no run should exit 1, exited $rc: $out"
    case "$out" in
        *'diskjockey#610'*) ok "the first project's head is named" ;;
        *) fail "diskjockey#610 is not named: $out" ;;
    esac
    case "$out" in
        *'rust-img-qcow2#77'*) ok "the second project's head is named" ;;
        *) fail "rust-img-qcow2#77 is not named: $out" ;;
    esac
    case "$out" in
        *"$RED_SHA"*) ok "the refusal names the head's sha" ;;
        *) fail "the refusal does not name $RED_SHA: $out" ;;
    esac
    case "$out" in
        *'diskjockey#601'*|*'rust-img-qcow2#76'*)
            fail "a draft with no run is listed, and #623 makes that the design: $out" ;;
        *) ok "a draft with no run is not listed" ;;
    esac
    case "$out" in
        *'rust-fs-core#5'*)
            fail "a head with a github-actions suite is listed: $out" ;;
        *) ok "a head with a github-actions suite is not listed" ;;
    esac

    # The suite fetch is asked about the promoted heads, not the drafts, and not
    # a head whose project was not asked for.
    grep -q "^antimatter-studios/diskjockey $RED_SHA" "$sandbox/suite-calls" \
        && ok "the promoted head's suites are read" \
        || fail "the promoted head's suites were not read"
    grep -q "^antimatter-studios/rust-fs-core $GREEN_SHA" "$sandbox/suite-calls" \
        && ok "the head with a suite is read, so its answer is the checker's" \
        || fail "the head with a suite was not read"
    if grep -qE "^antimatter-studios/diskjockey $DRAFT_A_SHA|^antimatter-studios/rust-img-qcow2 $DRAFT_B_SHA" "$sandbox/suite-calls"; then
        fail "a draft's head was read, and #623 makes a draft run nothing on purpose"
    else
        ok "no draft's head is read"
    fi

    # An unreadable project is never a pass: it is named, and the run is red
    # with a status of its own, not the absent-suite verdict.
    run --project diskjockey --project rust-lzo1x
    [ "$rc" = 2 ] && ok "an unreadable project exits 2" \
        || fail "an unreadable project should exit 2, exited $rc: $out"
    case "$out" in
        *'rust-lzo1x'*) ok "the unreadable project is named" ;;
        *) fail "the unreadable project is not named: $out" ;;
    esac

    # Every promoted head with a run is green.
    run --project rust-fs-core
    [ "$rc" = 0 ] && ok "every promoted head has a run, exit 0" \
        || fail "a project whose every head ran should exit 0, exited $rc: $out"

    # A project name the constellation does not have is a usage error.
    out="$(AM_PR_HEADS_FETCH="$heads" AM_SUITES_FETCH="$suites" bash "$BIN" --project no-such-project 2>&1)"
    rc=$?
    [ "$rc" = 2 ] && ok "an unknown project exits 2" || fail "an unknown project exited $rc"
fi

if [ "$fails" -gt 0 ]; then
    echo "pr-heads-have-actions-suite: $fails check(s) failed" >&2
    exit 1
fi
echo "pr-heads-have-actions-suite: all checks passed"
