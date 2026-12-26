# Working in diskjockey (agent guide)

The macOS application, and the constellation's coordination layer. Two halves
that share a checkout:

- **The app.** A SwiftUI host (`DiskJockeyApplication/`), an unsandboxed XPC
  helper (`DiskJockeyAgent/`), a File Provider extension and seven FSKit
  extensions (`DiskJockeyEXT4/`, `DiskJockeyNTFS/`, `DiskJockeyXFS/`,
  `DiskJockeyBCACHEFS/`, `DiskJockeyBTRFS/`, `DiskJockeyEROFS/`,
  `DiskJockeySQUASHFS/`), over a shared Swift framework
  (`DiskJockeyLibrary/`). **It links static libraries built from the Rust
  driver crates** — one per filesystem, from
  `rust-bundles/dj-<fs>-bundle` into `lib/bundle_<fs>/` — plus the Go
  network drivers' archives from the `../go-networkfs` sibling.
- **The coordination layer.** `scripts/am-*` (`am-overview`, `am-ledger`,
  `am-prs`, `am-queue`, `am-worktree-reap`, `am-branch-reap`, `am-stranded`, `am-slot`, `am-cost`,
  `am-tokens`),
  `docs/constellation/`, `chores.yml` and the `scripts/tests/*.sh` suites that
  gate them. This is the only repository in the family that knows the family
  exists: `scripts/constellation-repositories.sh` is the canonical list.

This file is the fast path for an agent picking up work here, so the workflow
does not have to be re-derived each time. It points at the existing docs rather
than duplicating them:

- **README** → `## Architecture`, `## Project layout`, `## Build`,
  `## What works` / `## What doesn't work`.
- **`SIBLING_PINS.txt`** → which ref of each sibling the app is built against,
  and why they are tags.
- **`.github-guard`** → the four required checks, and what each one is for.
- **`docs/constellation/`** → the scan, the plan and the evidence behind them.

The section between the BEGIN/END markers below is **shared, byte-identical,
with every repository in this family**. Do not edit it here: change the
canonical copy and propagate it, or rust-fs-core's `scripts/agents-core-check.sh`
(run in place from `../rust-fs-core`) will fail.
Everything after the END marker is specific to this repository.

<!-- BEGIN SHARED BLOCK: agent-core v11 sha256:11b06c3263f4733b9377a2c41afc50619d85679c0e4144cf21c4210744dc113e -->
## Claiming work

Several agents work these repositories at the same time. Before you start on
an issue, claim it, so nobody else spends a session on what you are already
doing. The lock is a **GitHub label**, because labels are shared state that
every agent can read and change without posting comments into the thread.

**Before starting.** Check, claim, then read back:

```sh
gh issue view <N> --json labels                      # holds `claimed`? pick another
gh issue edit <N> --add-label claimed --add-label claim/<session>
gh issue view <N> --json labels                      # read back and confirm
```

`<session>` is your session name — `agent-<random4>-<isodate>`, e.g.
`agent-3f7c-2026-09-22`. Create the `claim/<session>` label if it does not
exist.

**Resolving a race.** Adding a label is not compare-and-swap: two agents can
both add `claimed` and both believe they won. That is what the read-back is
for. If it shows more than one `claim/*` label, the **lexically lowest**
session keeps the issue; every other agent removes its own `claim/*` label and
picks different work. Each racer computes the same answer independently, so no
further coordination is needed.

**When you finish or stop.** Remove both labels — on merge, or the moment you
abandon the work:

```sh
gh issue edit <N> --remove-label claimed --remove-label claim/<session>
```

Delete your `claim/<session>` label from the repository at the end of your
session so they do not accumulate.

**Reclaiming a stale claim.** An agent that dies holding a claim would block an
issue forever. If `claimed` was applied more than 12 hours ago and the holder's
branch has no commits since, any agent may take it: remove the stale `claim/*`,
add your own, and say so in the issue.

**This is a convention, not a fence.** Nothing enforces it. An agent that
ignores it duplicates work; it cannot corrupt anything. Honour it anyway.

## Findings become issues before a tracking issue closes

