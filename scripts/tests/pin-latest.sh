#!/usr/bin/env bash
# pin-latest.sh resolves each sibling's newest stable release at runtime and
# checks/updates every pin from it. Driven here against stub registries so the
# resolution rules are tested without the network:
#
#   - semver, not string, ordering (0.10.0 beats 0.9.9), stable only,
#     draft/prerelease ignored, tag prefixes honoured;
#   - a stale SIBLING_PINS entry, manifest pin, lockfile resolution or workflow
#     clone ref fails --check, naming the file and latest version;
#   - --update rewrites SIBLING_PINS.txt, Cargo.toml (preserving `=`/features),
#     Cargo.lock through cargo update, and workflow clone refs, and the result
#     passes --check;
#   - --resolve records every resolved version with its authoritative source;
#   - a registry that cannot answer fails rather than passing silently.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$REPO/scripts/pin-latest.sh"
fails=0
ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }

sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT

fixture() {
    local d="$1"
    mkdir -p "$d/scripts" "$d/rust-bundles/dj-test-bundle" "$d/.github/workflows" "$d/bin"
    cp "$SCRIPT" "$d/scripts/pin-latest.sh"
    cat > "$d/SIBLING_PINS.txt" <<'EOF'
# test pins
chore               0.9.0
go-networkfs        v0.1.5
rust-blk-probe      blk-probe-v0.2.0
fs-linux-test-harness v0.5.1
rust-fs-test        v0.9.9
EOF
    cat > "$d/rust-bundles/dj-test-bundle/Cargo.toml" <<'EOF'
[package]
name = "dj-test-bundle"
version = "0.0.0"
[dependencies]
rust-fs-core = "=0.3.17"
rust-fs-test = { version = "0.9.9", features = ["write"] }
rust-img-test = "=0.9.9"
EOF
    cat > "$d/rust-bundles/dj-test-bundle/Cargo.lock" <<'EOF'
version = 3

[[package]]
name = "rust-fs-core"
version = "0.3.17"
source = "registry+https://github.com/rust-lang/crates.io-index"

[[package]]
name = "rust-fs-test"
version = "0.9.9"
source = "registry+https://github.com/rust-lang/crates.io-index"

[[package]]
name = "rust-img-test"
version = "0.9.9"
source = "registry+https://github.com/rust-lang/crates.io-index"
EOF
    cat > "$d/.github/workflows/ci.yml" <<'EOF'
jobs:
  a:
    steps:
      - run: git clone --branch v0.3.17 https://github.com/antimatter-studios/rust-fs-core.git ../rust-fs-core
EOF

    # curl stub: crates.io answers per crate, GitHub releases per repository.
    cat > "$d/bin/curl" <<'EOF'
#!/usr/bin/env bash
url="${@: -1}"
case "$url" in
    https://crates.io/api/v1/crates/rust-fs-core)
        printf '%s' '{"crate":{"max_stable_version":"0.10.0","newest_version":"0.11.0-rc.1"}}' ;;
    https://crates.io/api/v1/crates/rust-fs-test)
        printf '%s' '{"crate":{"max_stable_version":"0.10.0"}}' ;;
    https://crates.io/api/v1/crates/rust-img-test)
        printf '%s' '{"crate":{"max_stable_version":"0.8.0"}}' ;;
    https://api.github.com/repos/antimatter-studios/chore/releases*)
        printf '%s' '[{"tag_name":"v0.10.0","draft":false,"prerelease":false},{"tag_name":"v0.9.0","draft":false,"prerelease":false},{"tag_name":"v9.0.0","draft":false,"prerelease":true}]' ;;
    https://api.github.com/repos/antimatter-studios/go-networkfs/releases*)
        printf '%s' '[{"tag_name":"v0.3.0","draft":false,"prerelease":false},{"tag_name":"v0.2.0","draft":false,"prerelease":false}]' ;;
    https://api.github.com/repos/antimatter-studios/rust-disk-partitions/releases*)
        printf '%s' '[{"tag_name":"blk-probe-v0.2.2","draft":false,"prerelease":false},{"tag_name":"v0.8.0","draft":false,"prerelease":false},{"tag_name":"blk-probe-v0.2.0","draft":false,"prerelease":false}]' ;;
    https://api.github.com/repos/antimatter-studios/fs-linux-test-harness/releases*)
        printf '%s' '[{"tag_name":"v0.16.1","draft":false,"prerelease":false},{"tag_name":"Debian VM disks","draft":false,"prerelease":false}]' ;;
    *) echo "stub curl: unexpected URL $url" >&2; exit 22 ;;
