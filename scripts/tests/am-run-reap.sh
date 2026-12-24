#!/usr/bin/env bash
#
# am-run-reap.sh — the run reaper cancels only a CI run whose result can no
# longer decide anything, and reads the facts again before it does (#677).
#
# The one thing it must never do is cancel a run somebody still needs: the
# group the merge queue is waiting on, the run of a pull request's current
# commit, a red: pull request's evidence, or anything on main, a tag, a
# schedule or a dispatch. Each is a case below, beside the two kinds it
# exists for, and so is every read that can fail: an unread fact keeps the
# run and says so.
#
# Nothing here touches the network: AM_RUN_REAP_GH replaces gh with a stub
# that serves GitHub's own JSON through the filters the script passes, and
# records every request. The cache is a directory in the sandbox.
#
#   bash scripts/tests/am-run-reap.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="$REPO/scripts/am-run-reap"
fails=0; held=0
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT

# One count at the end rather than a line per check, for the tier's budget.
ok()   { held=$((held + 1)); }
fail() { echo "FAIL — $1" >&2; fails=$((fails + 1)); }
contains() { # contains <what> <needle> <haystack>
    case "$3" in *"$2"*) ok ;; *) fail "$1: [$2] not in output: $3" ;; esac
}
lacks() { # lacks <what> <needle> <haystack>
    case "$3" in *"$2"*) fail "$1: [$2] is in the output: $3" ;; *) ok ;; esac
}
same() { # same <what> <wanted> <got>
    [ "$2" = "$3" ] && ok || fail "$1: wanted [$2], got [$3]"
}

[ -x "$BIN" ] || fail "scripts/am-run-reap exists and can be run"
command -v jq >/dev/null || fail "jq is needed to serve the fixtures: install jq"

# THE STUB. Fixtures live in $AM_STUB/<repository>/:
#   runs.json      an array of runs; the listing serves one status at a time
#   pulls.json     an array of pull requests, open and closed
#   queue.json     the queue's nodes; "null" is a branch with no queue
# A fixture changes while the script runs: <name>.later is served once a
# single run has been read again, <name>.after once a cancel was accepted.
# With $AM_STUB/ends, a cancelled run reads as completed, and only that one.
# $AM_STUB/fail holds substrings, one a line: a request containing one fails,
# as a rate limit when $AM_STUB/limited exists. Every request is appended to
# $AM_STUB/requests, and every cancel to $AM_STUB/cancels.
cat > "$sandbox/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
F="$AM_STUB"
[ "$1" = api ] || { echo "stub gh: unexpected $*" >&2; exit 3; }
shift
method=GET; path=""; filter=.; owner=""; name=""; branch=""
while [ $# -gt 0 ]; do
    case "$1" in
        -X) method="$2"; shift ;;
        --jq) filter="$2"; shift ;;
        --paginate) ;;
        -f) case "$2" in
                owner=*) owner="${2#*=}" ;;
                name=*) name="${2#*=}" ;;
                branch=*) branch="${2#*=}" ;;
            esac; shift ;;
        *) path="$1" ;;
    esac
    shift
done
request="$method $path"
[ "$path" = graphql ] && request="QUEUE $owner/$name $branch"
echo "$request" >> "$F/requests"
if [ -s "$F/fail" ] && printf '%s\n' "$request" | grep -qF -f "$F/fail"; then
    if [ -f "$F/limited" ]; then echo "gh: API rate limit exceeded (HTTP 403)" >&2
    else echo "gh: Bad Gateway (HTTP 502)" >&2; fi
    exit 1
fi
fixture() { # fixture <repository> <name> <when absent>
    local f="$F/$1/$2.json"
    if [ -f "$F/$1/cancelled" ] && [ -f "$f.after" ]; then cat "$f.after"
    elif [ -f "$F/$1/reread" ] && [ -f "$f.later" ]; then cat "$f.later"
    elif [ -f "$f" ]; then cat "$f"
    else printf '%s\n' "$3"; fi
}
if [ "$path" = graphql ]; then
    fixture "$name" queue '[]' | jq '{data: {repository: {mergeQueue:
        (if . == null then null else {entries: {pageInfo: {hasNextPage: (length > 100)}, nodes: .}} end)}}}' \
        | jq -r "$filter"
    exit
