### Fixed

- **The agent verifies proof of reading for image probes and re-checks the
  authorized file around attachment.** A probe now requires the same open-file
  proof as attach, runs `blk.probe` with a `--` separator on an absolute
  regular file, and an attach refuses a path whose resolution or device/inode
  changes after authorization.
- **Stale-attachment recovery detaches only images its ledger records as this
  agent's.** A fresh `hdiutil info` query must still show the recorded image
  and matching devices before cleanup runs.
