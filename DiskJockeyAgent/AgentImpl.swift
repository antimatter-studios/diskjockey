import Foundation

final class AgentImpl: NSObject, DJAgentProtocol {
    /// What this agent attached, shared by every connection and kept on
    /// disk across launchd's restarts. See AgentAuthority.swift.
    private let ledger: AttachLedgerFile
    /// Used only by the owned DriverKit methods; never supplied by the caller.
    let owner: UInt64

    init(ledger: AttachLedgerFile, owner: UInt64) {
        self.ledger = ledger
        self.owner = owner
    }

    func attachDriverKitImage(atPath path: String, proof: FileHandle,
                              offset: UInt64, length: UInt64, blockSize: UInt32,
                              reply: @escaping (UInt64, String?, String?) -> Void) {
        DispatchQueue.main.async { [owner] in
            defer { try? proof.close() }
            guard !path.utf8.contains(0) else {
                reply(0, nil, "image path contains a NUL"); return
            }
            path.withCString {
                DJAgentOwnedImageAttach(owner, $0, proof.fileDescriptor, offset, length, blockSize, reply)
            }
        }
    }

    func detachDriverKitImage(_ attachmentID: UInt64,
                              reply: @escaping (Bool, String?) -> Void) {
        DispatchQueue.main.async { [owner] in
            DJAgentOwnedImageDetach(owner, attachmentID, reply)
        }
    }

    /// Attach only an image the caller has shown it can read: `proof` is
    /// that image, opened by the caller inside its own sandbox and sent
    /// over XPC (diskjockey#94). What the attach produced is recorded, so
    /// a later detach can be checked against it.
    func attachImage(atPath incoming: String, proof: FileHandle,
                     reply: @escaping ([String]?, String?) -> Void) {
        defer { try? proof.close() }
        let path: String
        switch AgentAuthority.attachableImage(incoming, proof: proof.fileDescriptor) {
        case .success(let resolved): path = resolved
        case .failure(let why):
            reply(nil, why)
            return
        }
        if case .failure(let why) = AgentAuthority.revalidateAttachableImage(
            incoming, resolved: path, proof: proof.fileDescriptor) {
            reply(nil, why)
            return
        }
        switch Self.hdiutilAttach(path: path) {
        case .success(let slices):
            finishAttachVerified(incoming: incoming, path: path, proof: proof,
                                 slices: slices, reply: reply)
            return
        case .failure(let err):
            // Image may already be attached from a previous failed mount attempt.
            // Only clear a copy this agent's ledger records as its own, and
            // only after a fresh hdiutil query agrees; anything else at the
            // same path belongs to somebody else.
            // Reusing a stale block device (without detach) risks DA having
            // blacklisted it from the prior failed mount attempt.
            guard Self.detachStaleImageIfOurs(forImagePath: path, ledger: ledger) else {
                reply(nil, err)
                return
            }
        }

        // Re-attach after detaching our stale image.
        if case .failure(let why) = AgentAuthority.revalidateAttachableImage(
            incoming, resolved: path, proof: proof.fileDescriptor) {
            reply(nil, why)
            return
        }
        switch Self.hdiutilAttach(path: path) {
        case .success(let slices):
            finishAttachVerified(incoming: incoming, path: path, proof: proof,
                                 slices: slices, reply: reply)
        case .failure(let err):
            reply(nil, "hdiutil attach (retry) \(err)")
        }
    }

    /// Record and return an attach only if the path still resolves to the
    /// file the caller proved it could read after hdiutil attached it. If
    /// the file changed during the attach, detach what was just produced and
    /// refuse the request.
    private func finishAttachVerified(incoming: String, path: String, proof: FileHandle,
                                      slices: [String],
                                      reply: @escaping ([String]?, String?) -> Void) {
        if case .failure(let why) = AgentAuthority.revalidateAttachableImage(
            incoming, resolved: path, proof: proof.fileDescriptor) {
            ledger.update { $0.recordAttach(imagePath: path, devices: slices) }
            if let parent = slices.compactMap({ AgentAuthority.wholeDisk(of: $0) }).first {
                Self.hdiutilDetach(parent)
                ledger.update { $0.forget(device: parent) }
            }
            reply(nil, why)
            return
        }
        ledger.update { $0.recordAttach(imagePath: path, devices: slices) }
        reply(slices, nil)
    }