esac
EOF
    # cargo stub: implement `cargo update -p NAME --precise VER` in place.
    cat > "$d/bin/cargo" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "update -p" ] || { echo "stub cargo: unexpected $*" >&2; exit 1; }
name="$3"; [ "$4" = "--precise" ] || { echo "stub cargo: unexpected $*" >&2; exit 1; }
vers="$5"
python3 - "$name" "$vers" <<'PY'
import re, sys
name, ver = sys.argv[1:]
text = open("Cargo.lock", encoding="utf-8").read()
pat = re.compile(r'(?ms)(\[\[package\]\]\nname = "' + re.escape(name) + r'"\nversion = ")[^"]*(")')
text2, n = pat.subn(lambda m: m.group(1) + ver + m.group(2), text, count=1)
if n != 1:
    sys.exit("stub cargo: no package " + name)
open("Cargo.lock", "w", encoding="utf-8", newline="").write(text2)
PY
EOF
    chmod +x "$d/bin/curl" "$d/bin/cargo"
}

run() { # case label args...
    local case="$1"; shift
    OUT="$(cd "$sandbox/$case" && PATH="$sandbox/$case/bin:$PATH" bash scripts/pin-latest.sh "$@" 2>&1)"
    RC=$?
}

fixture "$sandbox/stale"

# --check refuses every stale pin and names the latest version.
run stale --check
if [ "$RC" -ne 0 ]; then ok "--check fails on a tree with stale pins"; else fail "--check passed a stale tree: $OUT"; fi
for want in \
    "SIBLING_PINS.txt: chore is 0.9.0, latest is 0.10.0" \
    "SIBLING_PINS.txt: go-networkfs is v0.1.5, latest is v0.3.0" \
    "SIBLING_PINS.txt: rust-blk-probe is blk-probe-v0.2.0, latest is blk-probe-v0.2.2" \
    "SIBLING_PINS.txt: fs-linux-test-harness is v0.5.1, latest is v0.16.1" \
    "SIBLING_PINS.txt: rust-fs-test is v0.9.9, latest is v0.10.0" \
    "rust-bundles/dj-test-bundle/Cargo.toml: rust-fs-core pins =0.3.17, latest is 0.10.0" \
    "rust-bundles/dj-test-bundle/Cargo.toml: rust-fs-test pins 0.9.9, latest is 0.10.0" \
    "rust-bundles/dj-test-bundle/Cargo.lock: rust-fs-core resolves 0.3.17, latest is 0.10.0" \
    ".github/workflows/ci.yml: clones rust-fs-core at v0.3.17, latest is v0.10.0" \
    "rust-fs-core"; do
    case "$OUT" in
        *"$want"*) ok "check names: $want" ;;
        *) fail "check did not report [$want]: $OUT" ;;
    esac
done
# prerelease/draft/newest_version were not chosen: 0.10.0 stable beats 0.11.0-rc.1
case "$OUT" in
    *"latest is 0.11.0-rc.1"*) fail "check selected a prerelease" ;;
    *) ok "prereleases are ignored in favour of max_stable_version" ;;
esac

# --resolve records version and source.
run stale --resolve --record "$sandbox/stale/resolved.tsv"
if [ "$RC" -eq 0 ] \
   && grep -q $'tool\tchore\t0.10.0\tgithub.com/antimatter-studios/chore/releases/v0.10.0' "$sandbox/stale/resolved.tsv" \
   && grep -q $'crate\trust-fs-core\t0.10.0\tcrates.io/rust-fs-core' "$sandbox/stale/resolved.tsv"; then
    ok "--resolve records each version with its authoritative source"
else
    fail "--resolve record wrong or failed (rc=$RC): $(cat "$sandbox/stale/resolved.tsv" 2>/dev/null)"
fi

