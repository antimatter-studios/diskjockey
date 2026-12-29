//
// OAuthLoopbackListenerTests.swift — a stray loopback connection must not end
// the OAuth sign-in flow before the browser's matching callback arrives.
//
// diskjockey#697: the listener used to latch the first TCP connection, and a
// preconnect/probe request with no state or code finished the flow with
// `missingCode`/`parseFailed`.
//

import Darwin
import Foundation
import Testing
@testable import DiskJockey

struct OAuthLoopbackListenerTests {
    private enum SocketError: Error {
        case create(Int32)
        case connect(Int32)
        case write(Int32)
    }

    private static func send(_ request: String, to port: UInt16) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.create(errno) }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { throw SocketError.connect(errno) }

        let bytes = Array(request.utf8)
        let written = bytes.withUnsafeBytes { buffer in
            Darwin.send(fd, buffer.baseAddress, buffer.count, 0)
        }
        guard written == bytes.count else { throw SocketError.write(errno) }

        // Wait for the listener's response so the server has processed this
        // connection before the next one arrives.
        var reply = [UInt8](repeating: 0, count: 1024)
        _ = Darwin.recv(fd, &reply, reply.count, 0)
    }

    @Test func aProbeConnectionDoesNotEndTheFlow() async throws {
        let listener = OAuthLoopbackListener(timeout: 5)
        let started = try await listener.start()

        try Self.send("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", to: started.port)
        try Self.send(
            "GET /?code=auth-code&state=expected-state HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            to: started.port
        )

        let callback = try await started.callback.value
        #expect(callback.code == "auth-code")
        #expect(callback.state == "expected-state")
    }
}
