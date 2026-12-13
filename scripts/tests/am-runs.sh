#!/usr/bin/env bash
#
# am-runs.sh — a head whose only suites are another app's is red, the same
# head with a github-actions suite is green, a draft is not judged, and a
# project that cannot be read exits 4 (#603, #612).
#
# The recorded answer is #601's head `d67db5d`, whose only suites were
# `vercel` and `greptile-apps`: that is the pull request this refuses.
#
# Nothing here touches the network: AM_RUNS_FETCH replaces the gh call.
#
#   bash scripts/tests/am-runs.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="$REPO/scripts/am-runs"
fails=0
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT

check() { # check <what> <expected> <actual>
    if [ "$2" = "$3" ]; then
        echo "ok — $1"
    else
        echo "FAIL — $1: expected [$2] got [$3]" >&2
        fails=$((fails + 1))
    fi
}
contains() { # contains <what> <needle> <haystack>
    case "$3" in
        *"$2"*) echo "ok — $1" ;;
        *) echo "FAIL — $1: [$2] not in output" >&2; fails=$((fails + 1)) ;;
    esac
}
absent() { # absent <what> <needle> <haystack>
    case "$3" in
        *"$2"*) echo "FAIL — $1: [$2] in output" >&2; fails=$((fails + 1)) ;;
        *) echo "ok — $1" ;;
    esac
}

# The stub is called with every slug one request asks about. Each call is one
# line of AM_RUNS_CALLS: its slugs, space-separated. A slug with a
# <slug-with-dashes>.ratelimit fixture fails the call with that message, one
# with a .fail fixture fails it plainly -- so a combined request fails as a
# whole, and only that slug's own request fails after it. Otherwise each
# slug's .rows fixture is printed, slug first.
cat > "$sandbox/fetch" <<'STUB'
#!/usr/bin/env bash
[ -z "${AM_RUNS_CALLS:-}" ] || printf '%s\n' "$*" >> "$AM_RUNS_CALLS"
for slug in "$@"; do
    key="$(printf '%s' "$slug" | tr '/' '-')"
    [ ! -f "$AM_RUNS_FIXTURES/$key.ratelimit" ] || { cat "$AM_RUNS_FIXTURES/$key.ratelimit" >&2; exit 1; }
    [ ! -f "$AM_RUNS_FIXTURES/$key.fail" ] || exit 1
done
for slug in "$@"; do
    key="$(printf '%s' "$slug" | tr '/' '-')"
    [ ! -f "$AM_RUNS_FIXTURES/$key.rows" ] || \
        awk -v s="$slug" '{ print s "\037" $0 }' "$AM_RUNS_FIXTURES/$key.rows"
done
exit 0
STUB
chmod +x "$sandbox/fetch"
export AM_RUNS_FETCH="$sandbox/fetch"
export AM_RUNS_FIXTURES="$sandbox"
# The cache lives in this run's sandbox, and until its own section below
# every call asks: a TTL of 0 reads no entry.
export XDG_CACHE_HOME="$sandbox/cache"
export AM_GITHUB_CACHE_TTL=0
calls="$sandbox/calls"
export AM_RUNS_CALLS="$calls"
ncalls() { wc -l < "$calls" | tr -d ' '; }

# row <number> <url> <head> <apps>: one promoted pull request's answer.
row() {
    printf '%s\x1f%s\x1f%s\x1f%s\n' "$1" "$2" "$3" "$4"
}
# The recorded #601 head: vercel and greptile-apps reported, github-actions
# did not, so the pull request shows "no checks reported" and reads CLEAN.
row 601 https://github.com/antimatter-studios/diskjockey/pull/601 \
    d67db5d5b3e6a3d6d7b0f8c5f3c0c6e0a3b8d1f4 greptile-apps,vercel \
    > "$sandbox/antimatter-studios-diskjockey.rows"
# A pull request whose head carries the repository's own run, beside another app.
row 639 https://github.com/antimatter-studios/rust-fs-core/pull/639 \
    efeafbc95c2f480db17bdc9a6e817b6f873cb0e9 github-actions \
    > "$sandbox/antimatter-studios-rust-fs-core.rows"
# rust-lzo1x has no open pull request at all: no fixture, and no row.
THREE=(--project diskjockey --project rust-fs-core --project rust-lzo1x)

# ------------------------------------------ 1. a head with no github-actions run
: > "$calls"
out="$("$BIN" "${THREE[@]}" 2>&1)"; rc=$?
check "a head whose only suites are other apps is red" 1 "$rc"
contains "the red row names the pull request" "#601" "$out"
contains "and its head" "d67db5d5b3e6a3d6d7b0f8c5f3c0c6e0a3b8d1f4" "$out"
contains "and what did report" "greptile-apps,vercel" "$out"
contains "it says why that matters" "reads as CLEAN" "$out"
check "the green pull request is listed beside it" 1 "$(printf '%s\n' "$out" | grep -c '^rust-fs-core')"
check "a project with no open pull request lists nothing" 0 "$(printf '%s\n' "$out" | grep -c '^rust-lzo1x')"
check "one request covers every project" 1 "$(ncalls)"
check "the summary counts the one without a run" 1 \
    "$(printf '%s\n' "$out" | sed -n 's/.*, \([0-9]*\) without a GitHub Actions run/\1/p')"

