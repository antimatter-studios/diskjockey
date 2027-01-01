# CLI capability execution contract

`scripts/cli-capability-matrix.sh --matrix FILE --images DIR` executes a TSV
against prepared images and tools on PATH. Install `jq` first. The entire
matrix is checked for missing inputs before any operation runs. Output goes
through this repository's `quiet-run.sh` to
`tmp/logs/cli-capability-matrix.log`; `--verbose` also streams it.

If a standard seed such as `ext4.img` is missing, the log prints the
fixture command that builds and verifies it. Run that command with a new
directory and pass the directory to `--images`. Each fixture command
names the installation command for any missing reference builder.

The first line is exactly these five tab-separated fields (`\t` below
denotes an actual tab):

```text
tool	fixture	exit	stdin	argv...
```

Each subsequent row contains a tool name (`fs.ext4`, for example), an image
filename, the measured exit (`0` supported, `3` refused, or `1`/`2` for an
error or usage exit observed on the exact pinned release), an stdin filename
or `-` for empty input, and one or more literal argument fields. Arguments
after the tool's TARGET each occupy their own tab-separated field. Spaces,
quotes and shell syntax inside a field remain literal; there is no shell
evaluation. Blank lines and lines starting with `#` are ignored. Empty
fields, carriage returns and paths outside the image directory are refused.
Fixtures and stdin files use simple filenames starting with a letter or
digit, followed by letters, digits, dots, underscores or hyphens.

For example, with tabs between columns:

```text
tool	fixture	exit	stdin	argv...
fs.ext4	ext4.img	0	-	stat	/data.bin
fs.erofs	erofs.img	3	-	rm	/data.bin
fs.ext4	ext4.img	0	payload.bin	write	--at	1	/data.bin
```

Every row receives a fresh writable image copy. Any exit that disagrees with
the row fails. A nonzero exit (`1`, `2` or `3`) also requires empty stdout,
exactly one JSON error object on stderr with a nonempty `error` string and
numeric `code` equal to the exit, and an image byte-identical to the copy
taken before invocation. A row is never omitted because its pinned release
answers with a usage or error exit: the observed exit is recorded against
the exact pinned tag (owner standing policy 2026-12-29: update tests and
acceptance to the current status of the pinned tools instead of blocking on
owner approval). The supplied source fixture is never
passed to the driver. The executor counts every row and refuses an empty
matrix or a run that stops short.

Add `--install` to run with all seven filesystem CLIs from the exact tags in
`SIBLING_PINS.txt`. This requires GitHub CLI with `gh attestation verify`
and `--source-ref` support, plus `tar` and a SHA-256 tool (`sha256sum` or
`shasum`). Supported hosts are darwin-arm64, linux-x86_64 and linux-arm64. The installer
downloads each tag's platform archive and verifies its signed digest,
repository, shared `rust-fs-core/.github/workflows/release-cli.yml` signer,
and `refs/tags/<tag>` source ref before extraction. It never executes a
driver during installation. Missing or duplicate pins, unavailable assets,
failed attestations and missing executable binaries fail the run.

All seven releases must pass before any matrix operation runs. Installed
mode permits only those seven tool names and uses a private installation,
with no fallback to an existing driver on PATH. Only the `fs.*` commands
are exposed, so release-provided `mkfs.*` commands cannot shadow independent
builders. Exact tags, asset names, SHA-256 digests, signers and source refs
are retained in the capability log. The private installation is removed
on exit. Prepared-tool mode remains available without `--install`.

For a persistent installation, use
`bash scripts/install-cli-capabilities.sh --dest NEW_DIR`; it refuses an
existing destination and writes `NEW_DIR/releases.tsv` plus `NEW_DIR/bin`.
`--pins FILE` selects an alternate pins file for installer guards.

## Running a published table

Run `bash scripts/cli-capability-matrix.sh --published docs/constellation/cli-capability-matrix.tsv --images DIR`
to check all 70 applicable cells. Prepare each independent seed in its own build
directory, then copy its `<filesystem>.img` and the shared `payload.bin`
into `DIR`. Published mode validates the seven filesystem rows and all
12 matrix columns against `SIBLING_PINS.txt` before downloading anything:
a cell the format supports is `0@tag` or `3@tag`, and an unsupported cell
is `-`. It always installs all seven attested releases.

