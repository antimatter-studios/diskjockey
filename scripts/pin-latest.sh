#!/usr/bin/env bash
#
# pin-latest.sh — resolve every sibling's latest released version at runtime
# and either check or update every pin in this repository.
#
# Policy: a pin always names the latest released version of its sibling.
# Crates are resolved from crates.io (`max_stable_version`); tools released on
# GitHub (chore, go-networkfs, rust-blk-probe, fs-linux-test-harness) from the
# repository's newest stable release. Nothing here contains a version number:
# every answer comes from the registry and is recorded with the source it came
# from.
#
# Usage:
#   scripts/pin-latest.sh --check [--root DIR] [--record FILE]
#   scripts/pin-latest.sh --update [--root DIR] [--record FILE]
#   scripts/pin-latest.sh --resolve [--root DIR] [--record FILE]
#
# --check exits 1 when any pin is stale, naming the file, the pin and the
# latest version. --update rewrites SIBLING_PINS.txt, rust-bundles/*/Cargo.toml,
# rust-bundles/*/Cargo.lock (through cargo update) and literal rust-fs-core
# clone refs in .github/workflows/*.yml. --resolve only prints/records the
# resolved versions, for release workflows that must resolve at release time
# and encode the answer in the release.
set -uo pipefail

MODE=--check
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RECORD=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --check|--update|--resolve) MODE="$1"; shift ;;
        --root) [ "$#" -ge 2 ] || { echo "usage: $0 [--check|--update|--resolve] [--root DIR] [--record FILE]" >&2; exit 2; }; ROOT="$2"; shift 2 ;;
        --record) [ "$#" -ge 2 ] || { echo "usage: $0 [--check|--update|--resolve] [--root DIR] [--record FILE]" >&2; exit 2; }; RECORD="$2"; shift 2 ;;
        -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
        *) echo "pin-latest: unknown argument '$1'" >&2; exit 2 ;;
    esac
done
ROOT="$(cd "$ROOT" && pwd)"

command -v curl >/dev/null 2>&1 || { echo "pin-latest: curl is required" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "pin-latest: python3 is required" >&2; exit 2; }

declare -A LATEST=() SOURCE=() KIND=() CRATE_LATEST=() CRATE_SOURCE=()
fail=0
bad() { printf 'FAIL  %s\n' "$1" >&2; fail=1; }
ok()  { printf 'ok    %s\n' "$1"; }

# crates_latest CRATE — print the newest stable version crates.io publishes.
crates_latest() {
    local crate="$1" json
    json="$(curl -fsSL -A 'diskjockey-pin-latest' "https://crates.io/api/v1/crates/$crate")" || return 1
    printf '%s' "$json" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    c = d["crate"]
    v = c.get("max_stable_version") or c.get("max_version") or c.get("newest_version")
    if not v:
        sys.exit(1)
    print(v)
except Exception:
    sys.exit(1)
'
}

# github_latest REPO PREFIX — print the highest stable vX.Y.Z release tag in
# REPO whose name starts with PREFIX (PREFIX is "v" or "blk-probe-v").
github_latest() {
    local repo="$1" prefix="$2" json auth=()
    if [ -n "${GITHUB_TOKEN:-}" ]; then auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
    elif [ -n "${GH_TOKEN:-}" ]; then auth=(-H "Authorization: Bearer $GH_TOKEN")
    fi
    json="$(curl -fsSL -A 'diskjockey-pin-latest' "${auth[@]}" "https://api.github.com/repos/$repo/releases?per_page=100")" || return 1
    printf '%s' "$json" | PIN_PREFIX="$prefix" python3 -c '
import json, os, re, sys
prefix = os.environ["PIN_PREFIX"]
pat = re.compile("^" + re.escape(prefix) + r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$")
best = None
for release in json.load(sys.stdin):
    if release.get("draft") or release.get("prerelease"):
        continue
    tag = release.get("tag_name") or ""
    m = pat.match(tag)
    if not m:
        continue
    key = tuple(int(x) for x in m.groups())
    if best is None or key > best[0]:
        best = (key, tag)
if best is None:
    sys.exit(1)
print(best[1])
'
}

remember() { # kind name version source
    KIND["$2"]="$1"; LATEST["$2"]="$3"; SOURCE["$2"]="$4"
}

resolve_crate() {
    local crate="$1" v
    if [ -n "${CRATE_LATEST[$crate]:-}" ]; then return 0; fi
    v="$(crates_latest "$crate")" || { bad "could not resolve latest $crate from crates.io"; return 1; }
    CRATE_LATEST["$crate"]="$v"
    CRATE_SOURCE["$crate"]="crates.io/$crate"
}

# Discover every Rust dependency pinned in the bundles, every SIBLING_PINS key,
# and rust-fs-core (used by CI workflow clone refs). A pin the script does not
# know about must fail rather than be silently left stale.
pins_file="$ROOT/SIBLING_PINS.txt"
[ -f "$pins_file" ] || { echo "pin-latest: missing $pins_file" >&2; exit 2; }

mapfile -t sibling_keys < <(awk '!/^[[:space:]]*#/ && NF >= 2 { print $1 }' "$pins_file")
manifest_crates="$(awk '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*rust-[a-z0-9-]+[[:space:]]*=/ {
        line=$0; sub(/^[[:space:]]*/, "", line); sub(/[[:space:]]*=.*/, "", line); print line
    }
