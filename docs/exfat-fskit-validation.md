# Read-only exFAT FSKit validation

The acceptance run for [#618](https://github.com/antimatter-studios/diskjockey/issues/618)
requires a signed DiskJockey build containing a registered and enabled exFAT
module and a `rust-bundles/dj-exfat-bundle` lockfile that resolves the released
`rust-fs-exfat` strict reader. Record the checkout, resolved driver version,
signed extension bundle identifier, `FSShortName` and macOS version. Keep
Apple's exFAT driver enabled for the ownership check.

## Independent fixture and oracle

On Linux with kernel exFAT support, exfatprogs and `shasum`, work in a new
directory on a disposable test host. Format a raw image, populate it with the
Linux kernel driver, then unmount it. Each command must succeed before the next.

```sh
mkdir -p fixture-mount
truncate -s 64M exfat.img
mkfs.exfat -n DJEXFAT exfat.img
sudo mount -t exfat -o "loop,uid=$(id -u),gid=$(id -g)" exfat.img fixture-mount
mkdir 'fixture-mount/Nested Files'
printf 'exFAT FSKit fixture\n' > fixture-mount/Readme.txt
printf 'Nested file contents\n' > 'fixture-mount/Nested Files/Payload.bin'
sudo umount fixture-mount
sudo fsck.exfat -n exfat.img > oracle-fsck.log 2>&1
sudo mount -t exfat -o loop,ro exfat.img fixture-mount
```

Use the following Bash commands with `volume` set to the absolute path of
`fixture-mount` and `evidence` set to an absolute directory outside the mounted
volume. On macOS, run the same commands with the FSKit mountpoint and a separate
evidence directory. The fixture names above contain no newlines.

```bash
(
  set -e -o pipefail
  cd "$volume"
  LC_ALL=C find . -print | LC_ALL=C sort > "$evidence/tree.txt"
  LC_ALL=C find . -type f -print | LC_ALL=C sort > "$evidence/files.txt"
  while IFS= read -r file; do
    shasum -a 256 "$file"
  done < "$evidence/files.txt" > "$evidence/sha256.txt"
)
```

Unmount the Linux fixture. Retain the successful `fsck.exfat -n` transcript,
kernel version, `mkfs.exfat` version, manifests, and `shasum -a 256 exfat.img`.
Copy the frozen image and the oracle records to the Mac.

## Native mount and write refusal

Use a logged-in macOS 26 session. Record `pluginkit -mAvvv -i "$bundle_id"`
for the signed, enabled extension. Start a live log stream for DiskJockey FSKit
and `fskitd` before attaching the image. Keep the module's own log for the probe
and load of the same BSD device recorded by `hdiutil`.

Attach a writable disposable copy with `hdiutil attach -nomount -imagekey
diskimage-class=CRawDiskImage /absolute/path/to/exfat-working.img`. Record the
device and make sure it has no existing mount. Use a fresh mountpoint and the
module's declared short name in `sudo /sbin/mount -F -t "$short_name"
"$device" "$volume"`. Capture mount exit status and the mount table. The
module log must identify DiskJockey as the extension that loaded that device.

Run the manifest commands on the mount and compare `tree.txt`, `files.txt`,
and `sha256.txt` with the Linux records. With the working image attached
writable and no read-only option on the mount command, use Python 3 to attempt
an exclusive file create as root. The command succeeds only with `EROFS` or
`ENOTSUP`. Keep the output and record the exit status.

```sh
sudo python3 - "$volume/write-probe.txt" > "$evidence/write-probe.log" 2>&1 <<'PY'
import errno
import os
import sys

try:
    descriptor = os.open(sys.argv[1], os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
except OSError as error:
    print(f"create {error.filename}: errno={error.errno} {error.strerror}")
    sys.exit(0 if error.errno in {errno.EROFS, errno.ENOTSUP} else 1)
else:
    os.close(descriptor)
    print(f"unexpected file creation: {sys.argv[1]}")
    sys.exit(1)
PY
```

Unmount and detach the image, then use `cmp` to compare the working copy with
the frozen original and keep the result.

Attach the host, registry, mount and extension logs, the oracle and comparison
records, the refused write and the bundle lockfile to #618. The Linux oracle
establishes the expected tree. The signed macOS run establishes which module
mounted the image and whether it refused writes.