fi
rest="${path#repos/*/}"; repo="${rest%%/*}"; rest="${rest#"$repo"}"
[ -d "$F/$repo" ] || mkdir -p "$F/$repo"
case "$method $rest" in
    "POST /actions/runs/"*)
        echo "$repo ${rest#/actions/runs/}" >> "$F/cancels"
        [ -f "$F/refuse" ] && { echo "gh: Cannot cancel a workflow run (HTTP 409)" >&2; exit 1; }
        touch "$F/$repo/cancelled" ;;
    "GET /actions/runs?"*)
        status="${rest#*status=}"; status="${status%%&*}"
        fixture "$repo" runs '[]' | jq --arg s "$status" '{workflow_runs: map(select(.status == $s))}' | jq -r "$filter" ;;
    "GET /actions/runs/"*)
        touch "$F/$repo/reread"
        fixture "$repo" runs '[]' | jq --argjson id "${rest##*/}" '.[] | select(.id == $id)' \
            | if [ -f "$F/ends" ] && grep -qx "$repo ${rest##*/}/cancel" "$F/cancels"; then jq '.status = "completed"'; else cat; fi \
            | jq -r "$filter" ;;
    "GET /pulls?"*)
        state="${rest#*state=}"; state="${state%%&*}"
        head=""; case "$rest" in *head=*) head="${rest#*head=}"; head="${head%%&*}" ;; esac
        fixture "$repo" pulls '[]' | jq --arg s "$state" --arg h "$head" \
            'map(select(($s == "all" or .state == $s) and ($h == "" or .head.label == $h)))' | jq -r "$filter" ;;
    "GET ") if [ -f "$F/$repo/default" ]; then cat "$F/$repo/default"; else echo main; fi \
        | jq -R '{default_branch: .}' | jq -r "$filter" ;;
    *) echo "stub gh: unexpected $method $path" >&2; exit 3 ;;
esac
STUB
chmod +x "$sandbox/gh"
export AM_RUN_REAP_GH="$sandbox/gh" AM_RUN_REAP_SETTLE_SECS=0
export AM_STUB="$sandbox/stub" XDG_CACHE_HOME="$sandbox/cache"
unset AM_GITHUB_CACHE_TTL

fresh() { rm -rf "$AM_STUB" "$XDG_CACHE_HOME"; mkdir -p "$AM_STUB/rust-fs-btrfs"; : > "$AM_STUB/cancels"; : > "$AM_STUB/requests"; }
D="$AM_STUB/rust-fs-btrfs"
sha() { printf '%s' "$1" | awk '{ s = $0; while (length(s) < 40) s = s "0"; print substr(s, 1, 40) }'; }
run() { # run <id> <event> <branch> <sha> [title] [status] [head owner]
    jq -n --argjson id "$1" --arg e "$2" --arg b "$3" --arg s "$(sha "$4")" --arg t "${5:-a change}" \
        --arg st "${6:-queued}" --arg o "${7-antimatter-studios}" '{id: $id, event: $e, head_branch: $b,
        head_sha: $s, display_title: $t, status: $st, created_at: "2026-12-22T15:20:40Z",
        html_url: "https://example.invalid/runs/\($id)",
        head_repository: (if $o == "" then null else {owner: {login: $o}} end)}'
}
pull() { # pull <number> <state> <branch> <sha> [title] [head owner]
    jq -n --argjson n "$1" --arg st "$2" --arg b "$3" --arg s "$(sha "$4")" --arg t "${5:-a change}" \
        --arg o "${6:-antimatter-studios}" '{number: $n, state: $st, title: $t, merged_at: null,
        head: {sha: $s, ref: $b, label: "\($o):\($b)"}}'
}
entry() { # entry <number> <head sha, or - when it has none yet>
    local h=null; [ "$2" = - ] || h="{\"oid\": \"$(sha "$2")\"}"
    jq -n --argjson n "$1" --argjson h "$h" '{pullRequest: {number: $n}, headCommit: $h}'
}
group() { printf 'gh-readonly-queue/%s/pr-%s-%s' "$1" "$2" "$(sha "$3")"; }
reap() { "$BIN" --repo rust-fs-btrfs "$@" 2>&1; }

