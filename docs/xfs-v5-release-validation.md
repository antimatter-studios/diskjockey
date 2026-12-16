# macOS XFS v5 release validation

This is the dedicated, interactive macOS runner job for diskjockey#325. It
validates the signed application through Apple's FSKit mount and maintenance
entry points, and asks the Rust driver's independent Linux oracle to validate
the resulting images. The unsigned PR test tiers do not certify a release.

The job is `chore test:xfs-v5-release`, implemented by
`scripts/test-xfs-v5-release.sh` and `scripts/xfs-v5-release.py`. Missing inputs,
an unregistered/disabled extension, a refused supported operation, a missing
oracle or an unexpected check result fail the job. There are no fixture skips.
Only disposable copies of raw whole-volume fixtures are attached or modified.
Do not supply physical devices, valuable data or partitioned disk images.

## Release order and provenance

1. Select a **published** Rust XFS release only after its required CI, format
   oracles and release/attestation gates have passed. Retain the release URL,
   the exact successful runs and fixture-generation evidence. A crate existing
   on crates.io or a release having a tag is not gate evidence.
2. Review its v5 support and refusal matrix. Only then update the XFS bundle
   dependency and lockfile, when an update is needed. Take the resolved
   `rust-fs-xfs` version from `rust-bundles/dj-xfs-bundle/Cargo.lock`.
3. In a clean release checkout, run `chore vendor`, the three test tiers and
   `chore installable`. Keep the vendor and signed archive/export build logs.
   Build against the reviewed lockfile without `dev-link` overrides. Produce
   the receipt below **from that build**, binding the extension executable and
   the archive to the resolved driver version. A receipt copied from another
   build is invalid even when its marketing version matches.
4. Run this job on that exact signed application and retain all its evidence.
   Update release support documentation only when all eight cases and the
   independent oracle pass. An incomplete or failed job blocks certification.

The reviewed build receipt is JSON:

```json
{
  "driver_version": "REVIEWED_PUBLISHED_VERSION",
  "rust_release_url": "https://github.com/antimatter-studios/rust-fs-xfs/releases/tag/REVIEWED_TAG",
  "rust_gates_url": "https://github.com/antimatter-studios/rust-fs-xfs/actions/runs/REVIEWED_RUN",
  "fixture_provenance_url": "https://REVIEWED_FIXTURE_ARTIFACT_AND_GENERATION_LOG",
  "extension_sha256": "SHA256_OF_SIGNED_EXTENSION_EXECUTABLE",
  "archive_sha256": "SHA256_OF_LIBDJ_XFS_BUNDLE_ARCHIVE"
}
```

Use `shasum -a 256` on
`<app>/Contents/Extensions/DiskJockeyXFS.appex/Contents/MacOS/DiskJockeyXFS`
and `lib/bundle_xfs/libdj_xfs_bundle.a`. The runner compares both hashes,
`lib/bundle_xfs/VERSION.txt` and `rust-bundles/dj-xfs-bundle/Cargo.lock`. It
archives the validated input as `Cargo.lock` and records its SHA-256, the
resolved `rust-fs-xfs` and `dj-xfs-bundle` versions, the checkout commit, the
macOS version and the receipt in `release.json`. Review the remote GitHub
check conclusions using the URLs in the receipt.

### Status of the current driver pin

