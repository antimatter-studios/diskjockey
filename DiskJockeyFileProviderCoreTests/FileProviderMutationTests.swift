import XCTest
import FileProvider
import DiskJockeyLibrary
@testable import DiskJockeyFileProviderCore

final class FileProviderMutationTests: XCTestCase {
    func testStaleSaveLeavesTheRemoteFileAlone() {
        assertStaleMutationIsRefused { mutations, base in
            try mutations.modifyItem(
                from: "/notes.txt", to: "/notes.txt", baseVersion: base, renamed: false,
                readContents: { Data("old edit".utf8) }
            )
        }
    }

    func testStaleRenameWithContentsLeavesBothPathsAlone() {
        assertStaleMutationIsRefused { mutations, base in
            try mutations.modifyItem(
                from: "/notes.txt", to: "/renamed.txt", baseVersion: base, renamed: true,
                readContents: { Data("old edit".utf8) }
            )
        }
    }

    func testStaleDeleteLeavesTheRemoteFileAlone() {
        assertStaleMutationIsRefused { mutations, base in
            try mutations.deleteItem(path: "/notes.txt", baseVersion: base)
        }
    }

    private func assertStaleMutationIsRefused(
        file: StaticString = #filePath, line: UInt = #line,
        _ perform: (FileProviderMutations, NSFileProviderItemVersion) throws -> Void
    ) {
        let original = DiskJockeyFileItem(
            name: "notes.txt", size: 8, isDirectory: false,
            modificationTime: 1_765_000_000, mode: 0o644, revision: "\"original\""
        )
        let edited = DiskJockeyFileItem(
            name: "notes.txt", size: 8, isDirectory: false,
            modificationTime: 1_765_000_000, mode: 0o644, revision: "\"edited\""
        )
        let base = FileProviderItem(info: original, parentPath: "/").itemVersion
        var calls: [String] = []
        let mutations = FileProviderMutations(
            stat: { _ in edited },
            write: { path, _, _ in
                calls.append("write " + path)
                return nil
            },
            rename: { source, destination, _ in calls.append("rename \(source) to \(destination)") },
            remove: { path, _ in calls.append("remove " + path) }
        )

        XCTAssertThrowsError(try perform(mutations, base), file: file, line: line) { error in
            guard let conflict = error as? FileProviderMutationError, case .conflict = conflict else {
                XCTFail("Expected a revision conflict, got \(error)", file: file, line: line)
                return
            }
        }
        XCTAssertEqual(calls, [], "A stale base must be rejected before issuing a mutation",
                       file: file, line: line)
    }
}
