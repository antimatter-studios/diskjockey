### Added

- **A Debian 13 aarch64 CLI pipe proof runs on GitHub's arm64 runner.** The `CLI pipe` workflow's advisory `CLI pipe (Debian 13 arm64)` job runs on `ubuntu-24.04-arm` inside the `debian:trixie` arm64 container, running both `scripts/tests/cli-capability-matrix.sh` and `chore test:cli-pipe`'s `scripts/cli-pipe.sh` with the full Linux oracles and no skipped checks.
