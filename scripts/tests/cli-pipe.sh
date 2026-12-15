#!/usr/bin/env bash
#
# cli-pipe.sh — the CLI pipe test is wired, refuses what it cannot verify, and
# fails rather than skips when a tool is missing (#292).
#
# scripts/cli-pipe.sh itself needs macOS, the released tools and the image
# tools, so it runs in the CLI pipe workflow, not here. What this job CAN
# prove, with nothing installed:
#
#   1. chore test:cli-pipe runs the script, through quiet-run.sh with the
#      budget chores.yml's table records, and the workflow runs it on a
#      schedule and on dispatch, keeps tmp/logs/ whatever the result, and is
#      declared advisory — never required, since it tests other repositories'
#      releases; a third leg proves it and the capability-matrix guard on
#      GitHub's ubuntu-24.04-arm runner inside a Debian 13 (trixie) arm64
#      container (owner decision 2026-12-29, #612);
#   2. a run with the tools missing FAILS, before any leg, naming every one of
#      ours with its release, and a brew install line only where the design
#      document says a formula exists (#571): nothing skips;
#   3. the installer, run for real against a stub `gh` and `uname`, verifies
#      each tarball's attestation against the workflow that signs it
#      (rust-fs-core's release-cli.yml, or the one the script's STREAMS table
#      names), takes blk.probe from rust-disk-partitions' newest blk-probe-v
#      release, and refuses — linking nothing — a tarball whose attestation
#      does not verify, whose .sha256 disagrees, or that lacks a tool, and
#      names the issue tracking every release it is still waiting for;
#   4. the pairs #296 asks for are in the script's tables — ext4 both ways,
#      XFS and EROFS into ext4, Btrfs into NTFS — with the floor counting
#      them, and a Linux leg runs it beside the macOS one, with the oracles
#      only Linux has (xfsprogs, btrfs-progs, ntfs-3g);
#   5. the not_found check (#532), its function run against stub tools: a
#      missing-path error whose JSON carries "kind": "not_found" passes, and
#      one with no kind (a released fs.ext4 v0.8.0's, byte for byte), another
#      kind, malformed or empty stderr, bytes on stdout or exit 0 each fail;
#      ls, stat, read and export are each asked (#616), so a tool that gets
#      one verb wrong fails naming it, as does an export that leaves a file;
#      and every tool the raw disk's probe routes to is put through it;
#   6. the refused namespace operations (#414), its function run against
#      stub tools: mkdir of an existing name and rmdir of a non-empty
#      directory both exit 4 and leave the image byte-identical, while a
#      driver exiting 1, 2 or 3 fails the check, as does exit 4 that
#      changed the image; and the raw leg runs it for every writable
#      fs.<fs> in the layout, never for a read-only one.
#
#   bash scripts/tests/cli-pipe.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$REPO/scripts/cli-pipe.sh"
WORKFLOW="$REPO/.github/workflows/cli-pipe.yml"
fails=0
ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT

command -v ruby >/dev/null 2>&1 || { echo "cli-pipe: ruby is required to parse the workflow" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "cli-pipe: jq is required to run the not_found check" >&2; exit 1; }

# table NAME — the rows of one of the script's quoted tables (TOOLS, PAIRS,
# LAYOUT, AWAITING), quotes and blank lines dropped.
table() {
    awk -v name="$1" -v q="'" '
        index($0, name "=" q) == 1 { on = 1; $0 = substr($0, length(name) + 3) }
        on { end = (substr($0, length($0)) == q); gsub(q, ""); if (NF) print; if (end) exit }' "$SCRIPT"
}
# TOOLS rows are "repository prefix on tools...", where `on` is all or linux.
tools_on() { table TOOLS | awk -v p="$1" '$3 == "all" || $3 == p { for (i = 4; i <= NF; i++) print $i }' | sort -u; }
repos_on() { table TOOLS | awk -v p="$1" '$3 == "all" || $3 == p { print $1 }'; }
repo_of()  { table TOOLS | awk -v t="$1" '{ for (i = 4; i <= NF; i++) if ($i == t) { print $1; exit } }'; }
prefix_of() { table TOOLS | awk -v t="$1" '{ for (i = 4; i <= NF; i++) if ($i == t) { print $2; exit } }'; }
# signer_of REPO — the workflow whose attestation a release of REPO carries:
# rust-fs-core's shared release-cli.yml, unless the script's STREAMS table
# names another workflow for REPO's tarballs.
signer_of() {
    local workflow
    workflow="$(table STREAMS | awk -v r="$1" '$1 == r { print $3 }')"
    if [ -n "$workflow" ]; then echo "$1/$workflow"
    else echo "antimatter-studios/rust-fs-core/.github/workflows/release-cli.yml"; fi
}

case "$(uname -s)" in Darwin) here=darwin ;; *) here=linux ;; esac

# The tools the script needs from releases on this host, read from its table.
ours="$(tools_on "$here")"
n_ours="$(printf '%s\n' "$ours" | grep -c .)"
[ "$n_ours" -ge 8 ] && ok "the script names $n_ours released tools for $here" \
    || fail "could not read the released tools from $SCRIPT's TOOLS table (got $n_ours)"

