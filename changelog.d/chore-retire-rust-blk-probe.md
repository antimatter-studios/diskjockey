### Changed

- **The archived `rust-blk-probe` repository is retired from the constellation inventory.** `scripts/constellation-repositories.sh`, the product-scope bootstrap in `docs/issue-pipeline.md`, and `docs/constellation/scan.sh` no longer list it; its code moved to `rust-disk-partitions` as workspace member `crates/blk-probe`, and the probe's pin and release tooling are unchanged.