' "$ROOT"/rust-bundles/*/Cargo.toml 2>/dev/null | LC_ALL=C sort -u)"
crates=()
while IFS= read -r c; do [ -n "$c" ] && crates+=("$c"); done < <(printf '%s\n' "$manifest_crates" rust-fs-core | LC_ALL=C sort -u)

for c in "${crates[@]}"; do resolve_crate "$c" || true; done

for key in "${sibling_keys[@]}"; do
    case "$key" in
        chore)
            v="$(github_latest antimatter-studios/chore v)" || { bad "could not resolve latest chore release from GitHub"; continue; }
            remember tool "$key" "${v#v}" "github.com/antimatter-studios/chore/releases/$v" ;;
        go-networkfs)
            v="$(github_latest antimatter-studios/go-networkfs v)" || { bad "could not resolve latest go-networkfs release from GitHub"; continue; }
            remember tool "$key" "$v" "github.com/antimatter-studios/go-networkfs/releases/$v" ;;
        rust-blk-probe)
            v="$(github_latest antimatter-studios/rust-disk-partitions blk-probe-v)" || { bad "could not resolve latest rust-blk-probe release from GitHub"; continue; }
            remember tool "$key" "$v" "github.com/antimatter-studios/rust-disk-partitions/releases/$v" ;;
        fs-linux-test-harness)
            v="$(github_latest antimatter-studios/fs-linux-test-harness v)" || { bad "could not resolve latest fs-linux-test-harness release from GitHub"; continue; }
            remember tool "$key" "$v" "github.com/antimatter-studios/fs-linux-test-harness/releases/$v" ;;
        rust-fs-*)
            if resolve_crate "$key"; then
                v="v${CRATE_LATEST[$key]}"
                remember tool "$key" "$v" "crates.io/$key"
            fi ;;
        rust-img-*|rust-lzo1x|rust-disk-partitions)
            if resolve_crate "$key"; then
                v="${CRATE_LATEST[$key]}"
                remember tool "$key" "$v" "crates.io/$key"
            fi ;;
        *)
            bad "SIBLING_PINS.txt names '$key', which has no authoritative registry in pin-latest.sh" ;;
    esac
done

# Record the resolved versions, with the source each came from. This is what a
# release workflow keeps as proof of what it resolved at release time.
record_lines() {
    printf 'kind\tname\tversion\tsource\n'
    local n
    for n in $(printf '%s\n' "${!LATEST[@]}" | LC_ALL=C sort); do
        printf '%s\t%s\t%s\t%s\n' "${KIND[$n]}" "$n" "${LATEST[$n]}" "${SOURCE[$n]}"
    done
    for n in $(printf '%s\n' "${!CRATE_LATEST[@]}" | LC_ALL=C sort); do
        printf 'crate\t%s\t%s\t%s\n' "$n" "${CRATE_LATEST[$n]}" "${CRATE_SOURCE[$n]}"
    done
}
if [ -n "$RECORD" ]; then
    mkdir -p "$(dirname "$RECORD")"
    record_lines > "$RECORD"
fi

if [ "$MODE" = --resolve ]; then
    record_lines
    exit "$fail"
fi

# --- pin readers -----------------------------------------------------------
# exact_of VALUE strips a leading exact/range operator from a Cargo version.
exact_of() { local v="$1"; v="${v#=}"; v="${v#^}"; v="${v#~}"; printf '%s' "$v"; }

sibling_pin() { awk -v k="$1" '$1==k { print $2 }' "$pins_file"; }

