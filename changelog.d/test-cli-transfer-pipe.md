### Added

- `scripts/cli-transfer-pipe.sh` moves a generated tree between the pinned
  released driver CLIs with verified import and export, compares every file's
  SHA-256 with the source, and holds each read-only format to a refusal with
  exit 3 that leaves its image byte-identical.
- `scripts/tests/cli-transfer-pipe.sh` proves the checker's own verdicts
  against stub tools, and the capabilities table records each measured cell
  with the release it was measured on.
- `chore test:cli-transfer-pipe` and its advisory `CLI transfer pipe`
  workflow run the check; `.github-guard` declares both legs advisory.