# ------------------------------------------------- 1. what it lists and keeps
fresh
{
    run 101 merge_group "$(group main 7 ba5e1)" dead1          # its entry is gone
    run 102 merge_group "$(group main 7 ba5e2)" 11fe2          # the entry that replaced it
    run 103 merge_group "$(group main 8 ba5e2)" dead3          # queued again on the SAME base
    run 104 merge_group "$(group main 9 ba5e2)" 0dd4           # its entry has no commit yet
    run 105 merge_group "not-a-queue-branch" 0dd5
    run 201 pull_request feat/moved 01d1                       # its pull request moved on
    run 202 pull_request feat/moved cafe2 "a change" in_progress  # the current commit
    run 203 pull_request feat/closed c105ed                    # its pull request closed
    run 204 pull_request feat/red 01d4                         # titled red: now
    run 205 pull_request feat/was-red 01d5 "Red: it fails"     # titled red: when it ran
    run 206 pull_request feat/unknown 01d6                     # no pull request found
    run 207 pull_request feat/shared-old 5a4ed                 # another open one has this head
    run 208 pull_request main 01d8 "a change" queued stranger
    run 209 pull_request feat/gone-fork 01d9 "a change" queued ""
    run 210 pull_request 'feat/a&b' 01da
    run 211 pull_request feat/moved 01db "a change" completed
    run 212 pull_request feat/moved 01dc "a change" waiting
    run 213 pull_request feat/moved 01dd "a change" pending
    run 214 pull_request feat/moved 01de "a change" in_progress
    run 301 push main 3a11
    run 302 push v1.2.3 3a12
    run 303 release v1.2.3 3a13
    run 304 schedule main 3a14
    run 305 workflow_dispatch red/feat 3a15
    run 306 workflow_dispatch main 3a16
    run 307 pull_request_target feat/moved 3a17
    run 308 workflow_run feat/moved 3a18
} | jq -s . > "$D/runs.json"
{
    pull 1 open feat/moved cafe2
    pull 2 closed feat/closed c105ed
    pull 3 open feat/red cafe3 "red: it fails"
    pull 4 open feat/was-red cafe4
    pull 5 open feat/shared-new 5a4ed
    pull 6 closed feat/shared-old 5a4ed
    pull 10 closed feat/moved 01db "an earlier one"
} | jq -s . > "$D/pulls.json"
{ entry 7 11fe2; entry 8 11fe3; entry 9 -; } | jq -s . > "$D/queue.json"

out="$(reap)"; rc=$?
same "listing exits 0" 0 "$rc"
same "exactly the runs that decide nothing are listed" "101 103 201 203 212 213 214" \
    "$(printf '%s\n' "$out" | awk -F'\t' '$2 == "would cancel" { sub(/.*\//, "", $3); print $3 }' | sort | xargs)"
same "listing cancels nothing" "" "$(cat "$AM_STUB/cancels")"
lacks "listing sends no write" "POST" "$(cat "$AM_STUB/requests")"
row() { printf '%s\n' "$out" | grep "runs/$1	"; }
contains "a removed entry's run names its pull request" "#7 " "$(row 101)"
contains "a moved pull request's run says where it moved" "#1 is at cafe2000" "$(row 201)"
contains "a closed pull request's run says so" "#2 is closed" "$(row 203)"
contains "the run is given as a full link" "https://example.invalid/runs/101" "$(row 101)"
for id in 305 306; do contains "dispatch run $id is listed for a look" "	look	" "$(row $id)"; done
for id in 104 105 204 205 206 209 210; do contains "run $id is kept with a reason" "	keep	" "$(row $id)"; done
contains "an entry with no commit yet is the reason" "no commit yet" "$(row 104)"
contains "a red: pull request is the reason" "red:" "$(row 204)"
contains "a red: run is the reason after a new title" "red:" "$(row 205)"
contains "a missing pull request is the reason" "no pull request" "$(row 206)"
for id in 102 202 207 208 301 302 303 304 307 308; do
    lacks "run $id is not selected" "runs/$id	" "$(printf '%s\n' "$out" | grep -E '	(would cancel|cancelled|look)	')"
done
contains "the summary counts what it would cancel" "would cancel 7 run(s)" "$out"

# A default branch that is not called main is as safe as main.
fresh; echo trunk > "$D/default"
run 220 pull_request trunk 01d1 | jq -s . > "$D/runs.json"
pull 1 open trunk cafe | jq -s . > "$D/pulls.json"
lacks "a run on the default branch is not selected" "would cancel	" "$(reap)"