A review, an investigation, or the work under an umbrella issue turns up
things beyond what it set out to do. File each finding as its own issue --
what was seen, where, and what would show it fixed -- and cite it in the
tracking issue **before** that issue closes. A finding left in a comment, a
pull request description or a transcript is lost when the issue that held
it closes; an open issue is where the next agent looks.

## Work in a worktree

Every working copy is a **git worktree** of an existing checkout, made with
`git worktree add`. Never `git clone` a second, unlinked copy — not for a
branch, a PR, a review, or a sibling you need at another ref:

```sh
git -C <checkout> fetch origin
git -C <checkout> worktree add <path> -b <type>/<name> origin/main   # new work
git -C <checkout> worktree add --detach <path> <tag>                 # a sibling at a pinned ref
git -C <checkout> worktree remove <path>                             # when done
```

A worktree shares the checkout's objects and remotes, and `git worktree list`
shows it to every agent on the machine, so nobody else mistakes it for
abandoned work or loses track of it. An unlinked clone copies all the history
again, is invisible to that list, and gets left behind in `/tmp` long after the
work that made it is merged. Remove your worktree when you finish.

## Skills to use

- **`dev-loop`** — the required loop for any non-trivial change: baseline the
  full suite → change → re-run (no baseline test may regress) → enhance tests →
  vet. Always run it.
- **`commit`** / **`pr`** — for grouping commits and opening pull requests.

Each repository names any further skills of its own below.

## A bug fix starts with a red

**Prove it is broken first** — a failing test — *then* fix it, *then* prove
that same test is green, *then* confirm the full baseline still passes. Never
write the fix before you have a red. A fix with no failing test to its name is
a claim, not a result. The test stays, and guards against the bug returning.

**The pattern never changes. Only where you prove it does.** Prove the red and
the green in CI, or in the test harness on a local machine when your
instructions allow it. It is the same test harness and the same tests. Running
them locally saves pipeline runs when the machine has more power than the CI
runners. Without such an instruction, use CI.

- Red and green in the harness: push the test and the fix as one commit, and
  quote the failing output in the pull request, naming the commit it ran on.
- Red and green in CI: push the test alone, let that run finish, then push the
  fix to the same branch with the test untouched, and link the run in the pull
  request.
- Either way, red and green belong to one pull request on one branch. Never
  put a fix in a second pull request, stacked or not.
- A red that fails for another reason proves nothing. Read it.

## Nothing skips

A test that cannot run **fails**, naming the task that would provide what it
needed. Never add an early return for a missing fixture, tool or VM: a skipped
test reads exactly like a passing one, and a suite that quietly declines to run
is indistinguishable from a suite that passes.

Where a tier reports skips or ignored tests, that is a gate, not a note.

## Validate against something that is not us

A driver's own readers share its interpretation of the format, so they cannot
catch a misreading: the mistake is baked into the fixture *and* the parser, and
they agree with each other while disagreeing with every real filesystem. Unit
tests over self-built fixtures prove self-consistency, not correctness.

Every structure that is parsed or written gets a cross-validation test against
an **independent oracle** — the platform's own tools, a real kernel, or a third
implementation — before it is considered done. Each repository names its
oracles below.

## Checks that guard data are never weakened

These drivers read and write real disks, and an application mounts them on
people's machines. A checker that wrongly calls a damaged volume clean, or a
test loosened until it passes, hides a defect that can destroy data nobody can
get back. So, for every agent and every contributor:

- **Never skip, disable, relax, quiet or retarget a test, gate, checker,
  floor, budget or pass/fail rule to make a run go green.** That includes
  turning a failure into a warning, narrowing what a gate accepts, dropping a
  case, lowering an executed-case floor, and raising a budget to hide a
  regression. A budget may be raised only for a run that passed everything,
  with the measurement written beside the row.
- **Never add a baseline line, expected-failure entry or ignore to make a
  disagreement disappear** unless there is an issue for it *and* evidence of
  which side is correct. "Probably harmless" is not evidence.
- **When the driver and an independent oracle disagree,** work out from the
  on-disk format and the oracle's own behaviour which side is right. If the
  driver is wrong, fix the driver: the failing test first, then the fix, the
  test untouched. If the oracle is wrong or the difference is correct, say why
  with evidence in the issue.
- **If you cannot tell which side is right, stop and report it as blocked**
  with what you tried. A blocked item is a good result; a convenient guess is
  not.
