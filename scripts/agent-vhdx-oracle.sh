#!/usr/bin/env bash
# Host-side integration oracle. No DriverKit provisioning is required.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for tool in cargo cc qemu-img python3; do
    command -v "$tool" >/dev/null || { echo "missing $tool: install the VHDX oracle prerequisites" >&2; exit 1; }
done
sevenzip=$(command -v 7zz || command -v 7z) ||
    { echo "missing 7-Zip: install it to decode the 4 KiB VHDX fixture" >&2; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
python3 - "$WORK/input.raw" <<'PY'
import sys
with open(sys.argv[1], 'wb') as f:
    f.truncate(32 * 1024 * 1024)
    for offset in (0, 1048576, 1048576 + 4096):
        f.seek(offset)
        f.write(bytes((i + offset // 4096) % 251 for i in range(4096)))
PY
# QEMU produces only 512-byte VHDX images. This fixture has no parent and
# stays in one BAT chunk at either sector size, so the allocated and sparse
# BAT entries are valid with either geometry. Change the MS-VHDX sector-size
# items and use 7-Zip to decode and verify the resulting image.
qemu-img convert -f raw -O vhdx -o subformat=dynamic,block_size=1048576 "$WORK/input.raw" "$WORK/512.data"
cp "$WORK/512.data" "$WORK/4k.data"
cp "$WORK/512.data" "$WORK/unsupported.data"
python3 - "$WORK/4k.data" "$WORK/unsupported.data" <<'PY'
import struct
import sys
import uuid

metadata_region = uuid.UUID('8b7ca206-4790-4b9a-b8fe-575f050f886e').bytes_le
logical_sector = uuid.UUID('8141bf1d-a96f-4709-ba47-f233a8faab5f').bytes_le
physical_sector = uuid.UUID('cda348c7-445d-4471-9cc9-e9885251c556').bytes_le

for path, size in zip(sys.argv[1:], (4096, 8192)):
    with open(path, 'r+b') as image:
        image.seek(192 * 1024)
        signature, _, count, _ = struct.unpack('<4sIII', image.read(16))
        assert signature == b'regi'
        for _ in range(count):
            guid, offset, length, _ = struct.unpack('<16sQII', image.read(32))
            if guid == metadata_region:
                break
        else:
            raise ValueError('VHDX metadata region is missing')
        image.seek(offset)
        signature, _, count = struct.unpack('<8sHH', image.read(12))
        assert signature == b'metadata'
        image.seek(offset + 32)
        locations = {}
        for _ in range(count):
            guid, item_offset, item_length, _, _ = struct.unpack('<16sIIII', image.read(32))
            if guid in (logical_sector, physical_sector):
                assert item_length == 4 and item_offset + item_length <= length
                locations[guid] = offset + item_offset
        for guid, sector_size in ((logical_sector, size), (physical_sector, 4096)):
            image.seek(locations[guid])
            assert struct.unpack('<I', image.read(4))[0] in (512, 4096)
            image.seek(locations[guid])
            image.write(struct.pack('<I', sector_size))
PY
( cd "$ROOT/rust-bundles/dj-agent-image-reader" && cargo build --locked )
libraries=(-lpthread -ldl -lm)
if [ "$(uname -s)" = Darwin ]; then
    libraries+=(-framework Security -framework CoreFoundation -liconv -lresolv)
fi
cc -std=c11 -D_XOPEN_SOURCE=700 -Wall -Wextra -Werror \
    -I "$ROOT/DiskJockeyAgent" "$ROOT/scripts/tests/fixtures/agent-vhdx-reader.c" \
    "$ROOT/rust-bundles/dj-agent-image-reader/target/debug/libdj_agent_image_reader.a" \
    "${libraries[@]}" -o "$WORK/oracle"

qemu-img convert -f vhdx -O raw "$WORK/512.data" "$WORK/expected-512.raw"
qemu-img info --output=json "$WORK/512.data" > "$WORK/info.json"
python3 - "$WORK" <<'PY'
import json, os, sys
root = sys.argv[1]
with open(root + '/info.json') as info:
    assert json.load(info)['virtual-size'] == os.stat(root + '/expected-512.raw').st_size
PY
"$sevenzip" l -tVHDX -slt "$WORK/4k.data" > "$WORK/4k.info"
grep -Eq '^Sector Size = 4096[[:space:]]*$' "$WORK/4k.info" ||
    { cat "$WORK/4k.info" >&2; echo "7-Zip did not report 4 KiB logical sectors" >&2; exit 1; }
"$sevenzip" x -tVHDX -so "$WORK/4k.data" > "$WORK/expected-4k.raw"
cmp "$WORK/input.raw" "$WORK/expected-512.raw"
cmp "$WORK/input.raw" "$WORK/expected-4k.raw"
"$WORK/oracle" "$WORK/512.data" "$WORK/expected-512.raw" 512 "$WORK/unsupported.data"
"$WORK/oracle" "$WORK/4k.data" "$WORK/expected-4k.raw" 4096 "$WORK/unsupported.data"
