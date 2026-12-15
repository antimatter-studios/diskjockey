import FileProvider
import DiskJockeyLibrary

enum FileProviderMutationError: LocalizedError {
    case conflict
    case conditionUnsupported
    case savedWithoutRevision
    case savedBeforeRenameFailure(Error)

    var errorDescription: String? {
        switch self {
        case .conflict:
            return "The remote file changed. Refresh it and reconcile your changes before retrying."
        case .conditionUnsupported:
            return "The server cannot verify the remote revision for this operation."
        case .savedWithoutRevision:
            return "The file was saved at its original path. Refresh it before trying the rename again."
        case .savedBeforeRenameFailure(let error):
            return "The file was saved at its original path. The rename failed: \(error.localizedDescription)"
        }
    }
}

/// Synchronous mutation path shared by the extension and the host-free tests.
struct FileProviderMutations {
    let stat: (String) throws -> DiskJockeyFileItem
    let write: (String, Data, String?) throws -> String?
    let rename: (String, String, String?) throws -> Void
    let remove: (String, String?) throws -> Void
    var requiresRevision = false
    var sameRevision: (String, String) -> Bool = { $0 == $1 }

    @discardableResult
    func modifyItem(
        from source: String, to destination: String, baseVersion: NSFileProviderItemVersion,
        renamed: Bool, readContents: (() throws -> Data)?
    ) throws -> DiskJockeyFileItem {
        guard renamed || readContents != nil else { return try stat(destination) }
        let (current, baseRevision) = try checkedBase(at: source, version: baseVersion)
        guard let baseRevision = baseRevision else {
            if renamed {
                try rename(source, destination, nil)
            }
            if let readContents = readContents {
                _ = try write(destination, readContents(), nil)
            }
            return try stat(destination)
        }

        let contents = try readContents?()
        let savedRevision: String?
        if let contents = contents {
            savedRevision = try write(source, contents, baseRevision)
        } else {
            savedRevision = baseRevision
        }
        if renamed {
            // MOVE must use the revision issued by our save. A stat here
            // could pick up a second client's edit between PUT and MOVE.
            guard let savedRevision = savedRevision else {
                throw FileProviderMutationError.savedWithoutRevision
            }
            do {
                try rename(source, destination, savedRevision)
            } catch {
                if contents != nil { throw FileProviderMutationError.savedBeforeRenameFailure(error) }
                throw error
            }
        }

        // A server can assign a new tag on MOVE. Only attribute the latest
        // stat to bytes we know when it still describes our revision.
        let size = contents.map { Int64($0.count) } ?? current.size
        if let savedRevision = savedRevision,
           let latest = try? stat(destination), latest.size == size,
           let latestRevision = latest.revision, sameRevision(latestRevision, savedRevision) {
            return latest
        }
        return DiskJockeyFileItem(name: (destination as NSString).lastPathComponent,
                                  size: size, isDirectory: current.isDirectory)
    }

    func deleteItem(path: String, baseVersion: NSFileProviderItemVersion) throws {
        let base = try checkedBase(at: path, version: baseVersion)
        try remove(path, base.revision)
    }

    private func checkedBase(
        at path: String, version: NSFileProviderItemVersion
    ) throws -> (item: DiskJockeyFileItem, revision: String?) {
        let revision = FileProviderItem.remoteRevision(from: version)
        if requiresRevision, revision == nil {
            throw FileProviderMutationError.conflict
        }
        let current = try stat(path)
        if let revision = revision {
            guard let currentRevision = current.revision, sameRevision(currentRevision, revision) else {
                throw FileProviderMutationError.conflict
            }
        }
        // Equivalent weak and strong validators can have different encodings.
        // Compare the other metadata with the original validator spelling.
        let currentVersion = FileProviderItem(info: current, parentPath: "")
            .itemVersion(revision: revision ?? current.revision)
        guard currentVersion.contentVersion == version.contentVersion,
              currentVersion.metadataVersion == version.metadataVersion else {
            throw FileProviderMutationError.conflict
        }
        return (current, revision)
    }
}