- **Changing what a gate accepts is the owner's decision,** never an
  agent's. Propose it in an issue with the numbers and leave it open.
- A change that touches a gate, a floor, a budget or a baseline says so
  plainly in its pull request, and names which of these it is.

## Output is budgeted

Test tiers run through `scripts/tier.sh`, which runs the suite **quietly**: the
whole run goes to `tmp/logs/<tier>.log`, a pass prints one verdict line naming
that log, and a failure prints the verdict, the command's status and the log's
path — `--tail N`, or `OUTPUT_BUDGET_FAIL_TAIL=N`, prints the tail for whoever
is watching. **Read the log**: a failing tier names it and does not recite it.
CI keeps the logs as an artifact, so the detail is always retrievable.

The budget caps the log, not merely what is shown, and every number in the
table was measured. A passing run that exceeds its budget by up to 10% warns.
A passing run that exceeds its budget by more than 10% **fails**.

The reader who pays most for a noisy suite is an agent that re-reads its whole
transcript on every step, and so pays for one loud run many times over. If a
tier legitimately grows, raise its row **with the measurement that justifies
it**. Do not silence output to fit, and do not route around `tier.sh`.

## Commits and branches

- Branches are `<type>/<name>`, matching the commit type: `fix/`, `feat/`,
  `ci/`, `docs/`, `chore/`, `test/`.
- A commit is a subject plus flat one-sentence bullets. Subjects are
  declarative, not imperative: "the run-end bound is checked", not "check the
  run-end bound".
- **No AI attribution and no co-author trailers**, in commits or in pull
  request descriptions.
- `main` takes **squash merges only**.
- **Bring a branch up to date before every push.** `git fetch origin`, and
  if its base has moved -- the layer below it in the stack, or `main` at the
  bottom -- rebase onto the base first, resolving any conflicts then, while
  they are small. Synced first, the run
  tests the branch close to how it will land. And a branch synced at every
  push never goes stale: each sync takes in only what landed since the last
  one, so conflicts stay few and small. Sync when you are pushing anyway; a
  push made only to bring a branch up to date buys a whole CI run and
  nothing else.
- **`main` merges through a merge queue.** A stack whose pull requests'
  own CI is green goes into the queue: `gh stack merge <stack> --yes` adds
  every layer up to the one named. Never queue a stacked pull request with
  the REST `merge-async` call: it answers "enqueued" and queues nothing. The
  queue tests each group on a temporary branch, `main` plus the queued pull
  requests in order, and squash-merges each one only when that run is green,
  so what lands is exactly the tree CI ran. That run is what "branches must be up to
  date" used to buy, at one run per group instead of one per pull request per
  merge: never update a branch only so that it can merge. Every workflow
  that gates `main` triggers on `merge_group`, or the queue never sees its
  result and nothing merges.

## One stack per repository

Every repository lands its pull requests as one stack, whether or not they
touch the same files. Conflicts are then paid for once, when a pull request
joins the stack, instead of again in the merge queue after every merge.

- **A new pull request goes on the top.** Ask
  `../rust-fs-core/scripts/stack-base.sh` (run in place; in rust-fs-core
  itself, `scripts/stack-base.sh`): it prints the head branch of the top of
  the stack, or `main` when nothing is open. Rebase onto that branch, resolve
  every conflict locally while you do, and build and lint the result before
  you push. A merge that is clean on your machine is clean in CI, so a
  conflict that reaches the queue means the base was stale or the technique
  was wrong. Then link the pull request into the stack: `gh stack link
  <stack> <pull request>`.
- **One squashed commit per layer.** Squash the branch to one commit on the
  layer below before it joins, so the layers above replay without resolving
  anything again.
- **The queue still tests every layer.** It runs the full pipeline on `main`
  plus each layer and the layers below it, and squash-merges each layer as
  its own commit, so nothing lands untested and `main` stays bisectable.
- **A red layer stops the stack.** Fix it in place, on its own branch, then
  replay every layer above it with `git rebase --update-refs` and push them
  together. Do not move a red layer to the top: the layers above were
  resolved against it. Take a layer out only when its fix cannot come soon,
  and say so on its pull request.
- **Never delete a branch a pull request is based on.** Deleting it closes
  every pull request above it, and none can be reopened while it is gone.

