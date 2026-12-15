#!/usr/bin/env bash
# Exercise the host verifier's unprovisioned paths with macOS command output.
# Retained evidence from an actual host is still required by #615.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
verifier="$ROOT/scripts/driverkit-host-proof.sh"
fails=0
ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

if [ ! -f "$verifier" ]; then
    fail 'scripts/driverkit-host-proof.sh is missing'
    exit 1
fi

sandbox="$(mktemp -d)" || exit 1
trap 'rm -rf "$sandbox"' EXIT

cat > "$sandbox/uname" <<'STUB'
#!/usr/bin/env bash
printf 'Darwin\n'
STUB

cat > "$sandbox/systemextensionsctl" <<'STUB'
#!/usr/bin/env bash
[ "$#" -eq 1 ] && [ "$1" = list ] || exit 2
printf '%s\n' '1 extension(s)' \
    '--- com.apple.system_extension.driver_extension'
printf 'enabled\tactive\tteamID\tbundleID (version)\tname\t[state]\n'
case "$HOST_PROOF_STATE" in
    unapproved) printf '\t*\t' ; state='activated waiting for user' ;;
    unloaded)   printf '*\t*\t' ; state='activated enabled' ;;
    *) exit 2 ;;
esac
printf '43UMKXZ8P4\tcom.antimatterstudios.diskjockey.virtualdisk (1.0/1)\tDiskJockeyVirtualDisk\t[%s]\n' "$state"
STUB

cat > "$sandbox/ioreg" <<'STUB'
#!/usr/bin/env bash
# Neither fixture has a registered Disk Jockey service.
printf '%s\n' '+-o UnrelatedService  <class IOUserService, registered, matched, active>'
STUB

chmod +x "$sandbox/uname" "$sandbox/systemextensionsctl" "$sandbox/ioreg" || exit 1

check_refusal() {
    local state="$1" prerequisite="$2" output
    if output="$(cd "$sandbox" && PATH="$sandbox:$PATH" HOST_PROOF_STATE="$state" \
        bash "$verifier" --check-provisioning 2>&1)"; then
        fail "$state: verifier exited successfully"
    elif ! grep -Eqi "$prerequisite" <<< "$output"; then
        fail "$state: verifier did not name the missing prerequisite"
        printf '      %s\n' "$output"
    elif grep -Eqi '(^|:[[:space:]]*)(\[pass\]|pass(ed)?)([[:space:].!]|$)|all checks passed' <<< "$output"; then
        fail "$state: verifier reported a pass"
        printf '      %s\n' "$output"
    else
        ok "$state: verifier refused the run and named the missing prerequisite"
    fi
}

check_refusal unapproved 'approval|not approved'
check_refusal unloaded 'activation|not loaded|not registered'

if [ "$fails" -eq 0 ]; then
    echo 'dext-provisioning-fails-closed: all checks passed'
fi
exit "$((fails > 0))"
