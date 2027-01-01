### Changed

- **The Bcachefs bundle and capability CLI pin use `rust-fs-bcachefs`
  0.6.0.** The bundle enables the driver's new opt-in `ffi` feature for the
  C ABI and records the release's Windows CLI archives, `inline_data_v2`
  reads and checker fixes; the capability matrix names the v0.6.0 pin.
- The bcachefs bundle's image readers move to `rust-img-qcow2` 0.10.0,
  `rust-img-vhd` 0.10.0, `rust-img-vhdx` 0.10.0 and `rust-img-vmdk` 0.9.0,
  the releases built against `rust-fs-core` 0.8.1, so the bundle resolves one
  `rust-fs-core` 0.8.1.
