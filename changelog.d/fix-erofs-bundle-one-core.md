### Fixed

- **The EROFS extension reads images it used to get wrong.** It now links
  `rust-fs-erofs` 0.9.1. A compressed file whose extended attributes end 4
  bytes past a boundary decompresses, and a compact inode shows the image's
  build time instead of 1970.