# ------------------------------------------------- 0. the repositories' names
# Every repository is antimatter-studios', and a release names its tarballs
# after the repository: the am-* prefixes and christhomas/ paths of before the
# rename find no asset at all (the CLI pipe run of 2026-10-06). The exception
# is a repository in the STREAMS table: it releases more than one thing, so a
# tarball there is named after the thing, not the repository.
renamed=0
while read -r repo prefix _; do
    [ -n "$repo" ] || continue
    if [ "${repo%%/*}" = antimatter-studios ] && { [ "$prefix" = "${repo#*/}" ] || table STREAMS | grep -q "^$repo "; }; then renamed=$((renamed + 1))
    else fail "TOOLS row $repo $prefix: the repository must be antimatter-studios', and its tarballs are named after it"; fi
done < <(table TOOLS)
[ "$renamed" -gt 0 ] && [ "$renamed" = "$(table TOOLS | grep -c .)" ] \
    && ok "all $renamed TOOLS rows are antimatter-studios repositories whose tarballs carry the repository's name, or are in STREAMS"

# --------------------------------------------------------------- 1. wiring
ruby -ryaml -e '
    d = YAML.safe_load(File.read(ARGV[0]), aliases: true)
    t = (d["tasks"] || {})["test:cli-pipe"] or exit 1
    exit(Array(t["cmds"]).any? { |c| c.to_s.include?("scripts/cli-pipe.sh") } ? 0 : 1)
' "$REPO/chores.yml" 2>/dev/null \
    && ok "chore test:cli-pipe runs scripts/cli-pipe.sh" \
    || fail "chores.yml has no test:cli-pipe task running scripts/cli-pipe.sh"

