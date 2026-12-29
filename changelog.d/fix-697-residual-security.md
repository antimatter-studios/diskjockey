### Security

- **The app now pins the XPC agent's bundle identifier.** The app-side peer requirement checks the agent's signing identifier in addition to the Apple anchor and team OU, matching the agent target's `PRODUCT_BUNDLE_IDENTIFIER`.
- **Repair IPC refuses symlinks in the shared App Group.** `RepairWatcher` opens requests with `O_NOFOLLOW` and requires a regular file before decoding.
- **EXT4 format holds the maintenance lock and clamps labels.** `startFormat` acquires `OperationLock` as a format operation and truncates labels to the 16-byte ext4 superblock field on a UTF-8 scalar boundary.
