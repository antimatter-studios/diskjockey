#!/usr/bin/env bash
# The published table must account for every driver and verb at the pinned release.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
matrix="$ROOT/docs/constellation/cli-capability-matrix.tsv"
pins="$ROOT/SIBLING_PINS.txt"
fails=0
ok() { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

if [ ! -f "$matrix" ]; then
    fail 'missing docs/constellation/cli-capability-matrix.tsv; measure the pinned releases with independent fixtures (#617)'
elif awk -F '\t' -v pins="$pins" '
    function reject(message) {
        print message
        failed = 1
    }
    BEGIN {
        drivers = "ext4 ntfs xfs btrfs bcachefs erofs squashfs"
        driver_count = split(drivers, driver, " ")
        for (i = 1; i <= driver_count; i++) required[driver[i]] = 1

        header = "filesystem\tstat\tls --recursive\trm\trmdir\tmv\tln\tln -s\tmkdir --parents\ttruncate\twrite --at\txattr\tstreams"
        columns = split(header, verb, "\t")
    }
    FILENAME == pins {
        split($0, pin, /[[:space:]]+/)
        fs = substr(pin[1], length("rust-fs-") + 1)
        if (pin[1] == "rust-fs-" fs && (fs in required)) {
            if (++pin_count[fs] != 1 || pin[2] !~ /^v[0-9]+\.[0-9]+\.[0-9]+$/ || 3 in pin)
                reject("invalid or duplicate pin for " fs)
            release[fs] = pin[2]
        }
        next
    }
    FNR == 1 {
        if ($0 != header) reject("matrix header must list all 12 capability verbs in order")
        next
    }
    {
        fs = $1
        if (!(fs in required)) {
            reject("unexpected filesystem: " fs)
            next
        }
        if (++seen[fs] != 1) reject("duplicate filesystem: " fs)
        if (NF != columns) reject(fs ": expected 12 capability cells")
        for (i = 2; i <= columns; i++) {
            if ($i != "0@" release[fs] && $i != "3@" release[fs])
                reject(fs " / " verb[i] ": expected 0@ or 3@ followed by the pinned release")
        }
    }
    END {
        for (i = 1; i <= driver_count; i++) {
            fs = driver[i]
            if (!(fs in release)) reject("missing release pin for " fs)
            if (!(fs in seen)) reject("missing filesystem row: " fs)
        }
        exit failed
    }
' "$pins" "$matrix"; then
    ok 'all 84 capability cells name a 0 or 3 result and its exact pinned release'
else
    fail 'published capability measurements are incomplete or invalid'
fi

if [ "$fails" -eq 0 ]; then
    printf '%s: all checks passed\n' "${0##*/}"
fi
exit $(( fails > 0 ))