# ------------------------------------------------ 2. the same head, green
row 601 https://github.com/antimatter-studios/diskjockey/pull/601 \
    d67db5d5b3e6a3d6d7b0f8c5f3c0c6e0a3b8d1f4 github-actions,greptile-apps,vercel \
    > "$sandbox/antimatter-studios-diskjockey.rows"
: > "$calls"
out="$("$BIN" "${THREE[@]}" 2>&1)"; rc=$?
check "a head with a github-actions suite is green" 0 "$rc"
contains "the summary counts it" "0 without a GitHub Actions run" "$out"

# ------------------------------------------------------------- 3. the table
out="$("$BIN" "${THREE[@]}" --tsv 2>/dev/null)"; rc=$?
check "tsv exits 0" 0 "$rc"
check "tsv has its header" "project	pr	url	head	apps" "$(printf '%s\n' "$out" | head -1)"
check "tsv has one row per promoted pull request" 2 "$(printf '%s\n' "$out" | tail -n +2 | wc -l | tr -d ' ')"

# ------------------------------------ 4. a project with no answer is not a pass
: > "$calls"
cat > "$sandbox/antimatter-studios-rust-fs-core.ratelimit" <<'LIMIT'
gh: API rate limit exceeded for user ID 1
LIMIT
out="$("$BIN" "${THREE[@]}" 2>&1)"; rc=$?
check "a rate limit exits 5" 5 "$rc"
absent "and prints no table" "TOTAL" "$out"
rm -f "$sandbox/antimatter-studios-rust-fs-core.ratelimit"

: > "$calls"
: > "$sandbox/antimatter-studios-rust-fs-core.fail"
out="$("$BIN" "${THREE[@]}" 2>&1)"; rc=$?
check "an unreadable project exits 4" 4 "$rc"
contains "the fallback asks that project on its own" "FETCH FAILED  rust-fs-core" "$out"
contains "and says the list is incomplete" "incomplete BY THAT MUCH" "$out"
rm -f "$sandbox/antimatter-studios-rust-fs-core.fail"

# --------------------------------------------------------------- 5. the cache
export AM_GITHUB_CACHE_TTL=300
rm -rf "$sandbox/cache"
: > "$calls"
"$BIN" "${THREE[@]}" >/dev/null 2>&1
check "the first run asks GitHub" 1 "$(ncalls)"
"$BIN" "${THREE[@]}" >/dev/null 2>&1
check "a run inside the TTL asks nothing" 1 "$(ncalls)"
"$BIN" "${THREE[@]}" --no-cache >/dev/null 2>&1
check "--no-cache asks again" 2 "$(ncalls)"
# A failed fetch keeps nothing: the entry it would have kept is absent, so the
# next run asks for that project again rather than reading a failure as an
# answer.
rm -rf "$sandbox/cache"
: > "$sandbox/antimatter-studios-rust-lzo1x.fail"
"$BIN" "${THREE[@]}" >/dev/null 2>&1
rm -f "$sandbox/antimatter-studios-rust-lzo1x.fail"
: > "$calls"
"$BIN" "${THREE[@]}" >/dev/null 2>&1
check "a failed fetch leaves no entry behind" 1 "$(ncalls)"
export AM_GITHUB_CACHE_TTL=0

# ------------------------------------------------------- 6. a draft is skipped
# The exclusion is the filter's, so it is driven from a recorded answer in the
# API's own shape: a draft runs nothing on purpose (#623), and a promoted
# pull request whose only suites are another app's is the one this names.
cat > "$sandbox/answer.json" <<'ANSWER'
{"data":{"r0":{"pullRequests":{"nodes":[
  {"number":601,"url":"https://github.com/antimatter-studios/diskjockey/pull/601","isDraft":false,
   "headRefOid":"d67db5d5b3e6a3d6d7b0f8c5f3c0c6e0a3b8d1f4",
   "statusCheckRollup":{"contexts":{"nodes":[
     {"__typename":"CheckRun","checkSuite":{"app":{"slug":"vercel"}}},
     {"__typename":"CheckRun","checkSuite":{"app":{"slug":"greptile-apps"}}}]}}},
  {"number":602,"url":"https://github.com/antimatter-studios/diskjockey/pull/602","isDraft":true,
   "headRefOid":"0000000000000000000000000000000000000000","statusCheckRollup":null}
]}}}}
ANSWER
filter="$("$BIN" --print-jq)"
filtered="$(jq -r "$filter" "$sandbox/answer.json" 2>&1)"
absent "a draft is not judged" "602" "$filtered"
contains "a promoted head keeps every app that reported" "vercel" "$filtered"
contains "and github-actions is absent from it, as it was" "greptile-apps,vercel" "$filtered"

# ------------------------------------------------------- 7. argument checking
out="$("$BIN" --project nowhere 2>&1)"; rc=$?
check "an unknown project exits 2" 2 "$rc"
contains "and names itself" "am-runs: 'nowhere' is not a constellation project" "$out"
out="$("$BIN" --bogus 2>&1)"; rc=$?
check "an unknown argument exits 2" 2 "$rc"
out="$("$BIN" --print-jq 2>&1)"; rc=$?
check "the filter prints and exits 0" 0 "$rc"
contains "the filter keeps a promoted pull request" "select(.isDraft | not)" "$out"
# The filter as written in the script is what --print-jq prints.
check "the script holds the filter it prints" 1 "$(grep -c '^RUNS_JQ=' "$BIN")"

echo "am-runs: all checks passed"
exit $((fails > 0))