# --update brings everything to latest deterministically, then --check passes.
run stale --update
if [ "$RC" -eq 0 ]; then ok "--update succeeds"; else fail "--update failed (rc=$RC): $OUT"; fi
if grep -q '^chore  *0\.10\.0$' "$sandbox/stale/SIBLING_PINS.txt" \
   && grep -q '^go-networkfs  *v0\.3\.0$' "$sandbox/stale/SIBLING_PINS.txt" \
   && grep -q '^rust-blk-probe  *blk-probe-v0\.2\.2$' "$sandbox/stale/SIBLING_PINS.txt" \
   && grep -q '^fs-linux-test-harness v0\.16\.1$' "$sandbox/stale/SIBLING_PINS.txt" \
   && grep -q '^rust-fs-test  *v0\.10\.0$' "$sandbox/stale/SIBLING_PINS.txt"; then
    ok "--update rewrites SIBLING_PINS.txt values and keeps its layout"
else
    fail "--update SIBLING_PINS.txt is wrong: $(cat "$sandbox/stale/SIBLING_PINS.txt")"
fi
if grep -q '^rust-fs-core = "=0.10.0"$' "$sandbox/stale/rust-bundles/dj-test-bundle/Cargo.toml" \
   && grep -q '^rust-fs-test = { version = "0.10.0", features = \["write"\] }$' "$sandbox/stale/rust-bundles/dj-test-bundle/Cargo.toml" \
   && grep -q '^rust-img-test = "=0.8.0"$' "$sandbox/stale/rust-bundles/dj-test-bundle/Cargo.toml"; then
    ok "--update rewrites manifest pins, preserving exact constraints and features"
else
    fail "--update manifest is wrong: $(cat "$sandbox/stale/rust-bundles/dj-test-bundle/Cargo.toml")"
fi
if awk '/^name = "rust-fs-core"$/{getline; if ($0 == "version = \"0.10.0\"") ok=1} /^name = "rust-img-test"$/{getline; if ($0 == "version = \"0.8.0\"") ok=ok+1} END{exit !(ok==2)}' "$sandbox/stale/rust-bundles/dj-test-bundle/Cargo.lock"; then
    ok "--update resolves Cargo.lock through cargo update"
else
    fail "--update lockfile is wrong: $(cat "$sandbox/stale/rust-bundles/dj-test-bundle/Cargo.lock")"
fi
if grep -q 'rust-fs-core.git' "$sandbox/stale/.github/workflows/ci.yml" \
   && grep -q -- '--branch v0.10.0 https://github.com/antimatter-studios/rust-fs-core.git' "$sandbox/stale/.github/workflows/ci.yml"; then
    ok "--update rewrites literal rust-fs-core clone refs in workflows"
else
    fail "--update workflow ref is wrong: $(cat "$sandbox/stale/.github/workflows/ci.yml")"
fi
run stale --check
if [ "$RC" -eq 0 ] && [[ "$OUT" == *"all"*"pins name the latest released version"* ]]; then
    ok "--check passes after --update"
else
    fail "--check failed after --update (rc=$RC): $OUT"
fi
# A second update is a no-op: determinism.
cp "$sandbox/stale/SIBLING_PINS.txt" "$sandbox/before.txt"
cp "$sandbox/stale/rust-bundles/dj-test-bundle/Cargo.toml" "$sandbox/before.toml"
run stale --update
if cmp -s "$sandbox/before.txt" "$sandbox/stale/SIBLING_PINS.txt" \
   && cmp -s "$sandbox/before.toml" "$sandbox/stale/rust-bundles/dj-test-bundle/Cargo.toml"; then
    ok "--update is deterministic: a second run changes nothing"
else
    fail "a second --update changed files"
fi

# A registry that cannot answer is a failure, never a pass.
fixture "$sandbox/broken"
cat > "$sandbox/broken/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "registry down" >&2
exit 22
EOF
chmod +x "$sandbox/broken/bin/curl"
run broken --check
if [ "$RC" -ne 0 ] && [[ "$OUT" == *"could not resolve latest"* ]]; then
    ok "an unreachable registry fails --check naming what could not be resolved"
else
    fail "unreachable registry was not refused by name (rc=$RC): $OUT"
fi

echo
if [ "$fails" -eq 0 ]; then
    echo "pin-latest: all checks passed"
else
    echo "pin-latest: $fails check(s) failed" >&2
fi
exit "$((fails > 0))"
