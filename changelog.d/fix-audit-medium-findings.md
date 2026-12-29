### Fixed

- The launch symlink sweep removes only DiskJockey-owned link names and unlinks them after an `lstat` check, leaving unrelated links and swapped directories alone.
- hdiutil slices are matched to probed partitions by byte range with exact coverage, so an MBR with an empty leading slot mounts the correct slice.
- Crafted GPT entry counts and sizes are bounded before the partition probe reads the entry table.
