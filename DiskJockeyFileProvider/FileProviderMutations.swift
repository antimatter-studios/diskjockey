import FileProvider
import DiskJockeyLibrary

enum FileProviderMutationError: Error {
    case conflict
}

/// Synchronous mutation path shared by the extension and the host-free tests.
struct FileProviderMutations {
    let stat: (String) throws -> DiskJockeyFileItem
    let write: (String, Data, String?) throws -> String?
    let rename: (String, String, String?) throws -> Void
    let remove: (String, String?) throws -> Void

    func modifyItem(
        from source: String, to destination: String, baseVersion: NSFileProviderItemVersion,
        renamed: Bool, readContents: (() throws -> Data)?
    ) throws {
        if renamed {
            try rename(source, destination, nil)
        }
        if let readContents = readContents {
            _ = try write(destination, readContents(), nil)
        }
    }

    func deleteItem(path: String, baseVersion: NSFileProviderItemVersion) throws {
        try remove(path, nil)
    }
}