if out="$(ruby -ryaml -e '
    d = YAML.safe_load(File.read(ARGV[0]), aliases: true)
    on = d.key?("on") ? d["on"] : d[true]
    on = { on => nil } if on.is_a?(String)
    on = on.to_h { |e| [e, nil] } if on.is_a?(Array)
    bad = []
    bad << "no schedule" unless on.key?("schedule")
    bad << "no workflow_dispatch" unless on.key?("workflow_dispatch")
    jobs = (d["jobs"] || {}).values.select { |j| (j["steps"] || []).any? { |s| s["run"].to_s.include?("scripts/cli-pipe.sh") } }
    { "macos" => "CLI pipe", "ubuntu" => "CLI pipe (Linux)" }.each do |os, name|
      job = jobs.find { |j| j["name"] == name }
      if job.nil?
        bad << "no #{os} job named #{name} runs scripts/cli-pipe.sh"
        next
      end
      bad << "no timeout-minutes on the #{os} job" unless job["timeout-minutes"]
      bad << "the #{os} job does not upload tmp/logs/ with if: always()" unless (job["steps"] || []).any? { |s|
        s["uses"].to_s.include?("actions/upload-artifact") &&
          s["if"].to_s.gsub(/\s/, "") =~ /\A(\$\{\{)?always\(\)(\}\})?\z/ &&
          s.fetch("with", {})["path"].to_s.lines.map(&:strip).include?("tmp/logs/") }
      if os == "ubuntu"
        runs = (job["steps"] || []).map { |s| s["run"].to_s }.join("\n")
        %w[xfsprogs btrfs-progs ntfs-3g e2fsprogs].each { |pkg|
          bad << "the Linux job does not install #{pkg}" unless runs =~ /apt-get install[^\n]*\b#{Regexp.escape(pkg)}\b/ }
      end
    end
    arm = (d["jobs"] || {})["cli-pipe-debian-13-arm64"]
    if arm.nil?
      bad << "no cli-pipe-debian-13-arm64 job runs the Debian 13 aarch64 proof"
    else
      bad << "the Debian 13 arm64 job is named #{arm["name"].inspect}, not CLI pipe (Debian 13 arm64)" unless arm["name"] == "CLI pipe (Debian 13 arm64)"
      bad << "the Debian 13 arm64 job runs on #{arm["runs-on"].inspect}, not ubuntu-24.04-arm" unless arm["runs-on"].to_s == "ubuntu-24.04-arm"
      bad << "no timeout-minutes on the Debian 13 arm64 job" unless arm["timeout-minutes"]
      img = arm["container"].is_a?(Hash) ? arm["container"]["image"].to_s : arm["container"].to_s
      bad << "the Debian 13 arm64 job does not use a Debian 13 container: #{img.inspect}" unless img == "debian:trixie"
      runs = (arm["steps"] || []).map { |s| s["run"].to_s }.join("\n")
      bad << "the Debian 13 arm64 job does not assert Debian 13 aarch64" unless runs.include?("VERSION_ID") && runs.include?("aarch64")
      %w[xfsprogs btrfs-progs ntfs-3g e2fsprogs erofs-utils jq].each do |pkg|
        bad << "the Debian 13 arm64 job does not install #{pkg}" unless runs =~ /apt-get install[^\n]*\b#{Regexp.escape(pkg)}\b/
      end
      bad << "the Debian 13 arm64 job does not run scripts/tests/cli-capability-matrix.sh" unless runs.include?("scripts/tests/cli-capability-matrix.sh")
      bad << "the Debian 13 arm64 job does not run scripts/cli-pipe.sh" unless runs.include?("scripts/cli-pipe.sh")
      bad << "the Debian 13 arm64 job does not upload tmp/logs/ with if: always()" unless (arm["steps"] || []).any? { |s|
        s["uses"].to_s.include?("actions/upload-artifact") &&
          s["if"].to_s.gsub(/\s/, "") =~ /\A(\$\{\{)?always\(\)(\}\})?\z/ &&
          s.fetch("with", {})["path"].to_s.lines.map(&:strip).include?("tmp/logs/") }
    end
    names = jobs.map { |j| j["name"] }
    bad << "two jobs share a name: #{names.inspect}" unless names.uniq.size == names.size
    puts bad.join("; ")
    exit(bad.empty? ? 0 : 1)
' "$WORKFLOW" 2>&1)"; then
    ok "the workflow runs it on macOS, Linux and Debian 13 arm64, on a schedule and on dispatch, bounded, keeping tmp/logs/"
else
    fail "cli-pipe.yml: ${out:-could not be read}"
fi

# The matrix is independently runnable, even when the pipe smoke tests fail.
if out="$(ruby -ryaml - "$WORKFLOW" "$REPO/scripts/cli-capability-matrix.sh" 2>&1 <<'RUBY'
    workflow = YAML.safe_load(File.read(ARGV[0]))
    paths = (workflow["on"] || workflow[true]).dig("pull_request", "paths") || []
    bad = []
    %w[scripts/cli-capability-matrix.sh scripts/cli-capability-rows.awk
       scripts/install-cli-capabilities.sh scripts/*-capability-fixture.sh
       scripts/oracles/bcachefs-capability-setup.sh fs-linux-test-harness-cli-capabilities.toml
       scripts/quiet-run.sh docs/constellation/cli-capability-matrix.tsv SIBLING_PINS.txt].each do |path|
      bad << "missing pull-request path #{path}" unless paths.include?(path)
    end
    job = workflow.fetch("jobs", {}).fetch("cli-capabilities-linux", {})
    unless job["runs-on"] == "ubuntu-24.04" && !job.key?("needs") && !job.key?("if") && !job["continue-on-error"]
      bad << "matrix must run independently on Linux x86_64 with failures visible"
    end
    steps = job.fetch("steps", [])
    runs = steps.map { |step| step["run"].to_s }.join("\n")
    unless runs.include?("for fs in ext4 ntfs xfs btrfs erofs squashfs;") && runs.include?("scripts/$fs-capability-fixture.sh")
      bad << "missing independent seed builders for the six host filesystems"
    end
    %w[e2fsprogs ntfs-3g xfsprogs btrfs-progs erofs-utils squashfs-tools attr jq].each do |pkg|
      bad << "missing reference tool package #{pkg}" unless runs.match?(/apt-get install[^\n]*\b#{Regexp.escape(pkg)}\b/)
    end
    unless runs.include?("bcachefs-capability-fixture.sh") && runs.include?("--kernel")
      bad << "bcachefs must build and verify a kernel-mounted fixture"
    end
    command = "bash scripts/cli-capability-matrix.sh --published docs/constellation/cli-capability-matrix.tsv --images tmp/capability-images"
    unless steps.any? { |step| step["run"] == command && !step.key?("if") && !step["continue-on-error"] }
      bad << "missing unconditional published matrix replay"
    end
    unless steps.any? { |step| step["uses"].to_s.start_with?("actions/upload-artifact@") &&
      step["if"] == "always()" && step.dig("with", "path").to_s.lines.map(&:strip).include?("tmp/logs/") }
      bad << "matrix job must keep tmp/logs/ on failure"
    end
    executor = File.read(ARGV[1])
    unless executor.match?(/"\$ROOT\/scripts\/quiet-run\.sh"[^\n]* cli-capability-matrix [1-9][0-9]* [1-9][0-9]* --/)
      bad << "matrix executor must use quiet-run.sh with an output budget"
    end
    puts bad
    exit(bad.empty? ? 0 : 1)
RUBY
)"; then
    ok "the Linux job runs the published capability matrix with reference fixtures, a budget and retained logs"
else
    fail "cli-pipe.yml matrix wiring: ${out:-could not be read}"
fi

# The run is budgeted like a tier, and chores.yml's table records the numbers.
budget="$(grep -oE 'quiet-run\.sh.* cli-pipe [0-9]+ [0-9]+ --' "$SCRIPT" | head -1 | awk '{for (i = 1; i <= NF; i++) if ($i == "cli-pipe") { print $(i + 1), $(i + 2); exit }}')"
row="$(grep -E '^#[[:space:]]+cli-pipe[[:space:]]+[0-9]+[[:space:]]+[0-9]+' "$REPO/chores.yml" | head -1 | awk '{print $3, $4}')"
if [ -n "$budget" ] && [ "$row" = "$budget" ]; then ok "it runs through quiet-run.sh with budget $budget, as chores.yml's table records"
else fail "chores.yml's cli-pipe row says '${row:-nothing}' where the script enforces '${budget:-nothing}'"; fi

required="$(git config -f "$REPO/.github-guard" --get-all checks.required 2>/dev/null)"
advisory="$(git config -f "$REPO/.github-guard" --get-all checks.advisory 2>/dev/null)"
for name in 'CLI pipe' 'CLI pipe (Linux)' 'CLI pipe (Debian 13 arm64)' 'CLI capabilities (Linux)'; do
    if printf '%s\n' "$required" | grep -qxF "$name"; then
        fail "$name is a required check, but it tests other repositories' releases"
    elif printf '%s\n' "$advisory" | grep -qxF "$name"; then
        ok ".github-guard declares $name advisory, not required"
    else
        fail ".github-guard does not declare $name at all"
    fi
done

# --------------------------------------------- 2. missing tools fail, named
# PATH has nothing of ours on it: only the system's own directories.
out="$(cd "$REPO" && PATH=/usr/bin:/bin CLI_PIPE_DIR="$sandbox/state-missing" QUIET_LOG_DIR="$sandbox/logs-missing" \
    bash "$SCRIPT" --no-install 2>&1)"; rc=$?
log="$sandbox/logs-missing/cli-pipe.log"
if [ "$rc" != 0 ]; then ok "a run with the tools missing fails (exit $rc)"
else fail "a run with none of the released tools on PATH passed: $out"; fi
# Which tools have no Homebrew formula is read from the design document's
# distribution table (#571), not from the script: a tool there whose formula
# column says "none" must be named with its release ONLY. Advice to brew
# install a formula that does not exist sends the reader to an error.
no_formula="$(awk -F'|' '/^\| [a-z0-9-]+ \|/ {
        f = $5; gsub(/^ +| +$/, "", f)
        if (f !~ /^none/) next
        s = $3
        while (match(s, /`[^`]+`/)) { print substr(s, RSTART + 1, RLENGTH - 2); s = substr(s, RSTART + RLENGTH) }
    }' "$REPO/docs/cli-tooling-design.md" | sort -u)"
printf '%s\n' "$no_formula" | grep -qxF blk.probe \
    && ok "docs/cli-tooling-design.md's distribution table names blk.probe as having no formula" \
    || fail "docs/cli-tooling-design.md's distribution table names no tool without a formula; expected blk.probe"
named=0
for tool in $ours; do
    repo="$(repo_of "$tool")"
    line="$(grep -F "MISSING $tool " "$log" 2>/dev/null)"
    if ! printf '%s\n' "$line" | grep -qF "MISSING $tool — from $repo's release"; then
        fail "the missing $tool is not named with $repo's release"
    elif printf '%s\n' "$no_formula" | grep -qxF "$tool"; then
        if printf '%s\n' "$line" | grep -qi 'brew'; then
            fail "the missing $tool is given brew advice, but it has no formula: $line"
        else named=$((named + 1)); fi
    elif ! printf '%s\n' "$line" | grep -qF "brew install antimatter-studios/tap/$(prefix_of "$tool")"; then
        fail "the missing $tool is not named with its brew install line"
    else named=$((named + 1)); fi
done
[ "$named" = "$n_ours" ] && ok "each of the $named missing tools is named with its release, and a brew install line only where a formula exists"
if grep -qE '^ok ' "$log" 2>/dev/null; then fail "a leg reported ok with its tools missing"
else ok "no leg runs, or reports ok, before every tool is present"; fi
printf '%s\n' "$out" | grep -q 'MISSING blk.probe' \
    && ok "and the verdict on the terminal names them, not just the log" \
    || fail "the terminal verdict does not name the missing tools: $out"

# ------------------------------------------------- 3. the installer refuses
stub="$sandbox/stub"
mkdir -p "$stub"
# uname: the platform is $STUB_OS/$STUB_ARCH, Darwin/arm64 unless set.
cat > "$stub/uname" <<'EOF'
#!/bin/sh
case "$1" in -m) echo "${STUB_ARCH:-arm64}" ;; *) echo "${STUB_OS:-Darwin}" ;; esac
EOF
# gh: `release view` answers v1.2.3; `release list` answers tags of two
# streams, in no particular order, or only the library's when
# STUB_NOSTREAM is set; `release download` builds the asked-for
# tarball with every tool but $STUB_DROP, has no asset at all for the
# repository $STUB_NOASSET, and a .sha256 only when STUB_SHA is set (to "bad"
# or "good"); `attestation verify` exits $STUB_ATTEST.
cat > "$stub/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$STUB_LOG"
case "$1 $2" in
    "release view") echo v1.2.3; exit 0 ;;
    "release list")
        echo v9.9.9
        [ -n "${STUB_NOSTREAM:-}" ] && exit 0
        printf '%s\n' blk-probe-v1.9.0 blk-probe-v1.10.0 blk-probe-v1.2.0
        exit 0 ;;
    "release download")
        shift 3; pattern="" dir="." repo=""
        while [ $# -gt 0 ]; do
            case "$1" in --pattern) pattern="$2"; shift ;; --dir) dir="$2"; shift ;; --repo) repo="$2"; shift ;; esac
            shift
        done
        [ "$repo" != "${STUB_NOASSET:-}" ] || exit 1
        case "$pattern" in
            *.sha256)
                [ -n "${STUB_SHA:-}" ] || exit 1
                asset="${pattern%.sha256}"
                if [ "$STUB_SHA" = good ]; then
                    (sha256sum "$dir/$asset" 2>/dev/null || shasum -a 256 "$dir/$asset") | awk '{print $1}' > "$dir/$pattern"
                else
                    echo 0000000000000000000000000000000000000000000000000000000000000000 > "$dir/$pattern"
                fi ;;
            *)
                t="$(mktemp -d)"; mkdir -p "$t/bin"
                for tool in $STUB_TOOLS; do
                    [ "$tool" = "${STUB_DROP:-}" ] && continue
                    printf '#!/bin/sh\nexit 1\n' > "$t/bin/$tool"; chmod +x "$t/bin/$tool"
                done
                tar -C "$t" -czf "$dir/$pattern" bin; rm -rf "$t" ;;
        esac ;;
    "attestation verify") exit "${STUB_ATTEST:-0}" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$stub/uname" "$stub/gh"

# install CASE [VAR=value...] — run the script (installing) against the stubs.
install() {
    local case="$1"; shift
    STATE="$sandbox/state-$case"
    : > "$sandbox/gh-$case.log"
    OUT="$(cd "$REPO" && env PATH="$stub:/usr/bin:/bin" STUB_LOG="$sandbox/gh-$case.log" STUB_TOOLS="$(tools_on linux)" \
        CLI_PIPE_DIR="$STATE" QUIET_LOG_DIR="$sandbox/logs-$case" "$@" bash "$SCRIPT" 2>&1)"; RC=$?
    LOG="$sandbox/logs-$case/cli-pipe.log"
    LINKED="$(find "$STATE/tools/bin" -mindepth 1 2>/dev/null | wc -l | tr -d ' ')"
}

# One clean install per platform: each installs that platform's tarballs of
# exactly the repositories its legs use.
for plat in darwin:Darwin:arm64:darwin:darwin-arm64 linux:Linux:x86_64:linux:linux-x86_64 linux-arm64:Linux:aarch64:linux:linux-arm64; do
    IFS=: read -r name os arch p label <<< "$plat"
    install "good-$name" STUB_ATTEST=0 STUB_OS="$os" STUB_ARCH="$arch"
    want_repos="$(repos_on "$p" | grep -c .)" want_tools="$(tools_on "$p" | grep -c .)"
    installed="$(grep -c '^installed .* attestation verified$' "$LOG" 2>/dev/null)"
    [ "$installed" = "$want_repos" ] && [ "$LINKED" = "$want_tools" ] \
        && ok "$name: verified releases install: $installed repositories, $LINKED tools linked" \
        || fail "$name: a clean install recorded $installed of $want_repos repositories and linked $LINKED of $want_tools tools: $(head -5 "$LOG" 2>/dev/null)"
    other="$(grep 'release download' "$sandbox/gh-good-$name.log" | grep -v -- "-$label.tar.gz" | head -1)"
    [ -z "$other" ] && ok "$name: every tarball asked for is the $label one" \
        || fail "$name: the installer asked for another platform's tarball: $other"
    signed=0
    while read -r repo; do
        signer="$(signer_of "$repo")"
        grep "attestation verify" "$sandbox/gh-good-$name.log" | grep -F -- "--repo $repo " | grep -qF -- "--signer-workflow $signer" \
            && signed=$((signed + 1)) || fail "$name: $repo's tarball was not verified against $signer, the workflow that signs it"
    done < <(repos_on "$p")
    [ "$signed" = "$want_repos" ] && ok "$name: each tarball's attestation is checked against the workflow that signs it"
    # blk.probe is written out here rather than read from the script's tables:
    # this is the claim that it comes from where it now lives.
    grep -qF "release download blk-probe-v1.10.0 --repo antimatter-studios/rust-disk-partitions --pattern rust-blk-probe-1.10.0-$label.tar.gz" "$sandbox/gh-good-$name.log" \
        && ok "$name: blk.probe's tarball is the newest blk-probe-v release of rust-disk-partitions" \
        || fail "$name: blk.probe's tarball is not rust-blk-probe-1.10.0-$label.tar.gz from rust-disk-partitions' blk-probe-v1.10.0: $(grep -F 'rust-blk-probe-' "$sandbox/gh-good-$name.log" | head -1)"
    grep "attestation verify" "$sandbox/gh-good-$name.log" | grep -F -- "--repo antimatter-studios/rust-disk-partitions " \
        | grep -qF -- "--signer-workflow antimatter-studios/rust-disk-partitions/.github/workflows/release-blk-probe.yml" \
        && ok "$name: blk.probe's attestation is checked against release-blk-probe.yml" \
        || fail "$name: blk.probe's attestation is not checked against rust-disk-partitions' release-blk-probe.yml"
done

install unattested STUB_ATTEST=1
case "$RC:$OUT" in
    0:*) fail "a tarball whose attestation does not verify was accepted" ;;
    *"refusing it"*) [ "$LINKED" = 0 ] && ok "a tarball whose attestation does not verify is refused, and nothing is linked" \
                      || fail "an unattested tarball was refused, but $LINKED tool(s) were linked" ;;
    *) fail "an unattested tarball was refused without saying so: $OUT" ;;
esac

install badsum STUB_SHA=bad
case "$RC:$OUT" in
    0:*) fail "a tarball whose .sha256 disagrees was accepted" ;;
    *"but its .sha256 says"*) [ "$LINKED" = 0 ] && ok "a tarball whose published .sha256 disagrees is refused, and nothing is linked" \
                               || fail "a bad checksum was refused, but $LINKED tool(s) were linked" ;;
    *) fail "a bad checksum was refused without saying so: $OUT" ;;
esac

install short STUB_DROP=fs.ntfs
case "$RC:$OUT" in
    0:*) fail "a tarball without bin/fs.ntfs was accepted" ;;
    *"has no bin/fs.ntfs"*) ok "a tarball without one of its tools is refused, naming it" ;;
    *) fail "a tarball without bin/fs.ntfs was refused without naming it: $OUT" ;;
esac

# rust-disk-partitions' latest release is its library's. With no blk-probe-v
# tag to take, the installer must refuse rather than fall back to that one.
install nostream STUB_NOSTREAM=1
case "$RC:$OUT" in
    0:*) fail "a repository with no blk-probe-v release was accepted" ;;
    *"antimatter-studios/rust-disk-partitions has no release"*)
        grep -q 'release download .* --repo antimatter-studios/rust-disk-partitions' "$sandbox/gh-nostream.log" \
            && fail "with no blk-probe-v release, the installer still downloaded from rust-disk-partitions" \
            || ok "a repository with no blk-probe-v release is refused, and its library release is not taken instead" ;;
    *) fail "a repository with no blk-probe-v release was refused without saying so: $OUT" ;;
esac

# A release that is still to come is named with the issue tracking it, and
# every one of them in the same run, not only the first the loop met.
# The rows are given to the script here, because no release is outstanding
# when every one the script needs has landed.
awaiting_rows='antimatter-studios/rust-fs-ext4     all    a release with fs.ext4, antimatter-studios/rust-fs-ext4#9001
antimatter-studios/rust-fs-btrfs    all    a release with tarballs, antimatter-studios/rust-fs-btrfs#9002'
install awaited STUB_OS=Linux STUB_ARCH=x86_64 STUB_DROP=fs.ext4 STUB_NOASSET=antimatter-studios/rust-fs-btrfs \
    CLI_PIPE_AWAITING="$awaiting_rows"
case "$RC:$OUT" in
    0:*) fail "a run with fs.ext4 and the Btrfs tarball missing passed" ;;
    *"has no bin/fs.ext4"*"antimatter-studios/rust-fs-ext4#9001"*)
        case "$OUT" in
            *"rust-fs-btrfs"*"antimatter-studios/rust-fs-btrfs#9002"*)
                ok "each release still to come is refused, every one in the same run, naming the issue that tracks it" ;;
            *) fail "the missing fs.ext4 was named, but the missing Btrfs tarball was not, with antimatter-studios/rust-fs-btrfs#9002: $OUT" ;;
        esac ;;
    *) fail "the missing fs.ext4 was not named with antimatter-studios/rust-fs-ext4#9001: $OUT" ;;
esac

# ------------------------------------------ 4. the pairs #296 asks for
for want in antimatter-studios/rust-fs-ext4:fs.ext4 antimatter-studios/rust-fs-ext4:fsck.ext4 \
            antimatter-studios/rust-fs-xfs:fs.xfs antimatter-studios/rust-fs-btrfs:fs.btrfs \
            antimatter-studios/rust-disk-partitions:blk.probe; do
    [ "$(repo_of "${want#*:}")" = "${want%%:*}" ] \
        && ok "${want#*:} is installed from ${want%%:*}'s release" \
        || fail "the TOOLS table installs no ${want#*:} from ${want%%:*}"
done
tools_on linux | grep -qx blk.probe \
    && ok "the Linux leg installs blk.probe" \
    || fail "the Linux leg does not install blk.probe, so it could probe nothing"

# PAIRS rows are "from to on". Each pair must run on Linux at least, where
# every oracle it needs is installable.
for pair in squashfs:ntfs erofs:ntfs ext4:ntfs ntfs:ext4 xfs:ext4 erofs:ext4 btrfs:ntfs; do
    from="${pair%%:*}" to="${pair#*:}"
    on="$(table PAIRS | awk -v f="$from" -v t="$to" '$1 == f && $2 == t { print $3; exit }')"
    case "$on" in
        all|linux) ok "the $from -> $to pipeline runs ($on)" ;;
        "") fail "the PAIRS table has no $from -> $to pipeline" ;;
        *) fail "the $from -> $to pipeline runs on '$on', not on Linux" ;;
    esac
done

# Every endpoint of a pair has a partition on the disk, on every platform
# the pair runs on; and each platform's floor counts every pipeline it has:
# each partition read through the raw disk and four containers, and each pair.
for p in darwin linux; do
    kinds="$(table LAYOUT | awk -v p="$p" '$6 == "all" || $6 == p { print $5 }')"
    parts="$(printf '%s\n' "$kinds" | grep -c .)"
    pairs="$(table PAIRS | awk -v p="$p" '$3 == "all" || $3 == p' | grep -c .)"
    while read -r from to _; do
        for k in "$from" "$to"; do
            printf '%s\n' "$kinds" | grep -qx "$k" || fail "$p: the $from -> $to pipeline needs a $k partition, and the $p layout has none"
        done
    done < <(table PAIRS | awk -v p="$p" '$3 == "all" || $3 == p')
    floor="$(grep -E "^FLOOR_$(printf '%s' "$p" | tr '[:lower:]' '[:upper:]')=[0-9]+" "$SCRIPT" | head -1 | cut -d= -f2)"
    need=$((parts * 5 + pairs))
    [ -n "$floor" ] && [ "$floor" -ge "$need" ] && [ "$pairs" -gt 0 ] \
        && ok "$p: the floor of $floor counts $parts partitions through 5 readers and $pairs pairs" \
        || fail "$p: the floor is '${floor:-missing}', below the $need pipelines of $parts partitions and $pairs pairs"
done

# ------------------------------------------ 5. the not_found kind (#532)
# The function itself, cut out of the script and run against stub tools, so
# the stubs exercise exactly the code the live run does.
fn="$(awk '/^missing_path_kind\(\) \{/ { on = 1 } on { print } on && /^\}/ { exit }' "$SCRIPT")"
if [ -z "$fn" ]; then
    fail "the script has no missing_path_kind function"
else
    nf="$sandbox/not-found"; mkdir -p "$nf/bin"
    # stub NAME RC STDOUT STDERR — fs.NAME prints STDOUT and STDERR, exits RC.
    stub_tool() {
        printf '#!/bin/sh\nprintf %%s %q\nprintf %%s %q >&2\nexit %s\n' "$3" "$4" "$2" > "$nf/bin/fs.$1"
        chmod +x "$nf/bin/fs.$1"
    }
    stub_tool good    1 '' '{"error": "/cli-pipe-no-such-path: not found", "code": 1, "kind": "not_found"}'
    stub_tool nokind  1 '' '{"error": "/nope: not found", "code": 1}'
    stub_tool wrong   1 '' '{"error": "/cli-pipe-no-such-path: not found", "code": 1, "kind": "io"}'
    stub_tool garbled 1 '' '{"error": "/cli-pipe-no-such-path: not found", "kind": "not_fo'
    stub_tool silent  1 '' ''
    stub_tool text    1 '' 'error: /cli-pipe-no-such-path: not found'
    stub_tool zero    0 '' '{"error": "/cli-pipe-no-such-path: not found", "code": 1, "kind": "not_found"}'
    stub_tool stdout  1 'bytes' '{"error": "/cli-pipe-no-such-path: not found", "code": 1, "kind": "not_found"}'
    # judge NAME — the function's one verdict line for fs.NAME.
    judge() {
        ( PATH="$nf/bin:$PATH" WORK="$nf"
          ok()   { printf 'ok %s\n' "$1"; }
          fail() { printf 'FAIL %s\n' "$1"; }
          why()  { :; }
          eval "$fn"
          missing_path_kind raw "fs.$1" 1048576 "$nf/disk.img" )
    }
    case "$(judge good)" in
        "ok raw: fs.good --offset 1048576 ls, stat, read, export /cli-pipe-no-such-path fail with kind not_found") ok "a missing-path error with kind not_found passes" ;;
        *) fail "a missing-path error with kind not_found did not pass: $(judge good)" ;;
    esac
    for bad in nokind:"kind 'none'" wrong:"kind 'io'" garbled:"kind 'no JSON'" silent:"kind 'none'" text:"kind 'no JSON'" zero:"exited 0" stdout:"wrote 5 bytes on stdout"; do
        name="${bad%%:*}" want="${bad#*:}" got="$(judge "${bad%%:*}")"
        case "$got" in
            "FAIL "*"$want"*) ok "fs.$name's missing-path error fails the check ($want)" ;;
            *) fail "fs.$name's missing-path error should fail with \"$want\", got: $got" ;;
        esac
    done
    # Every verb that takes a path is asked (#616). A stub is called as
    # `fs.NAME --offset N IMAGE VERB PATH [DEST]`, so $4 is the verb and $6
    # export's destination; it answers correctly except where told not to.
    good_err='{"error": "/cli-pipe-no-such-path: not found", "code": 1, "kind": "not_found"}'
    for verb in ls stat read export; do
        for how in nokind usage; do
            case "$how" in
                nokind) rc=1 bad_err='{"error": "/cli-pipe-no-such-path: not found", "code": 1}' ;;
                usage)  rc=2 bad_err='{"error": "unrecognized subcommand", "code": 2}' ;;
            esac
            printf '#!/bin/sh\n[ "$4" = %s ] && { echo %q >&2; exit %s; }\necho %q >&2\nexit 1\n' \
                "$verb" "$bad_err" "$rc" "$good_err" > "$nf/bin/fs.one"
            chmod +x "$nf/bin/fs.one"
            got="$(judge one)"
            case "$got" in
                *$'\n'*) fail "one wrong verb ($verb, $how) should give one verdict, got: $got" ;;
                "FAIL raw: fs.one --offset 1048576 $verb "*"kind 'none'"*) ok "a tool whose $verb alone is wrong ($how) fails, naming $verb" ;;
                *) fail "a tool whose $verb alone is wrong ($how) should fail naming $verb, got: $got" ;;
            esac
        done
    done
    printf '#!/bin/sh\n[ "$4" = export ] && : > "$6"\necho %q >&2\nexit 1\n' "$good_err" > "$nf/bin/fs.leaves"
    chmod +x "$nf/bin/fs.leaves"
    got="$(judge leaves)"
    case "$got" in
        "FAIL raw: fs.leaves --offset 1048576 export "*"left a file"*) ok "an export of a missing path that leaves a file fails the check" ;;
        *) fail "an export of a missing path that leaves a file should fail, got: $got" ;;
    esac
    # Wired in: the raw leg puts every tool the probe routes to through it.
    awk '/^probe_leg\(\) \{/ { on = 1 } on && /^\}/ { exit } on' "$SCRIPT" \
        | grep -qF '[ "$name" = raw ] && missing_path_kind "$name" "$tool" "$start" "$raw"' \
        && ok "the raw leg runs the not_found check for every partition's tool" \
        || fail "probe_leg does not run missing_path_kind for each tool on the raw disk"
fi


# ------------------------------------ 6. the refused namespace operations (#414)
# The function itself, cut out of the script and run against stub tools, so
# the stubs exercise exactly the code the live run does.
fn="$(awk '/^refused_namespace\(\) \{/ { on = 1 } on { print } on && /^\}/ { exit }' "$SCRIPT")"
if [ -z "$fn" ]; then
    fail "the script has no refused_namespace function"
else
    rn="$sandbox/refused"; mkdir -p "$rn/bin"
    # fs.stub answers the setup mkdir of the directory, then its child,
    # with 0, and both refusals with $STUB_RC; $STUB_TOUCH appends a byte
    # to the image on a refusal.
    cat > "$rn/bin/fs.stub" <<'EOF'
#!/bin/sh
cmd="$4"; path="$5"
case "$cmd:$path" in
    mkdir:/cli-pipe-refused)
        if [ -e "$STUB_STATE" ]; then
            [ -z "${STUB_TOUCH:-}" ] || printf x >> "$3"
            printf '{"error":"refused","code":%s}\n' "$STUB_RC" >&2
            exit "$STUB_RC"
        fi
        : > "$STUB_STATE"
        exit 0 ;;
    mkdir:/cli-pipe-refused/child) exit 0 ;;
esac
[ -z "${STUB_TOUCH:-}" ] || printf x >> "$3"
printf '{"error":"refused","code":%s}\n' "$STUB_RC" >&2
exit "$STUB_RC"
EOF
    chmod +x "$rn/bin/fs.stub"
    # judge RC [TOUCH] — the function's verdict lines for fs.stub.
    judge() {
        local rc="$1" touch="${2:-}"
        rm -f "$rn/state"
        : > "$rn/disk.img"
        ( PATH="$rn/bin:$PATH" STUB_RC="$rc" STUB_TOUCH="$touch" STUB_STATE="$rn/state" WORK="$rn"
          export STUB_RC STUB_TOUCH STUB_STATE WORK
          ok()   { printf 'ok %s\n' "$1"; }
          fail() { printf 'FAIL %s\n' "$1"; }
          why()  { :; }
          eval "$fn"
          refused_namespace raw fs.stub 1048576 "$rn/disk.img" )
    }
    got="$(judge 4)"
    case "$got" in
        *"ok raw: fs.stub --offset 1048576 mkdir /cli-pipe-refused (an existing name) exits 4 and leaves the image unchanged"*)
            case "$got" in
                *"ok raw: fs.stub --offset 1048576 rmdir /cli-pipe-refused (a directory not empty) exits 4 and leaves the image unchanged"*)
                    case "$got" in
                        *FAIL*) fail "fs.stub exiting 4 did not pass both refusal checks: $got" ;;
                        *) ok "exit 4 passes both refused namespace checks, an existing name and a non-empty directory" ;;
                    esac ;;
                *) fail "exit 4 passed mkdir but not rmdir of a non-empty directory: $got" ;;
            esac ;;
        *) fail "exit 4 did not pass mkdir of an existing name: $got" ;;
    esac
    for bad in 1 2 3; do
        got="$(judge "$bad")"
        if printf '%s\n' "$got" | grep -qF "FAIL raw: fs.stub --offset 1048576 mkdir /cli-pipe-refused (an existing name) exited $bad, not 4" \
            && printf '%s\n' "$got" | grep -qF "FAIL raw: fs.stub --offset 1048576 rmdir /cli-pipe-refused (a directory not empty) exited $bad, not 4"; then
            ok "a driver exiting $bad fails both refusal checks (not a refusal)"
        else
            fail "a driver exiting $bad did not fail both refusal checks: $got"
        fi
    done
    got="$(judge 4 touch)"
    if printf '%s\n' "$got" | grep -qF "FAIL raw: fs.stub --offset 1048576 mkdir /cli-pipe-refused exited 4 but changed the image" \
        && printf '%s\n' "$got" | grep -qF "FAIL raw: fs.stub --offset 1048576 rmdir /cli-pipe-refused exited 4 but changed the image"; then
        ok "an exit 4 that changed the image fails both refusal checks"
    else
        fail "an exit 4 that changed the image did not fail both refusal checks: $got"
    fi
    # Wired in: the raw leg runs it for every writable kind the layout
    # holds, never for a read-only format.
    wk="$(awk '/^writable_kind\(\) \{/ { on = 1 } on { print } on && /^\}/ { exit }' "$SCRIPT")"
    if [ -z "$wk" ]; then
        fail "the script has no writable_kind function"
    else
        while read -r kind; do
            [ -n "$kind" ] || continue
            if ( eval "$wk"; writable_kind "$kind" ); then can=yes; else can=no; fi
            case "$kind" in
                squashfs|erofs)
                    [ "$can" = no ] && ok "the refusal check skips read-only fs.$kind" \
                        || fail "the refusal check would run for read-only fs.$kind" ;;
                *)
                    [ "$can" = yes ] && ok "the refusal check runs for writable fs.$kind" \
                        || fail "the refusal check skips writable fs.$kind" ;;
            esac
        done < <(table LAYOUT | awk '{ print $5 }' | sort -u)
        awk '/^probe_leg\(\) \{/ { on = 1 } on && /^\}/ { exit } on' "$SCRIPT" \
            | grep -qF '[ "$name" = raw ] && writable_kind "$got_kind" && refused_namespace "$name" "$tool" "$start" "$raw"' \
            && ok "the raw leg runs the refusal check for every writable partition's tool" \
            || fail "probe_leg does not run refused_namespace for each writable tool on the raw disk"
    fi
fi
echo
if [ "$fails" -eq 0 ]; then
    echo 'cli-pipe: all checks passed'
else
    echo "cli-pipe: $fails check(s) failed" >&2
fi
exit "$((fails > 0))"