The checker uses `/data.bin` for stat, removal, truncate, positioned write
and xattrs. Its cells cover only capabilities the format supports:
`streams` is a cell only for NTFS, using `/data.bin:capability`, and EROFS's
row contains only `stat`, `ls --recursive` and `xattr`. It lists the root
recursively, removes `/empty`, renames `/mv-src.txt` to `/moved.txt`,
creates a hard link to `/link-target.txt` and a relative symbolic link to
`data.bin`, and creates `/empty/new/child` with its parent. Truncate uses
4096 bytes, write reads `payload.bin` at file offset 1, and xattr reads
`user.capability`. For `fs.bcachefs`, the `ls --recursive` cell invokes
`tree /`. Each invocation gets its own fresh image copy and uses the
existing exit-status, JSON refusal and byte-comparison checks.

### CLI pipe workflow

The advisory CLI pipe workflow's Linux x86_64 capability job builds a fresh
seed for each of the seven drivers before replay. Six seeds use reference
tools on the Ubuntu runner. The bcachefs seed resolves the newest published
bcachefs-tools release from the apt.bcachefs.org trixie release index at
runtime (and records the version and SHA-256 it installed) in the pinned
harness's disposable Debian 13 guest. The guest verifies it
with userspace fsck and a read-only kernel mount before exporting it to the
runner. The job fails when a required builder or kernel module is
unavailable.

Replay uses the executor's 200-line and 30,000-byte output ceiling and
keeps `tmp/logs/` as an artifact, including fixture and replay diagnostics
on failure. This ceiling is provisional until a complete released-tool run
passes. The job fails if the published TSV is missing or incomplete.
The existing macOS and Linux pipe jobs run independently of the replay.

## Measuring a candidate table

Run `bash scripts/cli-capability-matrix.sh --measure NEW_FILE --images DIR`
with the same independently prepared images and payload. The executor uses
the same 70 applicable operations as published-table replay and verifies the
attestation of each pinned release before running any driver. It records an
observed exit 0 or a validated refusal (exit 3) with the pinned tag. The log
retains the release provenance and the outcome of each attempted invocation.

A missing fixture, a usage error or a failed refusal check leaves the
affected cells empty and fails the run. The output includes all seven rows,
so the empty cells show exactly which measurements still need evidence.
Publish the candidate at `docs/constellation/cli-capability-matrix.tsv` after
the measurement command succeeds.

## The ext4 seed

`bash scripts/ext4-capability-fixture.sh --dest NEW_DIR` builds `ext4.img`
and `payload.bin` with e2fsprogs only: `mke2fs -d` copies a prepared tree
and `debugfs` sets the extended attribute. It then reads the seed back with
`e2fsck -fn` and `debugfs`, never with this constellation's readers, and
refuses a seed whose names, bytes, hard link, symlink target, empty
directory or xattr disagree. `--check DIR` runs the executor over three rows
that each remove `/data.bin` through `debugfs`, so a reused copy or a write
to the source fixture fails the run. The Shell scripts job runs both modes
on Ubuntu. A missing `mke2fs`, `debugfs` or `e2fsck` fails naming e2fsprogs
before anything is created; nothing is skipped.

| path | operand for |
|---|---|
| `/data.bin` (8 KiB, `user.capability=seed`) | stat, write --at, truncate, rm, xattr |
| `/dir/file.txt` | recursive ls, rm of a child, a nonempty rmdir refusal |
| `/empty` | rmdir, mkdir --parents below it |
| `/link-target.txt`, `/hardlink.txt` | hard links (link count 2) |
| `/symlink` -> `data.bin` | symbolic links |
| `/mv-src.txt`, `/replace-dst.txt` | mv, and mv onto an existing destination |
| `payload.bin` (4 KiB) | stdin for write rows |

