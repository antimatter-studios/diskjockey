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
    function applicable(fs, verb) {
        if (verb == "streams") return fs == "ntfs"
        if (fs == "erofs")
            return verb == "stat" || verb == "ls --recursive" || verb == "xattr"
        return 1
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
        if ($0 != header) reject("matrix header must list all 12 capability columns in order")
        next
    }
    {
        fs = $1
        if (!(fs in required)) {
            reject("unexpected filesystem: " fs)
            next
        }
        if (++seen[fs] != 1) reject("duplicate filesystem: " fs)
        if (NF != columns) reject(fs ": expected 12 matrix cells")
        for (i = 2; i <= columns; i++) {
            if (!applicable(fs, verb[i])) {
                if ($i != "-")
                    reject(fs " / " verb[i] ": must be -; the format does not support this capability")
                continue
            }
            cells++
            if ($i != "0@" release[fs] && $i != "1@" release[fs] && $i != "2@" release[fs] && $i != "3@" release[fs])
                reject(fs " / " verb[i] ": expected 0@, 1@, 2@ or 3@ followed by the pinned release")
        }
    }
    END {
        for (i = 1; i <= driver_count; i++) {
            fs = driver[i]
            if (!(fs in release)) reject("missing release pin for " fs)
            if (!(fs in seen)) reject("missing filesystem row: " fs)
        }
        if (cells != 70) reject("matrix must cover 70 applicable capability cells, found " cells)
        exit failed
    }
' "$pins" "$matrix"; then
    ok 'all 70 applicable capability cells name a measured 0, 1, 2 or 3 result and its exact pinned release'
else
    fail 'published capability measurements are incomplete or invalid'
fi

if [ "$fails" -eq 0 ]; then
    printf '%s: all checks passed\n' "$(basename "$0" .sh)"
fi
exit $(( fails > 0 ))
