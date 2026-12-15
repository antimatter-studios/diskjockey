#!/usr/bin/env bash
# Runs inside the Debian guest. Use the reference version that built the
# kernel-verified seed recorded in docs/constellation/cli-capability-checker.md.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

modprobe bcachefs || {
    echo 'bcachefs capability fixture: boot the Debian 13 guest with a bcachefs kernel module' >&2
    exit 1
}
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
package=bcachefs-tools_1.39.7_amd64.deb
apt-get update -qq
apt-get install -y -qq --no-install-recommends ca-certificates curl acl attr
curl -fsSL --retry 3 -o "$work/$package" \
    "https://apt.bcachefs.org/trixie/pool/main/b/bcachefs-tools/$package"
(cd "$work" && sha256sum -c <<< "0672c888755d1ee1a6665fc6d2874516db3cb94375faf75cc2cf086732d01894  $package")
apt-get install -y -qq --no-install-recommends "$work/$package"
uname -r
bcachefs version