As of 2026-12-16, `rust-fs-xfs` 0.14.2 is the newest stable release and the
version resolved by `dj-xfs-bundle` 0.0.0. The crate digest in the release
asset and crates.io index matches `Cargo.lock`. The tag's CI and release
workflows passed at `ad57ea8aab48abe245b1ae5ffbd55cafbf22a697`, including the
Linux oracle jobs and tool attestation. [Tag CI](https://github.com/antimatter-studios/rust-fs-xfs/actions/runs/39024704986) · [Release workflow](https://github.com/antimatter-studios/rust-fs-xfs/actions/runs/39024705205)

The upstream release notes warn that 0.14.2 can lose data on writes. They
report that Linux could open 60 of 200 files after a normal unmount and that
subsequent writes could overwrite file data without reporting an error.
Release certification needs a published driver with independently verified
fixes for the reported write defects, followed by the signed eight-case
application run with that driver. [Upstream release warning](https://github.com/antimatter-studios/rust-fs-xfs/releases/tag/v0.14.2)

## Runner prerequisites

- macOS 26, Xcode, Python 3.11 or newer, an interactive logged-in GUI session,
  Developer Mode and a signed application with the FSKit Module entitlement.
- The reviewed application is launched and its XFS extension is enabled in
  System Settings. Exactly that extension path must be registered. Follow
  [the extension registry procedure](ext4-mount-runbook.md#the-extension-registry-what-decides-which-extension-mount-gets)
  before running; the job does not reset daemons or change registration.
- `sudo -n` works for `mount`, `umount` and `fsck_fskit` for this test session.
  Use a disposable runner; do not weaken machine-wide sudo policy for the job.
  Fixture roots must permit the logged-in test user to create files. An
  `EACCES` failure is not accepted as proof of read-only policy.
- Reviewed fixture images, `matrix.json`, the build receipt and an executable
  absolute path to the driver's Linux oracle adapter. These are release
  artifacts, not fixtures manufactured by the Swift tests.
- Enough space for eight full image copies, command logs and oracle artifacts.
  Each command has a 120-second ceiling; a timeout fails the job.

The native tools select this module by `FSShortName`, which is `fsxfs` in
the signed extension's `Info.plist`. The XFS personality name `xfs` does
not dispatch the maintenance task. Use `mount -F -t fsxfs` and
`fsck_fskit -t fsxfs` when reproducing an individual command. A native run
on macOS 26.4.1 reproduced exit 22 without a diagnostic for
`fsck_fskit -t xfs -n`, while `-t fsxfs` reached ExtensionKit and reported
the extension's actual launch failure. Neither result is an accepted
filesystem check or an unsupported-feature refusal.

## Required matrix

Every ID below must occur exactly once. Feature names in the manifest are the
complete enabled set reported by the independent oracle, including any
additional features. The listed features are the minimum required per row.

| ID | Minimum features | Required result |
|---|---|---|
| `rw-base` | v5 CRC | Clean check/repair, read, successful writes and remount |
| `rw-features` | CRC, finobt, inobtcount, rmapbt, reflink | Same; include hashes of populated shared files to catch damage to existing contents |
| `rw-encoding` | CRC, bigtime, nrext64, sparse | Same with these inode encodings |
| `ro-request` | v5 CRC | Writable device attached, `mount -o rdonly`, writes refused |
| `ro-resource` | v5 CRC | Device attached with `hdiutil -readonly`, writes refused without requiring a read-only mount option |
| `unsupported` | v5 CRC plus a named unsupported feature | Check, repair and mount refuse with exact reviewed status and feature-specific diagnostic |
| `repairable` | v5 CRC plus known supported corruption | Check detects corruption, repair changes bytes, check becomes clean, mount/read/write/remount succeed |
| `unrepairable` | v5 CRC plus known unsupported corruption | Check detects corruption, repair refuses by name, no image bytes change |

The corruption fixtures must come with independently established defects and
expected outcomes. Do not choose arbitrary bit flips and accept whatever the
application returns. Use the released driver's fixture-generation and oracle
evidence; filesystem structure generation/validation remains in that repository.
Do not downgrade a required `rw` row to read-only to make the job pass.

Each entry of `matrix.json` has this shape; this is one schema example, not a
complete matrix or a statement that a particular driver release supports it:

```json
{
  "id": "rw-base",
  "mode": "rw",
  "features": ["crc"],
  "image": "xfs-v5-base.img",
  "sha256": "64_LOWERCASE_HEX_DIGITS_FROM_LINUX_FIXTURE_ARTIFACT",
  "files": {"sf/aaaa": "64_LOWERCASE_HEX_DIGITS_FROM_LINUX_SHA256SUM"},
  "check": {"exit": 0, "pattern": ""},
  "repair": {"exit": 0, "pattern": ""},
  "mount": {"exit": 0, "pattern": ""}
}
```

The top-level JSON is an array of eight entries. `mode` is `rw` for the four
write rows, `deny` for both read-only rows, and `reject` for the two refusal
rows. Paths are relative to the manifest; seed file paths are relative to the
volume. Read hashes come from Linux kernel reads, not this driver's reader.
Reserve `dj-release*` at the volume root for the test workload. For `reject`
rows, `files` can be empty. The `unrepairable` mount expectation is unused:
the job intentionally does not mount a volume whose corruption cannot be
repaired. Its evidence is the maintenance refusal and unchanged image.

Nonzero expected statuses must be exact integers and have a reviewed regular
expression that names the known defect/unsupported feature. A generic failure
or `Module ... is disabled!` must never satisfy those expectations. Even if
`fsck_fskit -n` exits zero, the independent oracle must agree that the image is
clean; XFS check's historical unconditional success is not accepted as evidence.

## Independent oracle adapter

Keep filesystem validation in the driver repository. The macOS job calls its
release's approved adapter as:

```text
/absolute/driver-oracle-adapter image-copy.img oracle-expectation.json evidence-directory
```

The adapter must transfer or expose the **post-macOS** image to Linux, run
`xfs_db` to report v5 features, run `xfs_repair -n`, and mount supported images
with the real Linux XFS kernel read-only without log replay (`ro,norecovery`).
It must compare all expected file hashes and expected absences. For refused
or unrepairable images it must independently confirm the named feature/defect
and the expected refusal/corruption verdict. Retain raw tool diagnostics,
kernel read/hash results, tool/kernel versions and transfer digests in the
evidence directory. Check diagnostic contents as well as process status:
`xfs_repair -n` can report inconsistencies that need repair without a reliable
nonzero status for every defect. Do not run repairing `xfs_repair`, use `-L`,
or replay the journal to conceal an unsuccessful macOS repair.

The adapter exits nonzero on any mismatch and emits only this JSON on stdout
(normal logs go to retained files or stderr):

```json
{
  "filesystem_version": 5,
  "features": ["crc"],
  "files": {"sf/aaaa": "EXPECTED_HASH", "dj-release/removed": null},
  "verdict": "clean",
  "kernel_version": "EXACT_LINUX_KERNEL_VERSION",
  "xfsprogs_version": "EXACT_XFSPROGS_VERSION"
}
```

`files` must match the expectation exactly. `null` means an entry must be
absent. `verdict` is `clean`, `unsupported` or `corrupt`, as specified by the
job. Report actual feature flags and reads, never copy expected JSON into a
report. Transport adapters need the same review as the fixture artifacts.
For SSH, use `BatchMode=yes`, `IdentitiesOnly=yes` and the named agent key on
every hop. Use the existing driver oracle transport; no new SSH config entries.
The job checks that each invocation leaves the local evidence image unchanged.
For the repairable row it invokes the same adapter before repair to confirm
corruption (with an empty file map), then after repair and before mounting to
confirm a clean filesystem and the independent seed hashes. The final
invocation also checks the workload contents after remount. The two
intermediate invocations retain separate expectations, reports and adapter
logs under `repairable/before-repair/` and `repairable/after-repair/`.
Each validated `oracle-report.json` records the SHA-256 of the image that the
adapter inspected, so the clean verdict can be tied to the repair itself.

## Execute and retain evidence

After reviewing the prerequisites and receipt, create an evidence directory
outside the runner's output directory. In the logged-in GUI session, start a
live log stream before executing the release job. Use the same evidence path
in both terminals.

```sh
evidence="$PWD/tmp/xfs-v5-release/NAME-OF-RUN"
mkdir -p "$evidence"
{
  hostname
  sw_vers
  git rev-parse HEAD
} > "$evidence/host.log"
/usr/bin/log stream --style compact --level debug --predicate \
  '(subsystem == "com.antimatterstudios.diskjockey" AND category == "xfs") OR process == "fskitd"' \
  > "$evidence/fskit.log" 2>&1
```

```sh
evidence="$PWD/tmp/xfs-v5-release/NAME-OF-RUN"
chore test:xfs-v5-release -- \
  --matrix /absolute/release-fixtures/matrix.json \
  --app /absolute/reviewed/DiskJockey.app \
  --release-evidence /absolute/reviewed/build-receipt.json \
  --oracle /absolute/driver-oracle-adapter \
  --output "$evidence/run"
```

The output directory must be new. The quiet wrapper retains its transcript at
`tmp/logs/xfs-v5-release.log` (100 lines/20,000 bytes; eight verdicts plus a
summary fit comfortably; command transcripts live in separate JSON artifacts).
Run the script directly with the same arguments if `chore` is unavailable.

For every mounted supported row, the job verifies Linux-derived seed hashes,
creates a directory/file, overwrites, appends, truncates, fsyncs, renames and
unlinks. It unmounts, detaches, reattaches and mounts read-only before verifying
the fixed payload hash and absence of the unlinked file. It checks again after
writes and requires the Linux oracle to confirm the same persisted contents.
Both read-only cases must refuse writes with `EROFS`/`ENOTSUP`, retain all seed
contents across remount, and preserve the whole image. The per-case
`write-probe.json` retains the attempted path, actual errno and diagnostic,
including on an unexpected error such as `EACCES`. The job compares the
post-run image against the original fixture with `cmp` for both read-only
rows and both refusal rows, retains the command result, and checks the final
SHA-256 against the digest taken before processing the copy. Checks always
preserve image bytes. Clean repairs and refused repairs preserve bytes; the
known repairable fixture must change and then be independently clean.

Stop the log stream when the job ends. Archive the host and FSKit logs, quiet
log and complete output directory even on failure. Keep the lockfile, all image
copies, command JSON, receipt, original matrix, per-case hashes, oracle records
and `summary.json`. Report the driver and bundle versions from `release.json`
alongside the archive SHA-256 from the receipt. Attach
the evidence and FSKit log to #618. Certification requires process exit zero,
`summary.json.passed == true` and eight per-case `result.json` records with
`passed == true`. Contract tests using local fake commands validate the runner
only; they are never macOS filesystem release evidence.

## Initial implementation evidence and remaining release gate

The baseline on 2026-10-07 was 43 shell guards, 577 library cases, 85 app cases
and the native XFS callback oracle, all passing. macOS shell guards require
the installed GNU date/sed on PATH; their existing tests exercise those CLI
forms. The new runner contract tests cover completeness, provenance inputs,
refusal diagnostics, image preservation, cleanup and independent readback.
The post-change tiers pass 44 shell guards, 577 library cases and 85 app cases,
plus the native callback oracle. The runner has 25 contract tests; its measured
branch coverage rises from 71% to 84% as failure-path tests are added. The
missing-input job exits 1 and retains `summary.json` with `passed: false`.

The eight-case release run remains outstanding. The application has writable
mount and check/repair callbacks. A signed run with the approved release
receipt, reviewed corruption and feature fixtures, and driver oracle adapter
must establish which rows pass before the release support documentation can
record the measured results.

## Evidence for the XFS tracking items in #618

The tracking audit found these closures and their implementation evidence.
The current XFS lockfile resolves `dj-xfs-bundle` 0.0.0 and `rust-fs-xfs`
0.14.2. These are checkout versions. The signed release run records the
versions and archive digest from the build it actually tested.

| Item | Closure evidence |
|---|---|
| #320, bounded block writes and flushes | The device bridge and its tests shipped in [#329](https://github.com/antimatter-studios/diskjockey/pull/329). |
| #321, writable-mount policy | The policy and its approval/refusal tests shipped in [#332](https://github.com/antimatter-studios/diskjockey/pull/332). |
| #322, writes and truncation | The writable callback-device mount, flush and growth tests shipped in [#345](https://github.com/antimatter-studios/diskjockey/pull/345). Signed mount and remount evidence still belongs to the release matrix. |
| #323, namespace and metadata | The create, remove, rename and link mappings for #326 and #327 shipped in [#358](https://github.com/antimatter-studios/diskjockey/pull/358). Attribute and xattr mappings for #328 shipped in [#359](https://github.com/antimatter-studios/diskjockey/pull/359). |
| #324, check and repair | Check reporting shipped in [#366](https://github.com/antimatter-studios/diskjockey/pull/366). Device repair and its result tests shipped in [#391](https://github.com/antimatter-studios/diskjockey/pull/391). |
| #325, signed release validation | The runner shipped in [#331](https://github.com/antimatter-studios/diskjockey/pull/331), and dispatch to `fsxfs` shipped in [#377](https://github.com/antimatter-studios/diskjockey/pull/377). The issue was closed as superseded by #618. The [signed matrix evidence](#execute-and-retain-evidence) remains outstanding. |
| #352, item paths after rename | The held-item rename fix and its tests shipped in [#364](https://github.com/antimatter-studios/diskjockey/pull/364). |
| #353, large resource forks | The AppleDouble handling and its tests shipped in [#374](https://github.com/antimatter-studios/diskjockey/pull/374). |
| #354, open-unlink and read-only mounts | Open-unlink emulation shipped in [#363](https://github.com/antimatter-studios/diskjockey/pull/363). The read-only mount request shipped in [#382](https://github.com/antimatter-studios/diskjockey/pull/382). |
| #355, mutation oracle in CI | The three-job oracle shipped in [#376](https://github.com/antimatter-studios/diskjockey/pull/376) and passed the [Linux image, macOS FSKit volume and Linux verification jobs](https://github.com/antimatter-studios/diskjockey/actions/runs/38550751066). |

The driver findings are tracked and closed in rust-fs-xfs for
[symlink creation](https://github.com/antimatter-studios/rust-fs-xfs/issues/462),
[full-volume errno](https://github.com/antimatter-studios/rust-fs-xfs/issues/463),
[volume label changes](https://github.com/antimatter-studios/rust-fs-xfs/issues/464)
and [nanosecond timestamps](https://github.com/antimatter-studios/rust-fs-xfs/issues/465).
