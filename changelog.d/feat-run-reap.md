### Added

- **`am-run-reap` lists the CI runs whose result can no longer decide
  anything, across the constellation (#677).** A `merge_group` run whose
  queue entry is gone, and a `pull_request` run whose commit is no longer the
  head of an open pull request. It lists by default; `--apply` cancels, after
  reading the run and its queue entry or pull request again, and
  force-cancels a run the cancel left open. Runs on `main`, tags, schedules
  and `red:` pull requests are never selected, dispatched runs are listed for
  a person, and a fact that cannot be read keeps the run. `chore run:reap`
  runs it.
