### Changed

- **The Linux guest proof boots the Debian 13 guest.** `fs-linux-test-harness.toml`
  names `[vm] guest = "debian-13"`, whose erofs-utils accepts `mkfs.erofs -b4096`
  and whose glibc 2.41 runs the linux-arm64 release archives that need GLIBC 2.39.
  Debian 12 failed before any driver leg on both counts (#612).
