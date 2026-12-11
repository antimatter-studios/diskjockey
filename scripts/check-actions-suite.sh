#!/usr/bin/env bash
# check-actions-suite.sh — is there a GitHub Actions check suite on this commit?
#
#   scripts/check-actions-suite.sh <owner/repo> <sha>
#
# ci-ok is the aggregate that refuses a failed, cancelled or skipped leg, but it
# lives inside the run: a commit GitHub Actions never ran has no ci-ok to fail.
# That is not hypothetical. #601's head d67db5d, pushed after the pull request
# joined a stack, carried only the vercel and greptile-apps suites, and
# `gh pr view` called it CLEAN, because a pull request with no checks has no
# failing checks (#603, now #612). So this asks the commit's check suites.
#
# Any github-actions suite counts, whatever it concluded: a failed run is still
# a run, and its verdict belongs to the required checks. This answers only
# whether one exists.
#
# Exit status:
#   0  at least one github-actions suite
#   1  none; the suites that are there are named
#   2  a usage error, or the fetch failed (an unread answer is never a pass)
#
# AM_SUITES_FETCH, when set, is a command called as `<owner/repo> <sha>` in
# place of `gh api repos/<owner/repo>/commits/<sha>/check-suites`, for tests.
set -uo pipefail

if [ "$#" -ne 2 ] || [ -z "$1" ] || [ -z "$2" ]; then
    echo 'usage: check-actions-suite.sh <owner/repo> <sha>' >&2
    exit 2
fi
repo="$1"
sha="$2"

fetch() {
    if [ -n "${AM_SUITES_FETCH:-}" ]; then
        "$AM_SUITES_FETCH" "$repo" "$sha"
    else
        gh api "repos/$repo/commits/$sha/check-suites?per_page=100"
    fi
}

if ! json="$(fetch)"; then
    echo "check-actions-suite: could not read the check suites of $repo@$sha" >&2
    exit 2
fi

if ! slugs="$(printf '%s' "$json" | jq -er '[.check_suites[].app.slug] | join(" ")')"; then
    echo "check-actions-suite: the answer for $repo@$sha is not a check-suites list" >&2
    exit 2
fi

for slug in $slugs; do
    if [ "$slug" = github-actions ]; then
        echo "check-actions-suite: $repo@$sha has a github-actions check suite"
        exit 0
    fi
done

echo "check-actions-suite: $repo@$sha has no github-actions check suite, so no required check ran on it (suites: ${slugs:-none})" >&2
exit 1