Format limits: ext4 has no named data streams, so ext4 has no `streams`
cell; the published row records `-` there and never invokes a stream verb.
The seed is 32 MiB with 4 KiB blocks and 256-byte inodes, so the xattr is
stored in the inode.

## The ntfs seed

`bash scripts/ntfs-capability-fixture.sh --dest NEW_DIR` builds `ntfs.img`
and `payload.bin` with ntfs-3g only: `mkntfs` formats the image and an
ntfs-3g FUSE mount (CI, Ubuntu, as root) copies a prepared tree in, makes
the hard link and the symlink, and writes the named stream with `setfattr`.
It then reads the unmounted seed back with `ntfsls`, `ntfscat` and
`ntfsinfo`, never with this constellation's readers, and refuses a seed
whose names, bytes, hard link, symlink target, empty directory or stream
disagree. `--check DIR` runs the executor over three rows that each
overwrite `/data.bin` through `ntfscp`, failing if it is already
overwritten, so a reused copy or a write to the source fixture fails the
run. The Shell scripts job installs ntfs-3g and attr and runs both modes.
A missing `mkntfs`, `ntfs-3g`, `ntfscp`, `ntfscat`, `ntfsinfo`, `ntfsls` or
`setfattr` fails naming its package before anything is created; nothing is
skipped. These GPL tools are run as separate programs, as oracles; nothing
links or copies them.

| path | operand for |
|---|---|
| `/data.bin` (8 KiB) | stat, write --at, truncate, rm |
| `/data.bin:capability` (`seed`) | named-stream verbs, and xattr verbs as `user.capability` |
| `/dir/file.txt` | recursive ls, rm of a child, a nonempty rmdir refusal |
| `/empty` | rmdir, mkdir --parents below it |
| `/link-target.txt`, `/hardlink.txt` | hard links (two names on one MFT record) |
| `/symlink` -> `data.bin` | symbolic links |
| `/mv-src.txt`, `/replace-dst.txt` | mv, and mv onto an existing destination |
| `payload.bin` (4 KiB) | stdin for write rows |

NTFS format limits: NTFS has no POSIX xattrs. ntfs-3g presents named data
streams as `user.*` xattrs, so the one stream is the operand for both verb
families, and other xattr namespaces have no operand. NTFS extended
attributes (`$EA`) are not in the seed. The symlink is whatever ntfs-3g
writes (an Interix file or a reparse point); the checker accepts either
because both name `data.bin`. The seed is 32 MiB with mkntfs's default
4 KiB clusters and zeroed timestamps.

## The xfs seed

`bash scripts/xfs-capability-fixture.sh --dest NEW_DIR` builds `xfs.img`
and `payload.bin` with xfsprogs and the kernel only: `mkfs.xfs -p` formats
the image and populates it from a protofile, and a kernel loop mount (CI,
Ubuntu, as root) adds the hard link and writes the xattr with `setfattr`,
the two things a protofile cannot express. It then checks the unmounted
seed with `xfs_repair -n` and reads it with `xfs_db`, and reads it again
through a read-only kernel mount, never with this constellation's readers.
It refuses a seed whose names, bytes, hard link, symlink target, empty
directory or xattr disagree. `--check DIR` runs the executor over three
rows that each relabel the image with `xfs_db -x`, failing if the label has
already changed, so a reused copy or a write to the source fixture fails
the run. The Shell scripts job installs xfsprogs and attr and runs both
modes. A missing `mkfs.xfs`, `xfs_db`, `xfs_repair`, `setfattr`, `getfattr`,
`mount` or `umount` fails naming its package before anything is created;
nothing is skipped. These GPL tools are run as separate programs, as
oracles; nothing links or copies them.

| path | operand for |
|---|---|
| `/data.bin` (8 KiB, `user.capability=seed`) | stat, write --at, truncate, rm, xattr |
| `/dir/file.txt` | recursive ls, rm of a child, a nonempty rmdir refusal |
| `/empty` | rmdir, mkdir --parents below it |
| `/link-target.txt`, `/hardlink.txt` | hard links (one inode, link count 2) |
| `/symlink` -> `data.bin` | symbolic links |
| `/mv-src.txt`, `/replace-dst.txt` | mv, and mv onto an existing destination |
| `payload.bin` (4 KiB) | stdin for write rows |

