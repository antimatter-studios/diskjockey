### Added

- **`chore pr:heads` asks the check that refuses a pull request head
  GitHub Actions never ran (#630).** `scripts/check-pr-heads.sh` asks
  `scripts/check-actions-suite.sh` for every open, promoted head across the
  constellation, one pull request list per project, and exits 1 naming each
  head with no `github-actions` suite. A draft is not judged (#623), and an
  unreadable project or a rate limit exits 2 naming it rather than reading as
  "every head has a run".
