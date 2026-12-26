#!/usr/bin/env bash
# The kernel fixture must fail before formatting when its prerequisites are missing.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/scripts/bcachefs-capability-fixture.sh"
fails=0
ok() { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

sandbox="$(mktemp -d)" || exit 1
trap 'rm -rf "$sandbox"' EXIT
mkdir -p "$sandbox/none" "$sandbox/bin"

run() {
    local path="$1"
    shift
    rc=0
    PATH="$path" "$BASH" "$SCRIPT" "$@" >"$sandbox/out" 2>"$sandbox/err" || rc=$?
}

run "$sandbox/none" --dest "$sandbox/no-builder" --kernel
if [ "$rc" = 1 ] && grep -q 'missing bcachefs; install .*bcachefs-tools' "$sandbox/err" \
    && [ ! -e "$sandbox/no-builder" ]; then
    ok 'kernel fixture fails before creating a seed when the formatter is missing'
else
    fail "missing formatter: exit $rc: $(cat "$sandbox/err")"
fi

for tool in bcachefs mountpoint mount umount findmnt setfacl setfattr getfattr; do
    printf '#!/bin/sh\necho called >> "%s/called"\nexit 1\n' "$sandbox" >"$sandbox/bin/$tool"
    chmod +x "$sandbox/bin/$tool"
done
# Model an available userspace toolchain on a guest with no loaded module.
cat >"$sandbox/bin/grep" <<'STUB'
#!/bin/sh
[ "$#" = 3 ] && [ "$1" = -qw ] && [ "$2" = bcachefs ] && [ "$3" = /proc/filesystems ] || exit 2
: >"${0%/*}/../kernel-checked"
exit 1
STUB
chmod +x "$sandbox/bin/grep"

run "$sandbox/bin" --dest "$sandbox/no-kernel" --kernel
if [ "$rc" = 1 ] && grep -q 'missing bcachefs kernel support;.*disposable Linux guest' "$sandbox/err" \
    && [ -f "$sandbox/kernel-checked" ] && [ ! -e "$sandbox/no-kernel" ] && [ ! -e "$sandbox/called" ]; then
    ok 'kernel fixture fails before invoking a builder or mounting when the kernel is missing'
else
    fail "missing kernel: exit $rc: $(cat "$sandbox/err")"
fi

if [ "$fails" -gt 0 ]; then
    echo "bcachefs-capability-fixture: $fails check(s) failed"
    exit 1
fi
echo 'bcachefs-capability-fixture: all checks passed'