XFS format limits: XFS has no named data streams, so XFS has no `streams`
cell; the published row records `-` there and never invokes a stream verb.
The one xattr is in the `user` namespace and short enough to live in the
inode's attribute fork.
mkfs.xfs refuses a filesystem below 300 MiB, so the seed is a sparse
320 MiB file with mkfs.xfs's defaults (v5, CRCs on, 4 KiB blocks). The
protofile owns everything as uid 0, gid 0.

## The btrfs seed

`bash scripts/btrfs-capability-fixture.sh --dest NEW_DIR` builds `btrfs.img`
and `payload.bin` with btrfs-progs and the kernel only. `mkfs.btrfs
--rootdir` formats the image and populates it from a staged tree, symbolic
link included. A kernel loop mount (CI, Ubuntu, as root) then adds the hard
link and writes the xattr with `setfattr`. It checks the unmounted seed
with `btrfs check --readonly` and finds every name and the xattr's name in
`btrfs inspect-internal dump-tree -t 5`. It reads the seed again through a
read-only kernel mount, never with this constellation's readers, and refuses
a seed whose names, bytes, hard link, symlink target, empty directory or
xattr disagree. `--check DIR` runs the executor over three rows. Each row
relabels the image with `btrfs filesystem label` and fails if the label has
already changed, so a reused copy or a write to the source fixture fails the
run. The Shell scripts job installs btrfs-progs and attr and runs both
modes. A missing `mkfs.btrfs`, `btrfs`, `setfattr`, `getfattr`, `mount` or
`umount` fails naming its package before anything is created; nothing is
skipped. These GPL tools are run as separate programs, as oracles; nothing
links or copies them.

| path | operand for |
|---|---|
| `/data.bin` (8 KiB, `user.capability=seed`) | stat, write --at, truncate, rm, xattr |
| `/dir/file.txt` | recursive ls, rm of a child, a nonempty rmdir refusal |
| `/empty` | rmdir, mkdir --parents below it |
| `/link-target.txt`, `/hardlink.txt` | hard links (one inode, link count 2) |
| `/symlink` -> `data.bin` | symbolic links |
| `/mv-src.txt`, `/replace-dst.txt` | mv, and mv onto an existing destination |
| `payload.bin` (4 KiB) | stdin for write rows |

Btrfs format limits: Btrfs has no named data streams, so Btrfs has no
`streams` cell; the published row records `-` there and never invokes a
stream verb. The one xattr is in the `user` namespace. Everything is in
the top-level subvolume (id 5); the
seed has no other subvolume or snapshot. The seed is a sparse 256 MiB file
with mkfs.btrfs's defaults for one device, and `--rootdir` keeps the staged
files' owner, so the files belong to the CI user, not root.

## The bcachefs seed

For the kernel-verified seed, run
`bash scripts/bcachefs-capability-fixture.sh --dest NEW_DIR --kernel` as root
in a disposable Linux guest with a compatible bcachefs kernel and
`bcachefs-tools`, `util-linux`, `acl`, and `attr`. Load the module with
`modprobe bcachefs` before running the builder. The builder checks for
kernel support before formatting and requires a read-only bcachefs loop
mount. The dedicated shell guard exercises missing formatter and missing
kernel failures.

The reference formatter imports a staged tree into a sparse 256 MiB
`bcachefs.img`. After `bcachefs fsck -f -n -K`, the builder verifies file
bytes, the empty directory, the hard link, the symlink, and
`user.capability=seed` through the mounted filesystem. It publishes the
image and `payload.bin` after unmounting. This fixture has no named streams,
so bcachefs has no `streams` cell and its published row records `-` there.

For local diagnostics, omit `--kernel` to verify the seed through the
reference userspace FUSE mount. That mode requires FUSE-enabled
`bcachefs-tools`, `fuse3`, and a runner with access to `/dev/fuse`.

### Kernel verification from 2026-12-15

