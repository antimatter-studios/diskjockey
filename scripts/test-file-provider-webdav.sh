#!/usr/bin/env bash
# Requires a disposable Apache mod_dav fixture with HTTP Basic authentication.
# Set DJ_TEST_WEBDAV_URL, DJ_TEST_WEBDAV_USER and DJ_TEST_WEBDAV_PASSWORD.
# Build the pinned bridge first with chore vendor:networkfs.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
archive="${DJ_TEST_NETWORKFS_LIB:-$root/lib/go-networkfs}"
[[ -r "$archive/libnetworkfs.a" && -r "$archive/libnetworkfs.h" ]] || {
    echo "Missing libnetworkfs archive or header. Run chore vendor:networkfs." >&2
    exit 1
}
command -v xcrun >/dev/null || {
    echo "This integration test requires the macOS Swift SDK and FileProvider framework." >&2
    exit 1
}

mkdir -p "$root/tmp"
build="$(mktemp -d "$root/tmp/file-provider-webdav.XXXXXX")"
trap 'rm -rf "$build"' EXIT
xcrun swiftc -emit-library -static -emit-module -module-name DiskJockeyLibrary \
    "$root/DiskJockeyLibrary/DiskJockeyFileItem.swift" -o "$build/libDiskJockeyLibrary.a"
xcrun swiftc -I "$build" -I "$archive" -L "$build" -L "$archive" \
    -lDiskJockeyLibrary -lnetworkfs -Xcc "-I$archive" \
    -import-objc-header "$root/DiskJockeyFileProvider/DiskJockeyFileProvider-Bridging-Header.h" \
    "$root/DiskJockeyFileProvider/FileProviderItem.swift" \
    "$root/DiskJockeyFileProvider/FileProviderMutations.swift" \
    "$root/DiskJockeyFileProvider/NetworkFSDriver.swift" \
    "$root/scripts/integration/file-provider-webdav.swift" \
    -o "$build/file-provider-webdav"
"$build/file-provider-webdav"
