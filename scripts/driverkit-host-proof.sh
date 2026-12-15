#!/usr/bin/env bash
# Check the host prerequisites for collecting real DriverKit evidence.
set -euo pipefail

fail() {
    printf 'DriverKit provisioning: %s\n' "$1" >&2
    exit 1
}

if [ "$#" -ne 1 ] || [ "$1" != --check-provisioning ]; then
    printf 'Usage: %s --check-provisioning\n' "${0##*/}" >&2
    exit 2
fi

[ "$(uname -s)" = Darwin ] || fail 'a macOS host is required'

bundle_id=com.antimatterstudios.diskjockey.virtualdisk
extensions="$(systemextensionsctl list)" ||
    fail 'unable to verify system extension approval and activation with systemextensionsctl list'

# An older copy awaiting removal may appear alongside the current extension.
extension_state="$(awk -F '\t' -v bundle="$bundle_id" '
    index($4, bundle " (") == 1 {
        if ($1 == "*" && $2 == "*" && $6 == "[activated enabled]") enabled = 1
        if ($6 == "[activated waiting for user]") waiting = 1
    }
    END {
        if (enabled) print "enabled"
        else if (waiting) print "waiting"
    }
' <<< "$extensions")"

case "$extension_state" in
    enabled) ;;
    waiting) fail 'system extension approval is pending in System Settings > General > Login Items & Extensions' ;;
    *) fail "system extension activation is missing for $bundle_id; check the signed app and DriverKit provisioning profile, then request activation from Disk Jockey" ;;
esac

registry="$(ioreg -l -w0 -r -c IOUserService -d 1)" ||
    fail 'unable to verify DriverKit activation with ioreg'

# The service class and server name must occur on the same live registry entry.
if ! awk -v bundle="$bundle_id" '
    /\+-o / {
        live = /<class IOUserService,.* registered, matched, active[,>]/
        service = server = 0
    }
    live && $0 ~ /"IOUserClass" = "DJVirtualDiskService"[[:space:]]*$/ { service = 1 }
    live && index($0, "\"IOUserServerName\" = \"" bundle "\"") { server = 1 }
    live && service && server { found = 1 }
    END { exit !found }
' <<< "$registry"; then
    fail "DriverKit activation is incomplete: DJVirtualDiskService for $bundle_id is not registered and active"
fi

printf 'DriverKit provisioning check passed.\n'
