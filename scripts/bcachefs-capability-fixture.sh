#!/usr/bin/env bash
# Build a capability seed with the reference formatter and verify it through
# bcachefs-tools' userspace checker and read-only FUSE mount.
set -euo pipefail

die() { echo "bcachefs-capability-fixture: $*" >&2; exit 1; }
if [ "$#" != 2 ] || [ "$1" != --dest ]; then
    echo 'usage: scripts/bcachefs-capability-fixture.sh --dest NEW_DIR' >&2
    exit 2
fi
command -v bcachefs >/dev/null || die 'missing bcachefs; install FUSE-enabled bcachefs-tools'
command -v fusermount3 >/dev/null || die 'missing fusermount3; install fuse3'
command -v mountpoint >/dev/null || die 'missing mountpoint; install util-linux'
command -v setfacl >/dev/null || die 'missing setfacl; install acl'
for tool in setfattr getfattr; do
    command -v "$tool" >/dev/null || die "missing $tool; install attr"
done
[ -c /dev/fuse ] || die 'missing /dev/fuse; enable FUSE on the Linux fixture runner'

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
    if mountpoint -q "$mnt" && ! fusermount3 -u "$mnt"; then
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
bcachefs fusemount -o ro "$image" "$mnt" || die 'reference read-only FUSE mount failed'
mountpoint -q "$mnt" || die 'reference FUSE mount did not appear'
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
fusermount3 -u "$mnt" || die 'reference FUSE unmount failed'

mv -nT -- "$out" "$dest"
[ ! -d "$out" ] || die "$dest appeared during the build; use a new directory"
echo "bcachefs-capability-fixture: seed verified by bcachefs fsck and read-only FUSE in $dest"