# A queue on another branch is asked by its own name.
fresh; run 120 merge_group "$(group release/2.x 7 ba5e)" dead | jq -s . > "$D/runs.json"
contains "a queue branch holding a slash is read" "would cancel	https://example.invalid/runs/120" "$(reap)"
contains "that queue is the one asked about" "QUEUE antimatter-studios/rust-fs-btrfs release/2.x" "$(cat "$AM_STUB/requests")"

# ------------------------------------------------- 2. reads that fail
two() { # one of each kind that would go
    fresh
    { run 101 merge_group "$(group main 7 ba5e1)" dead1; run 201 pull_request feat/moved 01d1; } | jq -s . > "$D/runs.json"
    pull 1 open feat/moved cafe2 | jq -s . > "$D/pulls.json"
}
unread() { # unread <what> <request that fails> <run kept> <run still listed, or ->
    two; echo "$2" > "$AM_STUB/fail"
    out="$(reap)"; rc=$?
    same "$1 changes the exit status" 4 "$rc"
    contains "$1 keeps the run and says so" "keep	https://example.invalid/runs/$3" "$out"
    contains "$1 is given as the reason" "could not be read" "$(row "$3")"
    if [ "$4" != - ]; then contains "$1 leaves the other kind listed" "would cancel	https://example.invalid/runs/$4" "$out"; fi
    out="$(reap --apply)"; rc=$?
    same "$1 changes the exit status with --apply" 4 "$rc"
    lacks "$1 cancels nothing it was about" "$3" "$(cat "$AM_STUB/cancels")"
}
unread "an unread queue" "QUEUE " 101 201
unread "an unread list of open pull requests" "pulls?state=open" 201 101
unread "an unread pull request" "head=antimatter-studios:feat/moved" 201 101

two; echo null > "$D/queue.json"
out="$(reap)"; rc=$?
same "a branch with no queue is not an empty queue" 4 "$rc"
contains "its run is kept" "keep	https://example.invalid/runs/101" "$out"
two; for i in $(seq 1 101); do entry "$((i + 100))" "aa$i"; done | jq -s . > "$D/queue.json"
contains "a queue longer than one page is not half read" "keep	https://example.invalid/runs/101" "$(reap)"

two; echo "actions/runs?status=in_progress" > "$AM_STUB/fail"
out="$(reap)"; rc=$?
same "an unread repository changes the exit status" 4 "$rc"
contains "the unread repository is named" "FETCH FAILED  rust-fs-btrfs" "$out"
lacks "half a list is not judged" "would cancel	" "$out"
rm "$AM_STUB/fail"
contains "a failed answer was not kept" "runs/101" "$(reap)"

two; echo "actions/runs?" > "$AM_STUB/fail"; touch "$AM_STUB/limited"
out="$(reap)"; rc=$?
same "a rate limit stops the run" 5 "$rc"
contains "a rate limit is named" "rate limiting" "$out"

# Every repository of the family is asked, and one failure hides no other.
two; echo "rust-fs-xfs/actions" > "$AM_STUB/fail"
out="$("$BIN" 2>&1)"; rc=$?
same "one unread repository of many changes the exit status" 4 "$rc"
contains "the one unread is named" "FETCH FAILED  rust-fs-xfs" "$out"
contains "the others are still listed" "would cancel	https://example.invalid/runs/101" "$out"
# shellcheck source=../constellation-repositories.sh
. "$REPO/scripts/constellation-repositories.sh"
same "every constellation repository is asked" "${#CONSTELLATION_REPOSITORIES[@]}" \
    "$(grep -o 'repos/[^/]*/[^/]*/actions/runs?status=queued' "$AM_STUB/requests" | sort -u | wc -l | tr -d ' ')"

# ------------------------------------------------- 3. the cache
two; reap >/dev/null; : > "$AM_STUB/requests"
contains "a kept answer still lists" "would cancel	https://example.invalid/runs/101" "$(reap)"
same "a kept answer asks GitHub nothing" "" "$(cat "$AM_STUB/requests")"
reap --no-cache >/dev/null
contains "--no-cache asks again" "actions/runs?status=queued" "$(cat "$AM_STUB/requests")"
: > "$AM_STUB/requests"; echo '[]' > "$D/runs.json"
out="$(reap --apply)"
contains "--apply never lists from a kept answer" "actions/runs?status=queued" "$(cat "$AM_STUB/requests")"
same "--apply cancels nothing a kept answer named" "" "$(cat "$AM_STUB/cancels")"

