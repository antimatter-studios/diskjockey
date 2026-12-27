### Changed

- **The XFS extension links `rust-fs-xfs` 0.16.0.** The XFS bundle's image
  readers move to 0.9.0 / 0.9.1 with it, on one `rust-fs-core` 0.7.2.
- **Pins name the latest released siblings.** `rust-blk-probe` is
  `blk-probe-v0.2.3`, the CI jobs that check out `rust-fs-core` use v0.8.0,
  and the branch-reap workflow uses its v0.8.0 action.
- **The XFS mutation oracle boots `fs-linux-test-harness` v0.17.0.** The
  harness pin and its `install-virtiofsd` action move from v0.16.1 to
  v0.17.0, which boots only the QEMU engine.
