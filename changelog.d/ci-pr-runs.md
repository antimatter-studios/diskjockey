### Added

- **`am-runs` fails on a promoted pull request whose head carries no GitHub
  Actions check suite (#603, #612).** A pull request with no checks reads as
  CLEAN, which is how #601 lost every run after it joined a stack: its head's
  only suites came from `vercel` and `greptile-apps`, and `gh pr checks`
  printed "no checks reported". `am-runs` prints each open, promoted pull
  request with the apps that reported on its head, and exits 1 naming the ones
  whose list does not include `github-actions`. A draft is not judged, because
  a draft runs nothing on purpose (#623). It reads every stale project in one
  GraphQL request, falls back to one request per project when that fails so an
  unreadable project is a FETCH FAILED row and exit 4, stops with exit 5 on a
  rate limit, and keeps each answer for `AM_GITHUB_CACHE_TTL` seconds (300).
  `chore pr:runs` runs it.
