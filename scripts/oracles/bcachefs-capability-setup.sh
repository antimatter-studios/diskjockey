#!/usr/bin/env bash
# Runs inside the Debian guest. Resolves the newest published bcachefs-tools
# release at runtime from the apt.bcachefs.org Packages index, verifies its
# published SHA-256 and records the version it installed.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

modprobe bcachefs || {
    echo 'bcachefs capability fixture: boot the Debian 13 guest with a bcachefs kernel module' >&2
    exit 1
}
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
apt-get update -qq
apt-get install -y -qq --no-install-recommends ca-certificates curl acl attr
index="https://apt.bcachefs.org/trixie/dists/bcachefs-tools-release/main/binary-amd64/Packages"
curl -fsSL --retry 3 -o "$work/Packages" "$index"
# Newest release in the trixie release suite; no version is pinned here.
field() {
    awk -v want="$1" -v pkg="$2" '
        BEGIN { RS=""; FS="\n" }
        {
            name=""; version=""; filename=""; sha=""
            for (i=1; i<=NF; i++) {
                if ($i ~ /^Package: /) name=substr($i, 10)
                else if ($i ~ /^Version: /) version=substr($i, 10)
                else if ($i ~ /^Filename: /) filename=substr($i, 11)
                else if ($i ~ /^SHA256: /) sha=substr($i, 9)
            }
            if (name == pkg && filename != "")
                printf "%s\t%s\t%s\n", version, filename, sha
        }' "$work/Packages"
}
newest() {
    field "$1" "$2" | sort -t $'\t' -k1,1V | tail -n 1
}
tools_line="$(newest bcachefs-tools bcachefs-tools)"
keyring_line="$(newest bcachefs-archive-keyring bcachefs-archive-keyring)"
[ -n "$tools_line" ] || { echo 'bcachefs capability fixture: bcachefs-tools is absent from the apt.bcachefs.org index' >&2; exit 1; }
[ -n "$keyring_line" ] || { echo 'bcachefs capability fixture: bcachefs-archive-keyring is absent from the apt.bcachefs.org index' >&2; exit 1; }
IFS=$'\t' read -r tools_version tools_path tools_sha <<< "$tools_line"
IFS=$'\t' read -r keyring_version keyring_path keyring_sha <<< "$keyring_line"
for pair in "$keyring_path $keyring_sha" "$tools_path $tools_sha"; do
    set -- $pair
    curl -fsSL --retry 3 -o "$work/$(basename "$1")" "https://apt.bcachefs.org/trixie/$1"
    (cd "$work" && sha256sum -c <<< "$2  $(basename "$1")")
done
echo "resolved bcachefs-tools $tools_version sha256 $tools_sha from $index"
apt-get install -y -qq --no-install-recommends \
    "$work/$(basename "$keyring_path")" "$work/$(basename "$tools_path")"
uname -r
bcachefs version