## Changelog entries are fragments

A pull request never edits `CHANGELOG.md`. It adds one file under
`changelog.d/`, named for its branch (`fix/run-end-bound` writes
`changelog.d/fix-run-end-bound.md`), holding one or more `### Added`,
`### Changed`, `### Fixed` (or any other) headings, each over `- ` entries.
Pull requests open at the same time then never conflict over the top of one
file. A change no consumer would notice -- tests, CI, documentation -- adds
no fragment.

A release gathers them: `../rust-fs-core/scripts/changelog-gather.sh
VERSION` writes every fragment into a dated `## [VERSION]` section of
`CHANGELOG.md` and deletes the fragments, in the release commit. An entry is
a fragment until it ships and a line of `CHANGELOG.md` after, never both.
`chore lint` runs `changelog-check.sh`: every fragment is well formed, and
`CHANGELOG.md` holds no unreleased entries of its own.

## Project rules

- **No GPL/LGPL/AGPL dependencies.** Permissive only (MIT/BSD/Apache).
  Shelling out to a copyleft CLI as a *test oracle* is fine — linking or
  copying it is not.
- **Each of these is a standalone project.** Never mention a consuming
  application in the README, the source, or CLI help.
<!-- END SHARED BLOCK: agent-core v11 -->

## Checks that guard data are never weakened

These drivers read and write real disks, and the application mounts them on
people's machines. A checker that wrongly calls a damaged volume clean, or a
test loosened until it passes, hides a defect that can destroy data nobody can
get back. So, for every agent and every contributor, in this repository and
in any driver it builds:

- **Never skip, disable, relax, quiet or retarget a test, gate, checker,
  floor, budget or pass/fail rule to make a run go green.** That includes
  turning a failure into a warning, narrowing what a gate accepts, dropping a
  case, lowering an executed-case floor, and raising a budget to hide a
  regression. A budget may be raised only for a run that passed everything,
  with the measurement written beside the row.
- **Never add a baseline line, expected-failure entry or ignore to make a
  disagreement disappear** unless there is an issue for it *and* evidence of
  which side is correct. "Probably harmless" is not evidence.
- **When the driver and an independent oracle disagree,** work out from the
  on-disk format and the oracle's own behaviour which side is right. If the
  driver is wrong, fix the driver: the failing test first, then the fix, the
  test untouched. If the oracle is wrong or the difference is correct, say why
  with evidence in the issue.
- **If you cannot tell which side is right, stop and report it as blocked**
  with what you tried. A blocked item is a good result; a convenient guess is
  not.
- **Changing what a gate accepts is the owner's decision,** never an
  agent's. Propose it in an issue with the numbers and leave it open.
- A fix that makes the nightly or a queue run green by any of the above is
  worse than the red it replaced. Say so plainly in the pull request when a
  change touches a gate, a floor, a budget or a baseline, and name which of
  these it is.

## Where the shared block does not map cleanly

Two clauses above are written for a Rust driver crate, and reading them
literally here gets the wrong answer. Both still bind; what changes is where.

- **"Output is budgeted"** names `scripts/tier.sh`. **There is no `tier.sh` in
  this repository** and nothing here calls one or borrows the family's. The
  same contract is met by this repository's own `scripts/quiet-run.sh`, which
  the three tier scripts — `scripts/test-scripts.sh`, `test-library.sh`,
  `test-app.sh` — run their suites through: the whole raw run to
  `tmp/logs/<tier>.log`, a verdict line on a pass, the exit status and log
  path with no tail on a failure, exit 65 for a pass over its measured budget.
  The budgets are the table at the top of `chores.yml`; the executed-case
  floors below sit beside them. If a suite here starts printing a transcript,
  fix it in this repository rather than reaching for the harness's wrapper —
  see the rule about shared tools below.
- **"Never mention a consuming application"** is a rule for the libraries.
  **This repository is the consuming application**, so it is the one place in
  the family that names them all — `SIBLING_PINS.txt`, `rust-bundles/`, and
  `scripts/constellation-repositories.sh` exist precisely to do that. The rule
  still binds you when you are working in a sibling: do not fix a diskjockey
  problem by teaching a driver crate about diskjockey.

## Never grow a shared tool to solve a problem here