# read manifest dependencies: NAME<TAB>VERSION
manifest_deps() {
    python3 - "$1" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
for line in text.splitlines():
    if line.lstrip().startswith("#"):
        continue
    m = re.match(r'\s*(rust-[a-z0-9-]+)\s*=\s*"([~^=]?[0-9]+\.[0-9]+\.[0-9]+)"', line)
    if m:
        print(m.group(1) + "\t" + m.group(2)); continue
    m = re.match(r'\s*(rust-[a-z0-9-]+)\s*=\s*\{.*?\bversion\s*=\s*"([~^=]?[0-9]+\.[0-9]+\.[0-9]+)"', line)
    if m:
        print(m.group(1) + "\t" + m.group(2))
PY
}

# locked_packages LOCKFILE — NAME<TAB>VERSION for each rust-* package block.
locked_packages() {
    awk '
        /^\[\[package\]\]/ { name=""; ver="" }
        /^name = "rust-/ { name=$0; sub(/^name = "/, "", name); sub(/"$/, "", name) }
        /^version = "/ && name != "" { ver=$0; sub(/^version = "/, "", ver); sub(/"$/, "", ver); print name "\t" ver; name="" }
    ' "$1"
}

workflow_refs() {
    grep -nE 'git clone .*antimatter-studios/rust-fs-core\.git.*--branch "?v?[0-9]+\.[0-9]+\.[0-9]+"?|--branch "?v?[0-9]+\.[0-9]+\.[0-9]+"?.*antimatter-studios/rust-fs-core\.git' "$1" 2>/dev/null || true
}

# --- check -----------------------------------------------------------------
if [ "$MODE" = --check ]; then
    checked=0
    for key in "${sibling_keys[@]}"; do
        [ -n "${LATEST[$key]:-}" ] || continue
        cur="$(sibling_pin "$key")"
        checked=$((checked + 1))
        if [ "$cur" != "${LATEST[$key]}" ]; then
            bad "SIBLING_PINS.txt: $key is $cur, latest is ${LATEST[$key]} (${SOURCE[$key]})"
        else
            ok "SIBLING_PINS.txt: $key $cur"
        fi
    done
    for manifest in "$ROOT"/rust-bundles/*/Cargo.toml; do
        [ -f "$manifest" ] || continue
        rel="${manifest#"$ROOT"/}"
        while IFS=$'\t' read -r crate ver; do
            [ -n "$crate" ] || continue
            checked=$((checked + 1))
            if [ "$(exact_of "$ver")" != "${CRATE_LATEST[$crate]}" ]; then
                bad "$rel: $crate pins $ver, latest is ${CRATE_LATEST[$crate]} (${CRATE_SOURCE[$crate]})"
            else
                ok "$rel: $crate $ver"
            fi
        done < <(manifest_deps "$manifest")
    done
    for lock in "$ROOT"/rust-bundles/*/Cargo.lock; do
        [ -f "$lock" ] || continue
        rel="${lock#"$ROOT"/}"
        manifest="${lock%Cargo.lock}Cargo.toml"
        direct="$(manifest_deps "$manifest" 2>/dev/null | cut -f1 | LC_ALL=C sort -u)"
        while IFS=$'\t' read -r crate ver; do
            [ -n "$crate" ] || continue
            printf '%s\n' "$direct" | grep -qxF "$crate" || continue
            [ -n "${CRATE_LATEST[$crate]:-}" ] || continue
            checked=$((checked + 1))
            if [ "$ver" != "${CRATE_LATEST[$crate]}" ]; then
                bad "$rel: $crate resolves $ver, latest is ${CRATE_LATEST[$crate]} (${CRATE_SOURCE[$crate]})"
            else
                ok "$rel: $crate $ver"
            fi
        done < <(locked_packages "$lock")
    done
    for wf in "$ROOT"/.github/workflows/*.yml "$ROOT"/.github/workflows/*.yaml; do
        [ -f "$wf" ] || continue
        rel="${wf#"$ROOT"/}"
        if [ -n "${CRATE_LATEST[rust-fs-core]:-}" ]; then
            while IFS= read -r hit; do
                [ -n "$hit" ] || continue
                ref="$(printf '%s\n' "$hit" | grep -oE 'v?[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
                checked=$((checked + 1))
                if [ "$ref" != "v${CRATE_LATEST[rust-fs-core]}" ]; then
                    bad "$rel: clones rust-fs-core at $ref, latest is v${CRATE_LATEST[rust-fs-core]}"
                else
                    ok "$rel: clones rust-fs-core at $ref"
                fi
            done < <(workflow_refs "$wf")
        fi
    done
    if [ "$checked" -eq 0 ]; then
        bad "no pins were checked -- refusing to report a clean result"
    fi
    if [ "$fail" -eq 0 ]; then
        echo "pin-latest: all $checked pins name the latest released version"
    fi
    exit "$fail"
fi

# --- update ----------------------------------------------------------------
# Snapshot the bundles before any manifest is rewritten, so a bundle whose new
# pins cannot resolve coherently can be restored exactly as it was.
update_snapshot="$(mktemp -d)"
trap 'rm -rf "$update_snapshot"' EXIT
[ -d "$ROOT/rust-bundles" ] && cp -R "$ROOT/rust-bundles" "$update_snapshot/"

# 1. SIBLING_PINS.txt — replace only the value token, preserving layout/comments.
while IFS= read -r key; do
    [ -n "$key" ] || continue
    [ -n "${LATEST[$key]:-}" ] || continue
    cur="$(sibling_pin "$key")"
    want="${LATEST[$key]}"
    if [ "$cur" != "$want" ]; then
        python3 - "$pins_file" "$key" "$want" <<'PY'
import re, sys
path, key, want = sys.argv[1:]
text = open(path, encoding="utf-8").read()
pat = re.compile(r'(?m)^([ \t]*' + re.escape(key) + r'[ \t]+)(\S+)(.*)$')
text2, n = pat.subn(lambda m: m.group(1) + want + m.group(3), text, count=1)
if n != 1:
    sys.exit("pin-latest: could not update %s in %s" % (key, path))
open(path, "w", encoding="utf-8", newline="").write(text2)
PY
        [ $? -eq 0 ] || { echo "pin-latest: failed to update $key" >&2; exit 1; }
        echo "updated SIBLING_PINS.txt: $key $cur -> $want"
    fi
done < <(printf '%s\n' "${sibling_keys[@]}")

# 2. Bundle manifests — update dependency version literals while preserving
# the range operator and any features table.
latest_lines=""
while IFS= read -r n; do
    latest_lines+="$n=${CRATE_LATEST[$n]}"$'\n'
done < <(printf '%s\n' "${!CRATE_LATEST[@]}" | LC_ALL=C sort)

for manifest in "$ROOT"/rust-bundles/*/Cargo.toml; do
    [ -f "$manifest" ] || continue
    out="$(python3 - "$manifest" "$latest_lines" <<'PY'
