### Changed

- **Every bundle and the agent's image reader resolve one `rust-fs-core`.**
  The eight crates under `rust-bundles/` had drifted across three of them --
  six bundles on 0.3.11, XFS on 0.3.13, the agent's reader on 0.3.14 -- so
  the app carried three copies of the core, three Rust runtimes and three
  copies of every image reader. All eight now name 0.3.17, and
  `scripts/check-bundle-floors.sh` holds the floor there so `cargo update`
  in one bundle cannot walk back off it. Nothing in 0.3.12 to 0.3.17 is on
  the read path the extensions use: those releases are the CLI and the
  shared transfer API.

- **The EROFS bundle is the one that cannot follow, and the floor says why.**
  `rust-fs-erofs` 0.5.0 and later need core `^0.4.3`, the four image readers
  still need `^0.3.8`, and a staticlib holding both links two cores and is
  refused on the duplicate `fs_core_device_close`. EROFS therefore stays at
  0.4.1, the last core-0.3 release, and moves when the image crates publish
  their 0.5-based releases (diskjockey#600). Its 0.5.0 and 0.6.0 reader
  fixes -- a compressed file whose xattrs end 4 bytes past a boundary, a
  compact inode's mtime reading as zero, an inlined compressed tail not
  setting ztailpacking -- are not in this app until then.

- **`rust-fs-bcachefs` 0.4.2**, which is two correctness fixes the extension
  did not have: a preallocated unwritten extent no longer makes the whole
  file unreadable (it reads as zeros over its range, as the reference
  does), and one torn alloc node no longer fails every file on the volume.
  Its checker also stops reporting an unclean shutdown's own lagging
  allocation btrees as damage.

- **`rust-fs-btrfs` 0.10.2, `rust-fs-erofs` 0.4.1 and the four image readers
  at 0.6.1 / 0.5.1** are the newest releases but carry no library change
  over what was there -- release tooling, CI and documentation only. They
  are taken so the manifests name what the lockfiles resolve, and the image
  crates keep the floors their own fixes set. Every C header in the family
  is byte-identical across these bumps, so no Swift changed.

- **The EROFS CLI pin stays at v0.4.1 with its bundle, and a guard now holds
  the two together.** `scripts/install-cli-capabilities.sh` downloads whatever
  tag `SIBLING_PINS.txt` names and the capability matrix runs it, so a pin
  ahead of the linked library would credit the app with capabilities it does
  not have — silently, because the matrix passes either way.
  `scripts/check-bundle-floors.sh` now refuses a filesystem CLI pin that is
  not the release its bundle links.
