#!/usr/bin/env bash
# The agent acts only on images its caller proved it could read, detaches
# stale images only when its ledger records this agent as their attacher, and
# refuses a path whose file changes between authorization and attach.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fails=0
ok() { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; fails=$((fails + 1)); }
if python3 - "$ROOT" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
def read(name): return (root / name).read_text()

protocol = read('DiskJockeyAgent/DJAgentProtocol.swift')
assert protocol == read('DiskJockeyApplication/Services/DJAgentProtocol.swift')
assert 'func probeImage(atPath path: String, proof: FileHandle' in protocol, \
    'probeImage does not carry a proof-of-read file handle'
client = read('DiskJockeyApplication/Services/DJAgentClient.swift')
probe_client = re.search(r'func probeImage\(.*?\n    \}', client, re.S)
assert probe_client, 'client probeImage missing'
assert 'proxy.probeImage(atPath: path, proof: proof)' in probe_client.group(0), \
    'client does not send the open proof to the agent probe'
assert 'FileHandle(forReadingFrom:' in probe_client.group(0), \
    'client does not open the image for reading before probing'

agent = read('DiskJockeyAgent/AgentImpl.swift')
probe = re.search(r'func probeImage\(.*?\n    \}', agent, re.S)
assert probe, 'agent probeImage missing'
pb = probe.group(0)
assert 'AgentAuthority.attachableImage' in pb, 'probeImage bypasses proof-of-read authority'
assert 'AgentAuthority.revalidateAttachableImage' in pb, 'probeImage does not re-verify the proof'
assert 'blkProbeArguments' in pb or '["--", path]' in pb, 'probeImage has no argument separator'
assert 'proc.arguments = [path]' not in pb, 'a path can still be parsed as a blk.probe option'

auth = read('DiskJockeyAgent/AgentAuthority.swift')
assert 'hasPrefix("/")' in auth, 'attachableImage does not require an absolute path'
assert 'utf8.contains(0)' in auth, 'a NUL path is not refused'
assert 'static func revalidateAttachableImage' in auth, 'missing dev/ino re-validation helper'
assert 'func authorizeStaleDetach' in auth, 'ledger does not authorize a stale detach'

assert 'alreadyAttachedDevices' not in agent, 'recovery still force-detaches any same-path image'
assert 'authorizeStaleDetach' in agent, 'recovery does not require a ledger record'
assert 'attachedImages()' in agent, 'recovery does not query hdiutil before detaching'
attach = re.search(r'func attachImage\(.*?\n    \}', agent, re.S)
assert attach, 'attachImage missing'
ab = attach.group(0)
first_attach = ab.find('hdiutilAttach(')
assert first_attach >= 0, 'attachImage no longer calls hdiutil attach'
prefix = ab[:first_attach].replace('defer { try? proof.close() }', '')
assert 'proof.close()' not in prefix, 'proof is closed before hdiutil attach'
assert 'defer { try? proof.close() }' in ab, 'proof is not kept open through attach'
assert ab.count('revalidateAttachableImage') >= 2, \
    'attachImage does not re-verify the proof before and after attach'
PY
then ok 'probe and attach prove reading, check the path, and authorize stale detaches';
else fail 'agent image authority contract is incomplete'; fi
if [ "$fails" -eq 0 ]; then echo 'agent-image-authority: all checks passed'; fi
exit "$((fails > 0))"