import re, sys
latest = {}
for line in sys.argv[2].splitlines():
    if "=" in line:
        k, v = line.split("=", 1)
        latest[k] = v
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
changed = []
out = []
pattern_plain = re.compile(r'(?m)^([ \t]*(rust-[a-z0-9-]+)[ \t]*=[ \t]*")([~^=]?)([0-9]+\.[0-9]+\.[0-9]+)(".*)$')
pattern_table = re.compile(r'(?m)^([ \t]*(rust-[a-z0-9-]+)[ \t]*=[ \t]*\{[^}]*?\bversion[ \t]*=[ \t]*")([~^=]?)([0-9]+\.[0-9]+\.[0-9]+)(".*)$')
for line in text.splitlines(keepends=True):
    if not line.lstrip().startswith("#"):
        def repl(m):
            name, op, ver = m.group(2), m.group(3), m.group(4)
            want = latest.get(name)
            if want and ver != want:
                changed.append((name, ver, want))
                return m.group(1) + op + want + m.group(5)
            return m.group(0)
        line = pattern_plain.sub(repl, line)
        line = pattern_table.sub(repl, line)
    out.append(line)
if changed:
    open(path, "w", encoding="utf-8", newline="").write("".join(out))
    for name, old, new in changed:
        print("updated %s: %s %s -> %s" % (path, name, old, new))
PY
)" || { echo "pin-latest: failed to update $manifest" >&2; exit 1; }
    [ -n "$out" ] && printf '%s\n' "$out"
done