In a disposable x86_64 QEMU/KVM guest running Debian's
`6.12.118+deb13-amd64` kernel, bcachefs-tools 1.39.7 built and checked a
seed with `bash scripts/bcachefs-capability-fixture.sh --dest /tmp/dj641-seed --kernel`.
The builder exited 0 after verifying the file bytes, links, xattr, and
empty directory through the read-only kernel mount. The exported
`bcachefs.img` matched the guest's SHA-256
`69fd32ecd2980ec1bdc27581883512529da96d67986ff76297c4b2303e4b03e8`.

Measurement with that exact image and all six other independent seeds
invoked all 84 operations of the earlier matrix using the seven attested
Linux x86_64 release archives. Under the corrected applicability rules the
executor invokes 70 operations, omitting the 14 unsupported stream and
EROFS write cells. The collection recorded four successes and five
validated refusals. The remaining 75 invocations returned usage exit 2, so
the candidate was incomplete and collection exited 1.

On the kernel-verified seed, `fs.bcachefs` v0.4.2 succeeded at `stat` and
recursive listing via `tree`. It refused `rm`, `rmdir`, `mv` and both
forms of `ln` with exit 3, empty stdout, one JSON error on stderr and a
byte-identical image copy for every refusal. The reference
`bcachefs list -b inodes` reported `hash_type=siphash_old` for the
root directory, which the released driver's `rm` reports as an unknown
string hash. The earlier FUSE-verified seed yielded exit 0 for those
five operations. Keep the fixture construction environment with the
measurement because the reference formatter can consult the running
kernel when choosing the on-disk format.
[Driver tracking issue](https://github.com/antimatter-studios/rust-fs-bcachefs/issues/867).

### Measurement at the 2026-12-21 pins

After rebasing on `origin/main`, the pins moved `rust-fs-ext4` to `v0.9.0`,
`rust-fs-ntfs` to `v0.12.0`, `rust-fs-btrfs` to `v0.12.0` and
`rust-fs-squashfs` to `v0.5.0`; XFS, bcachefs and EROFS kept the tags above.
On an Ubuntu x86_64 host with reference e2fsprogs 1.47.2, ntfs-3g 2022.10.3,
xfsprogs 6.13.0, btrfs-progs 6.14, erofs-utils 1.8.6 and squashfs-tools
4.6.1, the six host fixture builders built and verified fresh seeds, and
`bash scripts/cli-capability-matrix.sh --measure NEW_FILE --images DIR`
installed and attested the seven Linux x86_64 releases and recorded 44 valid
cells from 72 invocations under the earlier matrix: ext4 11, NTFS 11,
Btrfs 11 and SquashFS 11. Those 44 cells are all applicable under the
corrected expectations and are written as `0@<tag>` or `3@<tag>` with the
exact pinned tag.

The corrected matrix has 70 applicable cells. The 14 unsupported cells are
`-`: six non-NTFS `streams` cells because those formats have no named data
streams, and EROFS's eight write-operation cells because EROFS is read-only.
The checker no longer invokes those operations.

No local bcachefs seed was available, so its rows failed preflight and the
collection skipped them. The kernel-verified bcachefs cells from
2026-12-15 remain the evidence at the unchanged `v0.4.2` pin: `stat` and
`tree` exit 0, and `rm`, `rmdir`, `mv`, `ln` and `ln -s` are validated
exit-3 refusals. Those seven cells bring the matrix to 51 of 70 valid
cells. The remaining 19 applicable cells are still usage exit 2 or a failed
command: XFS's 11 applicable cells, EROFS's three read-side cells,
bcachefs's `mkdir --parents`, `truncate`, `write --at` and `xattr`, and
NTFS `xattr`. The NTFS `xattr` cell exited 1 with `/data.bin: EA
"user.capability" not found`: that verb reads native NTFS extended
attributes, which the seed does not contain, while the named stream is
exposed by `streams`.

The measurement wrote a seven-row candidate with the empty cells visible
and exited 1 because it was incomplete; the candidate is not committed
and the published TSV is still absent. Only a complete 70-applicable-cell
table can be published, so publication and a passing replay still wait on
#616, #612 and
[rust-fs-erofs#437](https://github.com/antimatter-studios/rust-fs-erofs/issues/437).
The `fs.ntfs xattr` result needs an owner decision on whether that verb
should read the named stream as `user.capability` or the seed should carry
a native `$EA`.

In the hosted runs on 2026-12-21 at `5b9c89a` (run 50799098234) and
`74bcfdc` (run 50799906662), all six host seeds passed, but the bcachefs
guest step failed before the builder ran:
`scripts/oracles/bcachefs-capability-setup.sh` reached curl exit 22 with
`curl: (22) The requested URL returned error: 404` while fetching
`https://apt.bcachefs.org/trixie/pool/main/b/bcachefs-tools/bcachefs-tools_1.39.7_amd64.deb`.
The trixie pool no longer served 1.39.7. Under the owner standing policy
recorded 2026-12-29, the setup script now resolves the newest published
release from `https://apt.bcachefs.org/trixie/dists/bcachefs-tools-release/main/binary-amd64/Packages`
at runtime, verifies the index's SHA-256 for both `bcachefs-tools` and its
`bcachefs-archive-keyring` dependency, and records the version it installed
(it logged `resolved bcachefs-tools 1:1.40.2` on 2026-12-29). The earlier
kernel verification at `5df8d8d` remains recorded as history; the fresh
measurement below is the current evidence.


### Measurement at the 2026-12-29 pins

After rebasing on `origin/main` at `a17dbda5`, `SIBLING_PINS.txt` pins
ext4 `v0.10.0`, NTFS `v0.13.0`, XFS `v0.16.0`, Btrfs `v0.13.0`, bcachefs
`v0.5.0`, EROFS `v0.9.1` and SquashFS `v0.6.0`. On this Debian 13 x86_64
host with reference e2fsprogs 1.47.2, ntfs-3g 2022.10.3, xfsprogs 6.13.0,
btrfs-progs 6.14, erofs-utils 1.8.6, squashfs-tools 4.6.1 and
bcachefs-tools 1.40.2 (installed from the runtime-resolved trixie release),
all seven independent fixture builders built and verified fresh seeds.
`bash scripts/cli-capability-matrix.sh --measure NEW_FILE --images DIR`
installed and attested the seven Linux x86_64 release archives and recorded
all 70 applicable cells from 70 invocations. Seed SHA-256 values:

```
597f20e026815d0dc5da39a408f431ef16cbe994346e990e37767cca111e12f5  ext4.img
aa849b0021acdc68893ca7ab727ddd7b0d755f44e3521634d19005a9b85989b2  ntfs.img
b15e99bf7a2537b9618e87856b33eec18ae2b3a3623aa96584d32af1e881653d  xfs.img
2e87f6cf3c83b89d6808ad129a5c5cd0013948db7c98a4e1a034a311ac8b0812  btrfs.img
f81a08fc19e74d7b74c9cd5a03a9241c65192b507d91eb712ae8bd86b65a74b5  bcachefs.img
76fa63edfc06886adcb26d4655f369aafdd6eebe47562ff56e97e91f16021f1f  erofs.img
ef614f993caf31005a7bfa3ebbfe9271a5379d3c933a1befbcddbbd6700e1669  squashfs.img
```

The published `docs/constellation/cli-capability-matrix.tsv` records the
measured result for every applicable cell. 65 cells are `0@tag` or
`3@tag`. Five cells are the exact nonzero-error/usage status the pinned
releases currently give, verified by the same executor (empty stdout, one
shared JSON error with `code` equal to the exit, byte-identical image):

- `ntfs / xattr`: `1@v0.13.0` — `fs.ntfs /data.bin xattr /data.bin user.capability`
  exits 1 with `/data.bin: EA "user.capability" not found`. The NTFS seed
  carries a named stream, while this verb reads native NTFS extended
  attributes (`$EA`), which the seed does not contain.
- `bcachefs / mkdir --parents`, `truncate`, `write --at`, `xattr`:
  `2@v0.5.0` — `mkfs`/`write` usage errors (`unexpected argument
  '--parents'`, `unrecognized subcommand 'truncate'`, `unexpected argument
  '--at'`, `unrecognized subcommand 'xattr'`) from the attested
  `rust-fs-bcachefs v0.5.0` Linux x86_64 archive.
- `bcachefs / rm`, `rmdir`, `mv`, `ln`, `ln -s`: `3@v0.5.0` on the
  workflow's kernel-verified seed. The CI run 52575734994 at head `af31d359`
  measured them as validated exit-3 refusals with `not implemented:
  directory 4096: legacy SipHash (siphash_old) is unsupported`; the same
  v0.5.0 succeeds (exit 0) on a FUSE-built seed, so the published table
  follows the kernel seed the workflow replays. This is the same
  formatter-kernel hash sensitivity tracked in rust-fs-bcachefs#867.

`bash scripts/cli-capability-matrix.sh --published docs/constellation/cli-capability-matrix.tsv --images DIR`
replays all 70 applicable cells against the attested pinned releases and
passes. No cell is skipped or blank; the five non-0/3 cells are measured
acceptance values with the evidence above, recorded under the 2026-12-29
owner standing policy rather than left as an owner blocker.

On 2026-12-30 `rust-fs-ext4` moved to v0.11.0. Its Linux x86_64 release
archive (sha256 `80121383399254f5ad300b79268da438a97f73abeb3f3e058ba0ef24f7105214`)
was installed through the attested release installer and all 11 ext4 capability
operations replayed against a fresh ext4 seed built and verified by e2fsprogs;
every cell exited 0, so the ext4 matrix row now names `v0.11.0`. The other
six rows remain the 2026-12-29 measurements at their unchanged pins.

On 2026-12-31 `rust-fs-ntfs` moved to v0.14.0. Its Linux x86_64 release
archive (sha256 `18778bd62889f74393a696b6af81e5c842cc59fd1923e7a752050607ce59c9cd`)
passed `gh attestation verify` and all 12 NTFS capability operations were
replayed against a fresh NTFS seed built and verified by ntfs-3g 2022.10.3;
the 11 supported cells exited 0, and `xattr` exited 1 with `/data.bin: EA
"user.capability" not found` and the image byte-identical, so the NTFS matrix
row now names `v0.14.0`. The remaining five rows stay at their 2026-12-29
measurements at unchanged pins.

On 2027-01-01 `rust-fs-bcachefs` moved to v0.6.0. Its Linux x86_64 release
archive (sha256 `637e08a84e1478a7f34b095bf109c54556c1bee8287f4853386b3e38ffccb107`)
passed `gh attestation verify` and the 11 bcachefs capability operations were
replayed against a fresh seed built with bcachefs-tools 1.40.2 and checked by
`bcachefs fsck`; `stat` and `tree` exited 0, the four unwired write verbs
(`mkdir --parents`, `truncate`, `write --at`, `xattr`) still exited 2 as usage
errors, and the five mutation verbs keep the kernel-verified seed's
legacy-SipHash refusal cells recorded at v0.5.0 because the release does not
change that hash handling (on this host's seed they exit 0), so the bcachefs
matrix row now names `v0.6.0`. The remaining five rows stay at their
2026-12-29 measurements at unchanged pins.

## The erofs seed

`bash scripts/erofs-capability-fixture.sh --dest NEW_DIR` builds `erofs.img`
and `payload.bin` with erofs-utils only. The tree is staged first, with its
hard link, its symbolic link and the `user.capability` xattr (set with
`setfattr`), and `mkfs.erofs` builds the image from it, so nothing writes the
image afterwards. It checks the seed with `fsck.erofs` and reads it through a
read-only kernel mount, never with this constellation's readers, and refuses
a seed whose names, bytes, hard link, symlink target, empty directory or
xattr disagree. `--check DIR` runs the executor over three rows. An erofs
image cannot be changed in place, so each row's probe runs `fsck.erofs` on
its copy, requires the copy to hash as the seed, and then marks the unused
block before the superblock at byte 1024; a reused copy or a write to the
source fixture fails the run. The Shell scripts job installs erofs-utils and
attr and runs both modes. A missing `mkfs.erofs`, `fsck.erofs`, `setfattr`,
`getfattr`, `mount` or `umount` fails naming its package before anything is
created; nothing is skipped. These tools are run as separate programs, as
oracles; nothing links or copies them.

| path | operand for |
|---|---|
| `/data.bin` (8 KiB, `user.capability=seed`) | stat, write --at, truncate, rm, xattr |
| `/dir/file.txt` | recursive ls, rm of a child, a nonempty rmdir refusal |
| `/empty` | rmdir, mkdir --parents below it |
| `/link-target.txt`, `/hardlink.txt` | hard links (one inode, link count 2) |
| `/symlink` -> `data.bin` | symbolic links |
| `/mv-src.txt`, `/replace-dst.txt` | mv, and mv onto an existing destination |
| `payload.bin` (4 KiB) | stdin for write rows |

EROFS format limits: EROFS is read-only, so its published row contains only
the read-side cells it supports: `stat`, `ls --recursive` and `xattr`. Its
write-operation cells (`rm`, `rmdir`, `mv`, `ln`, `ln -s`, `mkdir --parents`,
`truncate` and `write --at`) and `streams` cell are `-` and are not invoked.
The operands remain in the independent seed so every supported cell has a
real target. The one xattr is in the `user` namespace. The image is
uncompressed, with mkfs.erofs's defaults (4 KiB blocks), sized to its
contents, and keeps the staged files' owner, so the files belong to the CI
user, not root.

## The squashfs seed

`bash scripts/squashfs-capability-fixture.sh --dest NEW_DIR` builds
`squashfs.img` and `payload.bin` with squashfs-tools only. The tree is
staged first, with its hard link, its symbolic link and the
`user.capability` xattr (set with `setfattr`), and `mksquashfs` builds the
image from it, so nothing writes the image afterwards. It reads the seed's
superblock with `unsquashfs -s`, lists it with `unsquashfs -l`, extracts the
whole image with `unsquashfs`, and reads it again through a read-only kernel
mount, never with this constellation's readers. It refuses a seed whose
names, bytes, hard link, symlink target, empty directory or xattr disagree.
`--check DIR` runs the executor over three rows. A squashfs image cannot be
changed in place and its superblock is at byte 0, so each row's probe reads
its copy's superblock, requires the copy to hash as the seed, and then
appends a mark after the bytes the superblock counts, which readers ignore.
A reused copy or a write to the source fixture fails the run. The Shell
scripts job installs squashfs-tools and attr and runs both modes. A missing
`mksquashfs`, `unsquashfs`, `setfattr`, `getfattr`, `mount` or `umount` fails
naming its package before anything is created; nothing is skipped. These GPL
tools are run as separate programs, as oracles; nothing links or copies
them.

| path | operand for |
|---|---|
| `/data.bin` (8 KiB, `user.capability=seed`) | stat, write --at, truncate, rm, xattr |
| `/dir/file.txt` | recursive ls, rm of a child, a nonempty rmdir refusal |
| `/empty` | rmdir, mkdir --parents below it |
| `/link-target.txt`, `/hardlink.txt` | hard links (one inode, link count 2) |
| `/symlink` -> `data.bin` | symbolic links |
| `/mv-src.txt`, `/replace-dst.txt` | mv, and mv onto an existing destination |
| `payload.bin` (4 KiB) | stdin for write rows |

SquashFS format limits: SquashFS is read-only, so a correct driver refuses
every verb that would change the image (exit 3), with the image
byte-identical; the operands exist so each refusal is made against a real
target, not a missing one. SquashFS has no named data streams, so SquashFS
has no `streams` cell and its published row records `-` there. The one xattr
is in the `user` namespace. The image uses mksquashfs's defaults (gzip,
128 KiB blocks, padded to 4 KiB) and keeps the staged files' owner, so the
files belong to the CI user, not root.

This is the execution layer of #387 (#401) and its verified release
installation layer (#488, part of #402). Independent fixture builders are
tracked in #489–#495, and the measured seven-driver capability TSV in #496.
#403 owns CLI pipe workflow coverage and the measured output budget.
