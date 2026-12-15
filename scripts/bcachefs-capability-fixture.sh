#!/usr/bin/env bash
# Build a capability seed with the reference formatter and verify it through
# bcachefs-tools' userspace checker and a read-only mount.
set -euo pipefail

die() { echo "bcachefs-capability-fixture: $*" >&2; exit 1; }
if [ "$#" -lt 2 ] || [ "$#" -gt 3 ] || [ "$1" != --dest ] \
    || { [ "$#" = 3 ] && [ "$3" != --kernel ]; }; then
    echo 'usage: scripts/bcachefs-capability-fixture.sh --dest NEW_DIR [--kernel]' >&2
    exit 2
fi
kernel="${3-}"
if [ "$kernel" = --kernel ]; then
    command -v bcachefs >/dev/null || die 'missing bcachefs; install bcachefs-tools'
    for tool in mount umount findmnt; do
        command -v "$tool" >/dev/null || die "missing $tool; install util-linux"
    done
    grep -qw bcachefs /proc/filesystems \
        || die 'missing bcachefs kernel support; boot a disposable Linux guest with a compatible bcachefs module and load it with modprobe bcachefs'
    unmount=(umount -i)
    mount_description='read-only kernel mount'
else
    command -v bcachefs >/dev/null || die 'missing bcachefs; install FUSE-enabled bcachefs-tools'
    command -v fusermount3 >/dev/null || die 'missing fusermount3; install fuse3'
    unmount=(fusermount3 -u)
    mount_description='read-only FUSE mount'
fi
command -v mountpoint >/dev/null || die 'missing mountpoint; install util-linux'
command -v setfacl >/dev/null || die 'missing setfacl; install acl'
for tool in setfattr getfattr; do
    command -v "$tool" >/dev/null || die "missing $tool; install attr"
done
if [ -z "$kernel" ]; then
    [ -c /dev/fuse ] || die 'missing /dev/fuse; enable FUSE on the Linux fixture runner'
fi

dest="$2"
if [ -e "$dest" ] || [ -L "$dest" ]; then
    die "$dest already exists; use a new directory"
fi
parent="$(dirname -- "$dest")"
mkdir -p -- "$parent"
parent="$(cd -- "$parent" && pwd)"
work="$(mktemp -d -- "$parent/.bcachefs-capability.XXXXXX")"
mnt="$work/mount"
cleanup() {
    if mountpoint -q "$mnt" && ! "${unmount[@]}" "$mnt"; then
        echo "bcachefs-capability-fixture: unmount failed; retained $work" >&2
        return 1
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT

tree="$work/tree"
out="$work/seed"
mkdir -p "$tree/dir" "$tree/empty" "$out" "$mnt"
for ((i = 0; i < 1024; i++)); do printf 'data%04d' "$i"; done > "$tree/data.bin"
for ((i = 0; i < 512; i++)); do printf 'pay%05d' "$i"; done > "$out/payload.bin"
printf 'nonempty directory child\n' > "$tree/dir/file.txt"
printf 'hard link target\n' > "$tree/link-target.txt"
printf 'move source\n' > "$tree/mv-src.txt"
printf 'replace destination\n' > "$tree/replace-dst.txt"
ln "$tree/link-target.txt" "$tree/hardlink.txt"
ln -s data.bin "$tree/symlink"
# Do not import ACLs inherited from the directory holding the fixture build.
setfacl -R -b -k "$tree"
setfattr -n user.capability -v seed "$tree/data.bin"

image="$out/bcachefs.img"
truncate -s 256M "$image"
bcachefs format -q --source="$tree" "$image" > "$work/format.log" 2>&1 || {
    cat "$work/format.log" >&2
    die 'reference format failed'
}
bcachefs fsck -f -n -K "$image" > "$work/fsck.log" 2>&1 || {
    cat "$work/fsck.log" >&2
    die 'reference userspace fsck found an error'
}
if [ "$kernel" = --kernel ]; then
    # Force the kernel filesystem, bypassing any mount.bcachefs helper.
    mount -i -t bcachefs -o loop,ro "$image" "$mnt" \
        || die 'read-only kernel mount failed; run as root in a disposable Linux guest with matching bcachefs kernel and tools'
    findmnt -rn --mountpoint "$mnt" -t bcachefs -O ro >/dev/null \
        || die 'expected a read-only bcachefs kernel mount'
else
    bcachefs fusemount -o ro "$image" "$mnt" || die 'reference read-only FUSE mount failed'
fi
mountpoint -q "$mnt" || die "$mount_description did not appear"
for path in data.bin dir/file.txt link-target.txt hardlink.txt mv-src.txt replace-dst.txt; do
    cmp -s "$tree/$path" "$mnt/$path" || die "reference mount reads /$path with the wrong bytes"
done
contents="$(ls -A "$mnt/empty")" || die '/empty cannot be listed'
[ -d "$mnt/empty" ] || die '/empty is not a directory'
[ -z "$contents" ] || die '/empty has entries'
[ "$(readlink "$mnt/symlink")" = data.bin ] || die '/symlink does not point to data.bin'
[ "$(getfattr --only-values -n user.capability --absolute-names "$mnt/data.bin")" = seed ] \
    || die '/data.bin does not have user.capability = seed'
[ "$(stat -c '%i %h' "$mnt/link-target.txt")" = "$(stat -c '%i' "$mnt/hardlink.txt") 2" ] \
    || die '/hardlink.txt does not share the inode with /link-target.txt'
[ "$(wc -c < "$out/payload.bin")" -eq 4096 ] || die 'payload.bin is not 4096 bytes'
"${unmount[@]}" "$mnt" || die "$mount_description could not be unmounted"

mv -nT -- "$out" "$dest"
[ ! -d "$out" ] || die "$dest appeared during the build; use a new directory"
echo "bcachefs-capability-fixture: seed verified by bcachefs fsck and $mount_description in $dest"
