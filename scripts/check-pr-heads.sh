#!/usr/bin/env bash
#
# check-pr-heads.sh — every open, promoted pull request's head carries a
# GitHub Actions run (#630, from #603 and #612).
#
# A pull request's required checks are read from its statusCheckRollup, and that
# rollup is empty for a head GitHub Actions never ran: no failing checks then
# reads as CLEAN (#603). scripts/check-actions-suite.sh answers which suites a
# commit carries; until this, nothing outside the checker's own guard asked it.
#
#   scripts/check-pr-heads.sh                 every project
#   scripts/check-pr-heads.sh --project NAME  one project (repeatable)
#
# One GraphQL request per project reads its open pull requests, and the checker
# is then asked about each promoted head: one request per head, which is the
# only way to get that head's check suites.
#
# A draft is not judged: a draft runs nothing on purpose (#623).
#
# Exit status:
#   0  every open, promoted head has a github-actions suite
#   1  at least one does not; each one is named
#   2  a project could not be read — including more than one page of open pull
#      requests, which this does not page — or a usage error. An unread answer
#      is never a pass, because that is the same absence this looks for.
#
# Environment, for tests:
#   AM_PR_HEADS_FETCH  command called with <owner/repo>, printing one row per
#                      open pull request as `<number> TAB <ready|draft> TAB
#                      <head sha> TAB <url>`, in place of the GraphQL call
#   AM_SUITES_FETCH    passed through to scripts/check-actions-suite.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=constellation-repositories.sh
. "$HERE/constellation-repositories.sh"
CHECKER="$HERE/check-actions-suite.sh"
WANT=()

while [ $# -gt 0 ]; do
    case "$1" in
        --project)
            shift
            [ $# -gt 0 ] || { echo "check-pr-heads: --project needs a name" >&2; exit 2; }
            WANT+=("$1") ;;
        -h|--help)
            awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
            exit 0 ;;
        *)
            echo "check-pr-heads: unknown argument '$1'" >&2
            exit 2 ;;
    esac
    shift
done

if [ ! -x "$CHECKER" ]; then
    echo "check-pr-heads: $CHECKER is missing or not executable, so no head can be asked about" >&2
    exit 2
fi

names=(); slugs=()
for entry in "${CONSTELLATION_REPOSITORIES[@]}"; do
    names+=("${entry%%:*}"); slugs+=("${entry#*:}")
done

for want in "${WANT[@]}"; do
    known=0
    for name in "${names[@]}"; do [ "$name" = "$want" ] && known=1; done
    [ "$known" = 1 ] || { echo "check-pr-heads: '$want' is not in constellation-repositories.sh" >&2; exit 2; }
done

chosen() {
    [ ${#WANT[@]} -eq 0 ] && return 0
    local w
    for w in "${WANT[@]}"; do [ "$w" = "$1" ] && return 0; done
    return 1
}

PR_HEADS_QUERY='query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    pullRequests(first: 100, states: OPEN) {
      pageInfo { hasNextPage }
      nodes { number isDraft headRefOid url }
    }
  }
}'

fetch_heads() { # fetch_heads <owner/repo>
    local slug="$1"
    if [ -n "${AM_PR_HEADS_FETCH:-}" ]; then
        "$AM_PR_HEADS_FETCH" "$slug"
        return $?
    fi
    gh api graphql -F owner="${slug%%/*}" -F name="${slug#*/}" \
        -f query="$PR_HEADS_QUERY" --jq '
        .data.repository.pullRequests
        | if . == null then error("no pull requests in the answer")
          elif .pageInfo.hasNextPage then "!more"
          else (.nodes[]
                | [(.number | tostring),
                   (if .isDraft then "draft" else "ready" end),
                   .headRefOid, .url]
                | join("\t"))
          end'
}

missing=0
unread=0
heads=0
projects=0

for i in "${!slugs[@]}"; do
    name="${names[$i]}"; slug="${slugs[$i]}"
    chosen "$name" || continue
    projects=$((projects + 1))

    if ! rows="$(fetch_heads "$slug")"; then
        echo "check-pr-heads: $slug: the open pull requests could not be read, so nothing is known about its heads"
        unread=$((unread + 1))
        continue
    fi

    while IFS=$'\t' read -r number state sha url; do
        [ -z "$number" ] && continue
        if [ "$number" = '!more' ]; then
            echo "check-pr-heads: $slug: more than one page of open pull requests, and this reads one, so nothing is known about its heads"
            unread=$((unread + 1))
            break
        fi
        case "$number" in
            *[!0-9]*)
                echo "check-pr-heads: $slug: '$number' is not a pull request number"
                unread=$((unread + 1))
                break ;;
        esac
        [ "$state" = ready ] || continue
        heads=$((heads + 1))
        "$CHECKER" "$slug" "$sha" >/dev/null 2>&1
        rc=$?
        if [ "$rc" -eq 0 ]; then
            continue
        elif [ "$rc" -eq 1 ]; then
            echo "check-pr-heads: $slug#$number $sha $url has no github-actions check suite on its head"
            missing=$((missing + 1))
        else
            echo "check-pr-heads: $slug#$number $sha: the check suites could not be read, so nothing is known about it"
            unread=$((unread + 1))
        fi
    done <<< "$rows"
done

echo "check-pr-heads: $heads promoted head(s) across $projects project(s); $missing with no run, $unread unreadable"
if [ "$unread" -gt 0 ]; then
    exit 2
fi
if [ "$missing" -gt 0 ]; then
    exit 1
fi
exit 0