**Never grow a shared tool to solve a problem in this repository.** `chore` is
a general-purpose task runner this project merely consumes; the same goes for
`github-guard` and the agent-skills hooks. If something needed here looks like
it belongs inside one of them, it does not. Solve it here, or ask first. The
tell is a release: if a shared tool needs a new version cut whose only purpose
is to unblock this project, the code is in the wrong repository.

The pinned `chore` version is in `SIBLING_PINS.txt` and `chores.yml` declares
`chore_min_version`. The pin is what *this* repository's workflows install,
read from that one line; it is not a version for the family, whose members each
declare their own floor. `scripts/check-chore-pin.sh` refuses a workflow that
installs chore any other way and a pin below this repository's floor. A change here that forces either of those to move is the
signal, not a detail of the change.

## The tasks

Where a task's work lives is a judgement, made by what the work needs:

- **Glue lives in `chores.yml`.** A task that passes its arguments on, runs a
  few commands in turn, sets an environment or pipes one command into
  another holds its commands itself. A script behind it would only be one
  more file to open to see what the task does.
- **Logic lives in a script in `scripts/`.** Branching, parsing, failure
  handling and exit statuses that mean something need a test of their own,
  and `scripts/tests/*.sh` can only drive a file, with the network stubbed
  out (`AM_PRS_FETCH`, `AM_QUEUE_FETCH`).
