import XCTest
import FileProvider
import DiskJockeyLibrary
@testable import DiskJockeyFileProviderCore

/// fileproviderd decides whether a cached item is stale by comparing
/// item versions. Two items that describe different remote states must
/// therefore carry different versions (diskjockey#588).
final class FileProviderItemVersionTests: XCTestCase {

    func testAFileAndADirectoryOfTheSameNameAndSizeHaveDifferentMetadataVersions() {
        let file = FileProviderItem(
            info: DiskJockeyFileItem(name: "entry", size: 0, isDirectory: false),
            parentPath: "/")
        let directory = FileProviderItem(
            info: DiskJockeyFileItem(name: "entry", size: 0, isDirectory: true),
            parentPath: "/")

        XCTAssertNotEqual(
            file.itemVersion.metadataVersion,
            directory.itemVersion.metadataVersion,
            "a path that changed from a file to a directory keeps the same metadata version, so fileproviderd keeps the stale record")
    }

    func testTwoRevisionsOfTheSameNameSizeAndTimeHaveDifferentContentVersions() {
        // A same-size remote edit inside the same second, or on a server
        // that preserves the old timestamp, changes only the revision
        // (diskjockey#613).
        let before = FileProviderItem(
            info: DiskJockeyFileItem(name: "notes.txt", size: 12, isDirectory: false,
                                     modificationTime: 1_765_000_000, mode: 0o644,
                                     revision: "\"rev-a\""),
            parentPath: "/")
        let after = FileProviderItem(
            info: DiskJockeyFileItem(name: "notes.txt", size: 12, isDirectory: false,
                                     modificationTime: 1_765_000_000, mode: 0o644,
                                     revision: "\"rev-b\""),
            parentPath: "/")

        XCTAssertNotEqual(
            before.itemVersion.contentVersion,
            after.itemVersion.contentVersion,
            "two remote revisions of the same size and modification time share a content version, so fileproviderd serves the stale contents")
    }
}
