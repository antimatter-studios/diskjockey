#!/usr/bin/env bash
# Verdict for the five jobs named by ci-ok.needs in ci.yml.
set -uo pipefail

# The third argument is run-pipeline's `run` output (#632). Not true means
# the pipeline did not run -- a draft without the label `run-pipeline:true` --
# and that is a failure naming why, never a skip: a skipped required check
# reads as passing. The second argument is the changes job's `code` output.
# Only when it is `false`, a change to documentation alone, is a skipped job
# expected rather than red: the library tests and the Xcode job are skipped
# then.
if [ "$#" -lt 1 ] || [ "$#" -gt 3 ]; then
    echo 'ci-ok: expected joined needs results, the code output and the run-pipeline output' >&2
    exit 1
fi
code="${2:-}"
run="${3:-}"
if [ "$run" != true ]; then
    echo 'ci-ok: the pipeline did not run (a draft without the run-pipeline:true label); add the label to run it, or mark the pull request ready for review' >&2
    exit 1
fi

results=()
read -r -a results <<< "$1"
if [ "${#results[@]}" -ne 5 ]; then
    echo "ci-ok: expected five needed jobs, received ${#results[@]} result(s)" >&2
    exit 1
fi

for result in "${results[@]}"; do
    if [ "$result" = skipped ] && [ "$code" = false ]; then
        continue
    fi
    if [ "$result" != success ]; then
        echo "ci-ok: a needed job reported $result instead of success" >&2
        exit 1
    fi
done
echo 'ci-ok: all five needed jobs succeeded, or were skipped for documentation alone'
