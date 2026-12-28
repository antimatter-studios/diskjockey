//
//  SymlinkManagerSweepTests.swift — launch-time sweep is scoped to the links
//  DiskJockey owns, and removal never follows a swapped directory.
//

import Foundation
import Testing
@testable import DiskJockey

@MainActor
@Suite("Symlink manager sweep")
struct SymlinkManagerSweepTests {

    private func withTempRoot(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dj-symlink-sweep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func isSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private func makeDanglingSymlink(at url: URL, root: URL) throws {
        try FileManager.default.createSymbolicLink(
            at: url,
            withDestinationURL: root.appendingPathComponent("missing-target")
        )
    }

    @Test func sweepRemovesOwnedDanglingLinkAndKeepsUnrelatedOne() throws {
        try withTempRoot { root in
            let owned = root.appendingPathComponent("owned_mount")
            let unrelated = root.appendingPathComponent("users_link")
            try makeDanglingSymlink(at: owned, root: root)
            try makeDanglingSymlink(at: unrelated, root: root)

            SymlinkManager.sweepDangling(in: root, allowedNames: ["owned_mount"])

            #expect(!isSymlink(owned))
            #expect(isSymlink(unrelated))
        }
    }

    @Test func sweepKeepsUnrelatedLinkEvenWhenTargetIsNearDiskJockeyLocations() throws {
        try withTempRoot { root in
            let unrelated = root.appendingPathComponent("not_ours")
            try FileManager.default.createSymbolicLink(
                at: unrelated,
                withDestinationURL: FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/CloudStorage/MissingDomain")
            )

            SymlinkManager.sweepDangling(in: root, allowedNames: [])

            #expect(isSymlink(unrelated))
        }
    }

    @Test func validNamesAreSinglePathComponents() {
        #expect(SymlinkManager.isValidName("mount"))
        #expect(SymlinkManager.isValidName("mount_2"))
        #expect(!SymlinkManager.isValidName(""))
        #expect(!SymlinkManager.isValidName("."))
        #expect(!SymlinkManager.isValidName(".."))
        #expect(!SymlinkManager.isValidName("a/b"))
        #expect(!SymlinkManager.isValidName("a\u{0}b"))
    }

    @Test func unlinkingASymlinkNeverRemovesACollidingDirectory() throws {
        try withTempRoot { root in
            let dir = root.appendingPathComponent("real_directory")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let marker = dir.appendingPathComponent("keep.txt")
            try Data("keep".utf8).write(to: marker)

            _ = try SymlinkManager.unlinkIfSymlink(at: dir)

            var isDir: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir))
            #expect(isDir.boolValue)
            #expect(FileManager.default.fileExists(atPath: marker.path))
        }
    }

    @Test func unlinkingASymlinkRemovesOnlyTheLink() throws {
        try withTempRoot { root in
            let target = root.appendingPathComponent("target.txt")
            try Data("data".utf8).write(to: target)
            let link = root.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

            let removed = try SymlinkManager.unlinkIfSymlink(at: link)

            #expect(removed)
            #expect(!isSymlink(link))
            #expect(FileManager.default.fileExists(atPath: target.path))
        }
    }
}
