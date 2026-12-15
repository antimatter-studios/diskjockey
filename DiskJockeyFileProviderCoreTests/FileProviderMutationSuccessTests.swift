import XCTest
import FileProvider
import DiskJockeyLibrary
@testable import DiskJockeyFileProviderCore

final class FileProviderMutationSuccessTests: XCTestCase {
    private let original = DiskJockeyFileItem(
        name: "notes.txt", size: 4, isDirectory: false,
        modificationTime: 1_765_000_000, mode: 0o644, revision: "\"original\""
    )

    func testRenameWithContentsUsesTheRevisionReturnedByTheSave() throws {
        let base = FileProviderItem(info: original, parentPath: "/").itemVersion
        let saved = DiskJockeyFileItem(
            name: "renamed.txt", size: 4, isDirectory: false,
            modificationTime: 1_765_000_001, mode: 0o644, revision: "\"saved\""
        )
        var calls: [String] = []
        let mutations = FileProviderMutations(
            stat: { path in
                calls.append("stat " + path)
                return path == "/notes.txt" ? self.original : saved
            },
            write: { path, data, revision in
                calls.append("write " + path)
                XCTAssertEqual(revision, self.original.revision)
                XCTAssertEqual(data, Data("edit".utf8))
                return saved.revision
            },
            rename: { source, destination, revision in
                calls.append("rename \(source) to \(destination)")
                XCTAssertEqual(revision, saved.revision)
            },
            remove: { _, _ in XCTFail("Unexpected removal") },
            requiresRevision: true
        )
        let result = try mutations.modifyItem(
            from: "/notes.txt", to: "/renamed.txt", baseVersion: base, renamed: true,
            readContents: { Data("edit".utf8) }
        )
        XCTAssertEqual(calls, [
            "stat /notes.txt", "write /notes.txt",
            "rename /notes.txt to /renamed.txt", "stat /renamed.txt",
        ])
        XCTAssertEqual(result.revision, saved.revision)
    }

    func testRenameNeverUsesARevisionLearnedAfterTheSave() {
        let base = FileProviderItem(info: original, parentPath: "/").itemVersion
        var statCalls = 0
        let mutations = FileProviderMutations(
            stat: { _ in
                statCalls += 1
                return self.original
            },
            write: { _, _, _ in nil },
            rename: { _, _, _ in XCTFail("Cannot rename without the saved revision") },
            remove: { _, _ in XCTFail("Unexpected removal") },
            requiresRevision: true
        )
        XCTAssertThrowsError(try mutations.modifyItem(
            from: "/notes.txt", to: "/renamed.txt", baseVersion: base, renamed: true,
            readContents: { Data("edit".utf8) }
        )) { error in
            guard let mutation = error as? FileProviderMutationError,
                  case .savedWithoutRevision = mutation else {
                return XCTFail("Expected a missing save revision, got \(error)")
            }
        }
        XCTAssertEqual(statCalls, 1)
    }

    func testMetadataGuardsDeletesWithoutAServerRevision() throws {
        let current = DiskJockeyFileItem(
            name: "notes.txt", size: 4, isDirectory: false, modificationTime: 10, mode: 0o644
        )
        let staleItems = [
            DiskJockeyFileItem(name: "notes.txt", size: 3, isDirectory: false, modificationTime: 10, mode: 0o644),
            DiskJockeyFileItem(name: "notes.txt", size: 4, isDirectory: false, modificationTime: 9, mode: 0o644),
            DiskJockeyFileItem(name: "notes.txt", size: 4, isDirectory: false, modificationTime: 10, mode: 0o600),
            DiskJockeyFileItem(name: "notes.txt", size: 4, isDirectory: true, modificationTime: 10, mode: 0o644),
        ]
        var removed: [String] = []
        let mutations = FileProviderMutations(
            stat: { _ in current },
            write: { _, _, _ in
                XCTFail("Unexpected write")
                return nil
            },
            rename: { _, _, _ in XCTFail("Unexpected rename") },
            remove: { path, revision in
                XCTAssertNil(revision)
                removed.append(path)
            }
        )
        for stale in staleItems {
            let version = FileProviderItem(info: stale, parentPath: "/").itemVersion
            XCTAssertThrowsError(try mutations.deleteItem(path: "/notes.txt", baseVersion: version)) { error in
                guard case FileProviderMutationError.conflict = error else {
                    return XCTFail("Expected a revision conflict, got \(error)")
                }
            }
        }
        XCTAssertTrue(removed.isEmpty)
        let version = FileProviderItem(info: current, parentPath: "/").itemVersion
        try mutations.deleteItem(path: "/notes.txt", baseVersion: version)
        XCTAssertEqual(removed, ["/notes.txt"])
    }
}
