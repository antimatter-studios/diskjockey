### Changed

- The XFS extension uses `rust-fs-xfs` 0.15.0. Its QCOW2, VHD, VHDX, and
  VMDK readers share `rust-fs-core` 0.5.2 with the driver.
- The Btrfs extension uses `rust-fs-btrfs` 0.12.0. Its QCOW2, VHD, VHDX, and
  VMDK readers share `rust-fs-core` 0.7.1 with the driver.
- The SquashFS extension uses `rust-fs-squashfs` 0.6.0, whose import
  refuses with 3 before opening the image or its source.

### Fixed

- The transfer check imports a single file at the image root, where the
  directory exists, and the capabilities table records the releases each
  measured cell answers on.
