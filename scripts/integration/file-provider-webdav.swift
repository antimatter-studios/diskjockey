import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The production bridge normally gets its logger from the extension's
// principal class, which this standalone probe does not instantiate.
struct ProbeLog {
    func info(_ message: String) { print(message) }
    func error(_ message: String) { print(message) }
}

let log = ProbeLog()

/// Exercises the File Provider mutation path and its real C bridge against a
/// disposable WebDAV server. A separate HTTP client supplies and reads back
/// the intervening edit.
@main
enum FileProviderWebDAVIntegration {
    static func main() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["DJ_TEST_WEBDAV_URL"], let root = URL(string: address),
              let user = environment["DJ_TEST_WEBDAV_USER"],
              let password = environment["DJ_TEST_WEBDAV_PASSWORD"] else {
            throw Failure("Set DJ_TEST_WEBDAV_URL, DJ_TEST_WEBDAV_USER and DJ_TEST_WEBDAV_PASSWORD for a disposable WebDAV fixture.")
        }
        let name = "diskjockey-revision-\(UUID().uuidString).txt"
        let path = "/" + name
        let url = root.appendingPathComponent(name)
        let basicAuth = Data("\(user):\(password)".utf8).base64EncodedString()
        let config = try JSONEncoder().encode(["url": address, "user": user, "pass": password])
        let mountID: Int32 = 613
        try NetworkFSDriver.connect(mountID: mountID, driverType: 5,
                                    configJSON: String(decoding: config, as: UTF8.self))
        defer { try? NetworkFSDriver.disconnect(mountID: mountID) }

        let original = Data("base edit".utf8)
        let intervening = Data("peer edit".utf8)
        let saved = Data("local edit".utf8)
        try request("PUT", to: url, basicAuth: basicAuth, data: original)
        defer { do { try request("DELETE", to: url, basicAuth: basicAuth) } catch { print(error) } }

        let observed = try NetworkFSDriver.stat(mountID: mountID, path: path).toFileItem()
        guard let baseRevision = observed.revision,
              let listed = try NetworkFSDriver.listDir(mountID: mountID, path: "/")
                .first(where: { $0.name == name })?.revision,
              NetworkFSDriver.sameRevision(baseRevision, listed) else {
            throw Failure("Stat and listing did not provide the same initial revision.")
        }

        // Prove the fixture accepts a valid condition before testing the stale
        // case. This catches servers that answer 412 for every conditional MOVE.
        _ = try NetworkFSDriver.writeFile(mountID: mountID, path: path, data: original,
                                          revision: baseRevision)
        let baseInfo = try NetworkFSDriver.stat(mountID: mountID, path: path).toFileItem()
        let baseVersion = FileProviderItem(info: baseInfo, parentPath: "/").itemVersion
        var attemptedWrite = false
        let mutations = FileProviderMutations(
            stat: { path in
                let current = try NetworkFSDriver.stat(mountID: mountID, path: path).toFileItem()
                try request("PUT", to: url, basicAuth: basicAuth, data: intervening)
                return current
            },
            write: { path, data, revision in
                attemptedWrite = true
                return try NetworkFSDriver.writeFile(mountID: mountID, path: path, data: data,
                                                     revision: revision)
            },
            rename: { _, _, _ in throw Failure("Unexpected rename") },
            remove: { _, _ in throw Failure("Unexpected removal") },
            requiresRevision: true,
            sameRevision: NetworkFSDriver.sameRevision
        )

        do {
            try mutations.modifyItem(from: path, to: path, baseVersion: baseVersion, renamed: false,
                                     readContents: { saved })
            throw Failure("The server accepted a stale write.")
        } catch FileProviderMutationError.conflict {
            guard attemptedWrite else {
                throw Failure("The save stopped before exercising the server precondition.")
            }
        }

        let retained = try request("GET", to: url, basicAuth: basicAuth)
        guard retained == intervening else {
            throw Failure("The independent client did not read back the intervening edit.")
        }
        print("WebDAV rejected the stale File Provider save and the independent client read its edit.")
    }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    /// The mutation path is synchronous. Keep the fixture client's request
    /// inside the call that injects the race so its edit completes first.
    @discardableResult
    private static func request(_ method: String, to url: URL, basicAuth: String,
                                data: Data? = nil) throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = method
        request.setValue("Basic " + basicAuth, forHTTPHeaderField: "Authorization")
        request.httpBody = data
        let finished = DispatchSemaphore(value: 0)
        let result = HTTPResult()
        URLSession.shared.dataTask(with: request) { data, response, error in
            defer { finished.signal() }
            if let error = error {
                result.value = .failure(error)
            } else if let response = response as? HTTPURLResponse,
                      (200..<300).contains(response.statusCode), let data = data {
                result.value = .success(data)
            } else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                result.value = .failure(Failure("The independent client's \(method) got HTTP \(status)."))
            }
        }.resume()
        guard finished.wait(timeout: .now() + 15) == .success, let value = result.value else {
            throw Failure("The independent client's \(method) timed out.")
        }
        return try value.get()
    }

    // The URLSession callback publishes once before signaling the semaphore.
    private final class HTTPResult: @unchecked Sendable {
        var value: Result<Data, Error>?
    }
}