# ------------------------------------------------- 4. applied
two; touch "$AM_STUB/ends"
out="$(reap --apply)"; rc=$?
same "applying exits 0" 0 "$rc"
same "each run is cancelled once, and not by force" "rust-fs-btrfs 101/cancel rust-fs-btrfs 201/cancel" "$(sort "$AM_STUB/cancels" | xargs)"
contains "what it did is reported" "cancelled	https://example.invalid/runs/101" "$out"
before="$(awk '/POST .*101\/cancel/ { exit } { print }' "$AM_STUB/requests" | awk '/GET .*runs\/101$/ { f = 1 } f')"
contains "the run is read again just before its cancel" "GET repos/antimatter-studios/rust-fs-btrfs/actions/runs/101" "$before"
contains "the queue is read again just before the cancel" "QUEUE antimatter-studios/rust-fs-btrfs main" "$before"
before="$(awk '/POST .*201\/cancel/ { exit } { print }' "$AM_STUB/requests" | awk '/GET .*runs\/201$/ { f = 1 } f')"
contains "the pull request is read again just before the cancel" "pulls?state=open" "$before"

only() { two; jq --argjson id "$1" 'map(select(.id == $id))' "$D/runs.json" > "$D/r" && mv "$D/r" "$D/runs.json"; }
kept() { # kept <what> <needle>
    out="$(reap --apply)"
    same "$1 is not cancelled" "" "$(cat "$AM_STUB/cancels")"
    contains "$1 is kept with the reason" "$2" "$out"
}
only 101; entry 7 dead1 | jq -s . > "$D/queue.json.later"
kept "a run whose entry came back" "changed while this ran"
only 201; pull 1 open feat/moved 01d1 | jq -s . > "$D/pulls.json.later"
kept "a run whose commit is the head again" "changed while this ran"
only 201; pull 1 open feat/moved cafe2 "red: it fails" | jq -s . > "$D/pulls.json.later"
kept "a run whose pull request was just titled red:" "red:"
only 101; jq 'map(.status = "completed")' "$D/runs.json" > "$D/runs.json.later"
kept "a run that finished" "finished while this ran"
only 101; echo "actions/runs/101" > "$AM_STUB/fail"
kept "a run that cannot be read again" "could not be read"
reap --apply >/dev/null; same "a failed second read changes the exit status" 4 "$?"

# if: always() keeps a cancelled run open; force-cancel ends it.
only 101
out="$(reap --apply)"
same "a run the cancel left open is force-cancelled" "rust-fs-btrfs 101/cancel rust-fs-btrfs 101/force-cancel" "$(xargs < "$AM_STUB/cancels")"
contains "the force is reported" "force-cancelled	https://example.invalid/runs/101" "$out"
only 101; entry 7 dead1 | jq -s . > "$D/queue.json.after"
out="$(reap --apply)"
same "the facts are read again before the force" "rust-fs-btrfs 101/cancel" "$(xargs < "$AM_STUB/cancels")"

only 101; touch "$AM_STUB/refuse"
out="$(reap --apply)"; rc=$?
same "a refused cancel changes the exit status" 1 "$rc"
contains "a refused cancel is reported" "the cancel was refused" "$out"
contains "a refused cancel is not counted" "cancelled 0 run(s)" "$out"

# ------------------------------------------------- 5. the command line
fresh
contains "nothing to cancel is said, not implied" "would cancel 0 run(s)" "$(reap)"
"$BIN" --repo not-in-the-family >/dev/null 2>&1; same "a repository outside the family is refused" 2 "$?"
"$BIN" --aply >/dev/null 2>&1; same "an unknown argument is refused" 2 "$?"
AM_GITHUB_CACHE_TTL=soon "$BIN" >/dev/null 2>&1; same "a TTL that is not seconds is refused" 2 "$?"
AM_RUN_REAP_SETTLE_SECS=soon "$BIN" >/dev/null 2>&1; same "a wait that is not seconds is refused" 2 "$?"
chores="$(cat "$REPO/chores.yml")"
contains "chore run:reap runs it" "  run:reap:" "$chores"
contains "the task passes its arguments on" "scripts/am-run-reap {{.CLI_ARGS}}" "$chores"

if [ "$fails" -gt 0 ]; then
    echo "am-run-reap: $fails check(s) failed" >&2
    exit 1
fi
echo "ok — $held checks held"
echo "am-run-reap: all checks passed"