# 3. Cargo.lock — let cargo resolve the exact updated versions. Each bundle
# is backed up first: if a bundle's updated direct pins end up resolving more
# than one rust-fs-core (two Rust runtimes in one staticlib), that bundle is
# restored untouched and reported, so an update never leaves a broken tree.
if command -v cargo >/dev/null 2>&1; then
    for bundle in "$ROOT"/rust-bundles/*; do
        [ -f "$bundle/Cargo.lock" ] || continue
        [ -f "$bundle/Cargo.toml" ] || continue
        backup="$(mktemp -d)"
        cp "$bundle/Cargo.toml" "$bundle/Cargo.lock" "$backup/"
        direct="$(manifest_deps "$bundle/Cargo.toml" | cut -f1 | LC_ALL=C sort -u)"
        bundle_ok=1
        while IFS=$'\t' read -r crate ver; do
            [ -n "$crate" ] || continue
            printf '%s\n' "$direct" | grep -qxF "$crate" || continue
            [ -n "${CRATE_LATEST[$crate]:-}" ] || continue
            [ "$ver" != "${CRATE_LATEST[$crate]}" ] || continue
            if ! ( cd "$bundle" && cargo update -p "$crate" --precise "${CRATE_LATEST[$crate]}" >/dev/null 2>&1 ); then
                echo "pin-latest: $crate ${CRATE_LATEST[$crate]} cannot be resolved in ${bundle#"$ROOT"/}, restoring that bundle" >&2
                bundle_ok=0; break
            fi
            echo "updated ${bundle#"$ROOT"/}/Cargo.lock: $crate $ver -> ${CRATE_LATEST[$crate]}"
        done < <(locked_packages "$bundle/Cargo.lock")
        if [ "$bundle_ok" -eq 1 ]; then
            cores="$(locked_packages "$bundle/Cargo.lock" | awk -F '\t' '$1=="rust-fs-core"{print $2}')"
            ncores="$(printf '%s\n' "$cores" | grep -c . || true)"
            if [ "$ncores" -gt 1 ]; then
                echo "pin-latest: ${bundle#"$ROOT"/} would resolve rust-fs-core more than once (${cores//$'\n'/ }); the latest direct pins are incompatible with one core, restoring that bundle" >&2
                bundle_ok=0
            fi
        fi
        if [ "$bundle_ok" -eq 1 ]; then
            # Lift the single transitive core to latest when every constraint
            # permits it; a driver that requires an older core keeps its own.
            cores="$(locked_packages "$bundle/Cargo.lock" | awk -F '\t' '$1=="rust-fs-core"{print $2}')"
            if [ "$(printf '%s\n' "$cores" | grep -c . || true)" -eq 1 ] \
               && [ -n "${CRATE_LATEST[rust-fs-core]:-}" ] \
               && [ "$cores" != "${CRATE_LATEST[rust-fs-core]}" ]; then
                ( cd "$bundle" && cargo update -p rust-fs-core --precise "${CRATE_LATEST[rust-fs-core]}" >/dev/null 2>&1 ) || true
            fi
        else
            cp "$update_snapshot/rust-bundles/$(basename "$bundle")/Cargo.toml" "$bundle/Cargo.toml"
            cp "$update_snapshot/rust-bundles/$(basename "$bundle")/Cargo.lock" "$bundle/Cargo.lock"
            fail=1
        fi
        rm -rf "$backup"
    done
elif [ -n "${manifest_crates:-}" ]; then
    echo "pin-latest: cargo is required to update Cargo.lock pins" >&2
    exit 2
fi

# 4. Literal rust-fs-core clone refs in workflows.
if [ -n "${CRATE_LATEST[rust-fs-core]:-}" ]; then
    for wf in "$ROOT"/.github/workflows/*.yml "$ROOT"/.github/workflows/*.yaml; do
        [ -f "$wf" ] || continue
        while IFS= read -r hit; do
            [ -n "$hit" ] || continue
            lineno="${hit%%:*}"
            line="${hit#*:}"
            ref="$(printf '%s\n' "$line" | grep -oE 'v?[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
            want="v${CRATE_LATEST[rust-fs-core]}"
            [ "$ref" != "$want" ] || continue
            python3 - "$wf" "$lineno" "$ref" "$want" <<'PY'
import sys
path, lineno, old, new = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
lines = open(path, encoding="utf-8").readlines()
i = lineno - 1
if old not in lines[i]:
    sys.exit("pin-latest: expected %s on %s:%d" % (old, path, lineno))
lines[i] = lines[i].replace(old, new, 1)
open(path, "w", encoding="utf-8", newline="").writelines(lines)
PY
            [ $? -eq 0 ] || { echo "pin-latest: failed to update $wf" >&2; exit 1; }
            echo "updated ${wf#"$ROOT"/}: rust-fs-core clone $ref -> $want"
        done < <(workflow_refs "$wf")
    done
fi

if [ "$fail" -eq 0 ]; then
    echo "pin-latest: updated pins to the latest released versions"
else
    echo "pin-latest: some latest pins could not be applied coherently; see the refusals above" >&2
fi
exit "$fail"
