#!/usr/bin/env bash
#
# install-chore.sh — install the pinned chore from a verified tarball, or from
# the copy an earlier run verified and kept (diskjockey#669).
#
# Every release asset is served by one host. When it answered HTTP 504 for
# minutes, jobs failed before testing anything, and no retry outlasts that.
# ci.yml and release.yml therefore keep the verified tarball in actions/cache,
# beside the checksums.txt it matched, and install that in an outage.
#
# The workflows download the files themselves, because check-chore-pin.sh
# reads the pin and the retries there. This decides what the answer means:
#
#   install-chore.sh downloaded <version> <curl status>
#       after the download: verify it, or say that the host is down. Writes
#       `key` and `downloaded` to $GITHUB_OUTPUT.
#   install-chore.sh install <version> <directory>
#       after the cache was asked: install the download, or else the kept copy.
#       Writes `fresh=true` when the copy laid out for the cache is new.
#
# Only an outage is answered with the kept copy. A tarball that does not match
# its checksum, and a release that does not have the file, fail the job.
#
# The key names the version, so a copy of any other version is never found.
# The kept checksum proves the copy is undamaged; it sits beside the tarball,
# so it does not defend against somebody who can write this repository's cache.
set -euo pipefail

usage="usage: install-chore.sh downloaded <version> <curl status> | install <version> <directory>"
mode="${1:?$usage}"
version="${2:?$usage}"
tarball="chore-${version}-darwin-arm64.tar.gz"
# Where the workflows' download step writes: both files, and the HTTP status
# of each request in `status`.
download="${RUNNER_TEMP:?}/chore-download"
# The `path:` of the workflows' cache steps, which find an entry by it.
kept="${GITHUB_WORKSPACE:?}/.chore-kept"

# macOS has no sha256sum; `shasum -a 256` reads the same format.
if command -v sha256sum >/dev/null 2>&1; then
    sum_check() { sha256sum -c -; }
else
    sum_check() { shasum -a 256 -c -; }
fi

# verified <directory>: its tarball matches the one line of its checksums.txt
# that names it.
verified() {
    local line
    line="$(awk -v want="$tarball" '$2 == want' "$1/checksums.txt")" || return 1
    if [ "$(printf '%s' "$line" | grep -c .)" != 1 ]; then
        echo "checksums.txt does not name $tarball exactly once" >&2
        return 1
    fi
    (cd "$1" && printf '%s\n' "$line" | sum_check)
}

case "$mode" in
downloaded)
    curl_status="${3:?$usage}"
    echo "key=chore-v1-darwin-arm64-${version}" >> "$GITHUB_OUTPUT"
    if [ "$curl_status" = 0 ]; then
        verified "$download" || {
            echo "::error::the downloaded $tarball does not match its release's checksums.txt" >&2
            exit 1
        }
        echo "downloaded=true" >> "$GITHUB_OUTPUT"
        exit 0
    fi
    http="$(tail -n 1 "$download/status")"
    case "$http" in
        404 | 410)
            echo "::error::chore $version has no $tarball or no checksums.txt (HTTP $http)" >&2
            exit 1
            ;;
    esac
    echo "chore $version could not be downloaded (curl exit $curl_status, HTTP ${http:-none})" >&2
    echo "downloaded=false" >> "$GITHUB_OUTPUT"
    ;;
install)
    dest="${3:?$usage}"
    if [ "${CHORE_DOWNLOADED:?}" = true ]; then
        rm -rf "$kept"
        mkdir -p "$kept"
        cp "$download/$tarball" "$download/checksums.txt" "$kept/"
    elif [ ! -d "$kept" ]; then
        echo "::error::chore $version could not be downloaded, and no verified copy of it is kept" >&2
        exit 1
    else
        echo "::warning::installing chore $version from the copy an earlier run verified and kept, because its release could not be downloaded" >&2
    fi
    # Both ways install from the copy, so what is kept is what was checked.
    verified "$kept" || {
        echo "::error::the copy of $tarball does not match the checksum kept with it" >&2
        exit 1
    }
    tar -xzf "$kept/$tarball" -C "$dest" chore
    "$dest/chore" --version
    if [ "$CHORE_DOWNLOADED" = true ]; then
        echo "fresh=true" >> "$GITHUB_OUTPUT"
    fi
    ;;
*)
    echo "$usage" >&2
    exit 2
    ;;
esac