    // Runs `hdiutil attach -nomount -plist <path>` and returns the dev-entry
    // slice list on success, or an error string on failure.
    private static func hdiutilAttach(path: String) -> Result<[String], String> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["attach", "-nomount", "-plist", path]
        // Waiting before reading deadlocks once the child fills the
        // ~64 KiB a pipe holds, and stderr was a `Pipe()` nothing read,
        // which blocks the child just as surely. Both are drained
        // concurrently, and the wait comes after.
        let result: ProcessRunner.Output
        do { result = try ProcessRunner.run(proc) } catch { return .failure(error.localizedDescription) }
        guard result.status == 0 else {
            return .failure("hdiutil attach exited with status \(result.status)")
        }
        guard let devices = HdiutilPlist.devices(fromAttach: result.stdout) else {
            return .failure("failed to parse hdiutil plist output")
        }
        return .success(devices)
    }

    /// Clear a stale attachment at `path` only when the ledger records this
    /// agent as its attacher and a fresh `hdiutil info` query still shows
    /// the same image and devices. Never force-detach an unrecorded image.
    private static func detachStaleImageIfOurs(forImagePath path: String,
                                               ledger: AttachLedgerFile) -> Bool {
        func authorizedParent(from current: [AttachedImage]) -> String? {
            ledger.update { ledger -> String? in
                ledger.prune(attached: current)
                if case .success(let parent) = ledger.authorizeStaleDetach(
                    imagePath: path, attached: current) {
                    return parent
                }
                return nil
            }
        }
        guard let current = attachedImages(),
              let parent = authorizedParent(from: current) else { return false }
        // Re-query hdiutil immediately before detaching: the image could
        // have been detached, replaced, or reused since the first query.
        guard let fresh = attachedImages(),
              authorizedParent(from: fresh) == parent else { return false }
        hdiutilDetach(parent)
        return true
    }

    /// Fire-and-forget hdiutil detach. Used to clear stale orphan attachments
    /// before a fresh attach — we don't care about the exit status here since
    /// the attach will fail and surface an error if detach didn't work.
    private static func hdiutilDetach(_ bsdName: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["detach", "-force", bsdName]
        // The output is not wanted, which is not the same as attaching
        // pipes and ignoring them: an unread pipe fills and blocks the
        // child. /dev/null has no buffer to fill.
        _ = try? ProcessRunner.runDiscardingOutput(proc)
    }

    /// Every image `hdiutil info` reports attached right now, or nil if it
    /// could not be asked.
    private static func attachedImages() -> [AttachedImage]? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["info", "-plist"]
        // `hdiutil info -plist` lists EVERY attached image on the
        // machine. That passes the ~64 KiB a pipe holds on any
        // developer's laptop, and waiting for the child before reading
        // it is the deadlock: the child cannot exit until its output is
        // read, and this side would not read until it exited.
        guard let result = try? ProcessRunner.run(proc), result.status == 0 else { return nil }
        return HdiutilPlist.images(fromInfo: result.stdout)
    }

    /// Detach only a device this agent attached, and only while hdiutil
    /// still shows it attached from the image the ledger names — a BSD
    /// number is reused once its image is ejected (diskjockey#94).
    func detachDevice(_ bsdName: String,
                      reply: @escaping (Bool, String?) -> Void) {
        guard AgentAuthority.isBSDDiskName(bsdName) else {
            reply(false, "refusing to detach \(bsdName): not a BSD disk name")
            return
        }
        guard let current = Self.attachedImages() else {
            reply(false, "refusing to detach \(bsdName): hdiutil info could not be read, so nothing shows this agent attached it")
            return
        }
        let authorized = ledger.update { ledger -> Result<Void, String> in
            ledger.prune(attached: current)
            return ledger.authorizeDetach(bsdName, attached: current)
        }
        if case .failure(let why) = authorized {
            reply(false, why)
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["detach", bsdName]
        // Only the exit status is wanted. Sending both streams to
        // /dev/null is what makes that safe — an unread `Pipe()` fills
        // and blocks the child before it can exit.
        let status: Int32
        do {
            status = try ProcessRunner.runDiscardingOutput(proc)
        } catch {
            reply(false, error.localizedDescription)
            return
        }
        if status == 0 {
            ledger.update { $0.forget(device: bsdName) }
            reply(true, nil)
        } else {
            reply(false, "hdiutil detach exited with status \(status)")
        }
    }

    func probeImage(atPath incoming: String, proof: FileHandle,
                    reply: @escaping (String?, String?) -> Void) {
        defer { try? proof.close() }
        let path: String
        switch AgentAuthority.attachableImage(incoming, proof: proof.fileDescriptor) {
        case .success(let resolved): path = resolved
        case .failure(let why):
            reply(nil, why)
            return
        }
        if case .failure(let why) = AgentAuthority.revalidateAttachableImage(
            incoming, resolved: path, proof: proof.fileDescriptor) {
            reply(nil, why)
            return
        }
        guard let probeURL = Self.locateBlkProbe() else {
            reply(nil, "blk.probe binary not found in bundle Resources or project lib/")
            return
        }
        let proc = Process()
        proc.executableURL = probeURL
        proc.arguments = AgentAuthority.blkProbeArguments(for: path)
        // blk.probe emits a JSON description of a whole disk, which is
        // past the ~64 KiB a pipe holds for anything with many
        // partitions. Waiting before reading is the deadlock.
        let result: ProcessRunner.Output
        do {
            result = try ProcessRunner.run(proc)
        } catch {
            reply(nil, error.localizedDescription)
            return
        }
        guard result.status == 0 else {
            reply(nil, "blk.probe exited \(result.status): \(result.stderrText)")
            return
        }
        reply(result.stdoutText, nil)
    }

    private static func locateBlkProbe() -> URL? {
        // 1. Bundle Resources — production path once blk.probe is added as a resource.
        let agentURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let bundleCandidate = agentURL
            .deletingLastPathComponent() // DiskJockeyAgent → LaunchAgents/
            .deletingLastPathComponent() // LaunchAgents/   → Library/
            .deletingLastPathComponent() // Library/        → Contents/
            .appendingPathComponent("Resources/blk.probe")
        if FileManager.default.isExecutableFile(atPath: bundleCandidate.path) {
            return bundleCandidate
        }
#if DEBUG
        // Dev fallback: walk up from this source file to find lib/blk.probe/blk.probe.
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("lib/blk.probe/blk.probe")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
            dir = dir.deletingLastPathComponent()
            if dir.path == "/" { break }
        }
#endif
        return nil
    }
}