- **A pattern that repeats becomes a `chore` feature.** The same glue or
  the same plumbing in several tasks, or in several repositories, is a sign
  the tool lacks something general -- a cached answer with a lifetime, a
  step run once per entry of a list. Propose it to `chore` as a feature any
  project could use; never as code that only this one needs (see "Never
  grow a shared tool" above).

Lean towards the first and move work down the list only when it needs to go.

```sh
chore vendor             # every library the Xcode build links, into lib/
chore build              # vendor, then the app through xcodebuild (-- settings)
chore installable        # a signed Release app; install:user or install:system copies it
chore dev:link <fs>      # one bundle against the sibling driver checkout
chore overview:summary   # counts only, one row per project
chore overview:list      # every project in turn, with issue numbers and titles
chore overview:tsv       # the detail rows as TSV
chore pr:list            # every pull request across the constellation
chore pr:external        # only those opened by external contributors
chore pr:heads           # every promoted pull request whose head GitHub Actions never ran
chore queue:list         # every pull request waiting in a merge queue (cached 5 minutes)
chore issue:list         # every open issue, oldest first, as JSON (cached per repository)
chore branch:reap        # merged branches nothing needs (-- --apply deletes them)
chore run:reap           # CI runs that can decide nothing (-- --apply cancels them)
chore stranded:list      # merged pull requests whose work never reached main
chore stranded:check     # fails while one is neither re-landed nor being restored
chore check:scripts      # the scripts tier: every scripts/tests/*.sh guard
chore test:library       # the library tier: swift test, host-free
chore test:app           # the app tier: xcodebuild, DiskJockeyTests only
chore test               # all three, cheapest first
chore check:agents-core  # AGENTS.md still carries the shared block, unmodified
chore audit:family-scripts  # every Rust crate runs core's family scripts, no copies
chore test:cli-pipe      # the released driver CLIs compose: probe -> fs --offset, pipes
```

Note what is **not** here. diskjockey orchestrates the library
repositories rather than being one of them, so it has no `staticlib` and no
`artifact` — the two tasks every sibling exposes. A task named after something
this repository does not do would be a lie a reader could act on.

The neighbouring tasks take no `sources:` on purpose: their answer lives on
GitHub and moves when somebody files an issue, so a fingerprint would let
`chore` report them up to date while the backlog changed underneath.

## Running tests

Three suites, three different reasons, and CI runs all three — through the
same three scripts `chore` does, so a developer and CI run the same command:

```sh
chore test:library                      # scripts/test-library.sh: swift test, host-free
bash scripts/tests/<name>.sh            # one shell guard
chore check:scripts                     # scripts/test-scripts.sh: all of them
chore test:app                          # scripts/test-app.sh: needs Xcode, macOS 15.4+,
                                        #   chore vendor and a GUI session
chore test                              # all three
```

Each is quiet: a pass prints a verdict naming `tmp/logs/<tier>.log` and the
executed count against its floor; `chore test:app -- --verbose` streams the
run (through `xcbeautify` when installed) and is held to the same budget.

- **`swift test` (job `Library tests`, `macos-26`).** `Package.swift` exists
  for exactly one reason and its header says so: `xcodebuild test` cannot run a
  test bundle without launching a process to host it, and on the CI runner that
  launch is refused often enough to matter (diskjockey#139). `swift test` links
  the test code into a binary — no launch service, no launchd job, nothing to
  sign. `Package.swift`'s `platforms` and `language` settings mirror
  `project.pbxproj`'s `MACOSX_DEPLOYMENT_TARGET` and `SWIFT_VERSION` and must
  move with them.
- **`xcodebuild test` (job `Build & Test`, `macos-26`).** The app-specific
  target only — the library suite is not run twice, because the redundant
  second app/harness lifecycle is what actually timed out. Built unsigned:
  `CODE_SIGNING_ALLOWED=NO`, because ad-hoc signing *applies* the entitlements
  and a sandboxed binary no profile authorises is refused at spawn. UI tests
  are excluded; they need a running app and a virtual display.
- **`scripts/tests/*.sh` (job `Shell scripts`, `ubuntu-latest`).** Text-only
  guards over the project file, the workflows and the `am-*` tools. No
  toolchain, seconds to run, so nobody is tempted to make them conditional.

### The floors, and why every suite here has one

The failure this project keeps meeting is an **absence**: a run that stops
early reports no failures at all, so nothing that greps for a failure can see
it. Only a count can. Each of the three jobs therefore refuses a run that did
less than a measured amount of work. **The floors are the last column of the
tier table at the top of `chores.yml`**, and are not repeated here: a copy goes
stale, and `scripts/tests/agents-floors.sh` fails if one comes back and
disagrees.

| job | row in `chores.yml` | counted from |
|---|---|---|
| `Build & Test` | `app` | `xcresulttool get test-results summary` on the retained `.xcresult` — **not** the console text, which double-counted once and undercounted once |
| `Library tests` | `library` | XCTest's `Executed N tests` plus swift-testing's `Test run with N tests`, both frameworks being in that target |
| `Shell scripts` | `scripts` | the glob's own match count |

Every floor is written down beside the measurement and the run that produced
it. **A floor moves up with its suite; it never moves down.** Raising one is a
deliberate edit carrying a new measurement, in `chores.yml` and in the tier's
script together — lowering one to make a run green is the defect it exists to
catch.

### The contract every shell test signs

`scripts/test-scripts.sh`, which CI and `chore check:scripts` both run,
requires each `scripts/tests/*.sh` to end by printing

```
<basename>: all checks passed
```

as its **last line**. `exit 0` is not evidence a script finished: an `exit 0`
injected anywhere gives status 0 having run a prefix of its checks, with no
failure named. Measured on `am-ledger-lock.sh` — 13 of 22 checks, exit 0,
accepted. The trailing line turns a truncated run into a failure. A new guard
that does not print it fails the job even when every check inside it passed.

The house style, visible in every file there: `ok`/`fail` helpers, a `fails`
counter, `set -uo pipefail` (not `-e`, so later checks still run), a `mktemp -d`
sandbox when the guard needs a tree to work on, and `exit $(( fails > 0 ))`.

## The oracles are not in this repository

The shared block requires cross-validation against something that is not us.
For the filesystem formats, **that validation lives in the driver repositories
and only there** — `rust-fs-ntfs` against Windows `chkdsk`, `rust-fs-ext4`
against the Linux-side reference validator, and so on. The Swift here is a thin
shim over their C ABIs; adding a fixture-based "does ext4 parse" test to this
repository would test our own reading of our own bytes, which is the exact
self-consistency trap that clause is about.

What this repository can be validated against is **Apple's frameworks and the
build system**: FSKit and File Provider mounting a real volume in Finder, and
`project.pbxproj` read as data rather than assumed. `scripts/tests/` is mostly
the second kind — `the-agent-is-a-target.sh` parses the Xcode project to prove
the XPC helper is a target, is unsandboxed, is embedded where launchd's plist
expects it, and that the two hand-copied `DJAgentProtocol.swift` files still
agree. That last one is a compile-clean, run-time-fatal mismatch, which is
precisely the class a text guard can catch and a build cannot.

## Building

The app does not build from a bare checkout. The Xcode project builds only
Swift and C and links the archives in `lib/`, so they are built first. Every
step is a task in `chores.yml`; there is no Makefile, and
`scripts/tests/no-makefile.sh` fails if one comes back or an instruction
tells anyone to run make:

```sh
chore vendor:bundles      # scripts/build-bundles.sh: one Rust staticlib +
                          # headers per filesystem, into lib/bundle_<fs>/
chore vendor:networkfs    # per-driver Go static libs + libnetworkfs.a,
                          # into lib/go-networkfs/
chore vendor              # both
chore build               # vendor, then xcodebuild the app, Debug
chore installable         # scripts/build-installable.sh: signed Release app
chore install:user        # ... into ~/Applications
chore install:system      # ... into /Applications (sudo only for a non-admin account)
```

Without `vendor:bundles` the Xcode build fails with `'fs_<fs>.h' file not
found`: the FSKit targets include those headers through
`HEADER_SEARCH_PATHS`.

The Rust drivers are **not checked out** for a normal build — each
`rust-bundles/dj-<fs>-bundle` depends on published crates.io versions.
`go-networkfs` *is* a sibling checkout beside this repository, cloned at the
ref `SIBLING_PINS.txt` names. `scripts/sibling-build.sh` builds a sibling from
its checkout when that is on a clean `main`, and otherwise from a throwaway
worktree of the pinned ref, so a developer's branch cannot reach the app's
binary. A dirty `main` stops the build rather than guessing.

`scripts/check-bundle-floors.sh` runs first in CI and needs nothing but the
checkout. It exists because a lockfile can be internally consistent and still
pin a version nobody has verified — `am-fs-core` sat six releases behind for
eight releases, missing a silent-wrong-bytes fix (diskjockey#90), and the four
image-container crates sat one and two breaking releases behind, missing a
vmdk write that lost data while reporting success (diskjockey#277). It holds
each bundle to one resolution of each crate, at or above a floor written in
the script with the fix that set it.

## What gates a merge

Four required contexts on `main`, and they are **declared** in `.github-guard`
rather than discovered: `Build & Test`, `Library tests`, `Shell scripts`, and
`ci-ok`, the always-run aggregate that `needs:` the other three and fails on a
failed, cancelled or skipped leg. Discovery requires checks by job name, which
drifts silently as jobs are renamed or added; a list nobody reviews is a
residue, not a decision. The legs stay required beside the aggregate, so each
must still report success under its own name whatever `ci-ok` believes.

`ci.yml` is the only workflow that gates a `pull_request`. `release.yml` is tag-
and dispatch-driven, so its checks can never report on a PR and **must never be
required** — a required check that never reports is a permanent block, not a
gate. `cli-pipe.yml` (`CLI pipe`) runs on a schedule, on dispatch and only on
the pull requests that change it, and tests other repositories' releases, so
`.github-guard` declares it `advisory`.

Two things worth knowing before you read a green tick here:

- CI runs on **every** pull request, not only those targeting `main`. It
  carried `branches: [main]` once, and a PR based on another branch then got no
  run at all — while `gh pr view` called it `CLEAN`, because a PR with no
  checks has no failing checks. Stacked branches are how work arrives here.
- Judging mergeability from check **conclusions** is unreliable: an in-progress
  `CheckRun` reports its conclusion as an empty string, and a `StatusContext`
  has no conclusion field at all. Read `mergeStateStatus` and
  `statusCheckRollup.state`.

rust-fs-core's `scripts/agents-core-check.sh` verifies the shared block above
is intact, run in place from the `../rust-fs-core` checkout: this repository
keeps no copy, as no repository in the family does (rust-fs-core#212), and the
`Shell scripts` job clones core at v0.3.17 beside the checkout first. It runs
two ways, and neither needed a new CI job: `chore check:agents-core` calls
it directly, and `scripts/tests/agents-core-check.sh` — picked up by the
existing `Shell scripts` glob — runs it against this repository's real
`AGENTS.md` and then proves it *fails* on a modified block, a missing marker, a
marker that disagrees with its content, and an absent file. A gate that cannot
fail is indistinguishable from no gate.
