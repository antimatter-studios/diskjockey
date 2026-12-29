import Foundation
import AppKit
import OSLog
import DiskArbitration
import IOKit
import DiskJockeyLibrary

/// JSON shape emitted by the staged `blk.probe` CLI binary. Mirrors the
/// schema the binary documents in its own usage block. Codable keys map
/// to snake_case JSON via a custom CodingKeys table.
struct DiskProbeResult: Decodable {
    let path: String
    let container: String
    let containerSizeBytes: UInt64
    let table: String   // "gpt" | "mbr" | "none"
    /// Only present when `table == "none"` — filesystem type of the whole
    /// device when no partition table was found (e.g. a single-FS image).
    let deviceFsKind: String?
    let partitions: [Partition]

    struct Partition: Decodable {
        let index: Int
        let start: UInt64
        let length: UInt64
        let fsKind: String  // "ext4" | "ntfs" | "bcachefs" | "fat32" | "exfat" | "fat16" | "hfs_plus" | "apfs" | "linux_swap" | "iso9660" | "squashfs" | "unknown"
        let typeByte: Int
        let typeGuid: String
        let label: String?

        enum CodingKeys: String, CodingKey {
            case index, start, length, label
            case fsKind = "fs_kind"
            case typeByte = "type_byte"
            case typeGuid = "type_guid"
        }
    }

    enum CodingKeys: String, CodingKey {
        case path, container, table, partitions
        case containerSizeBytes = "container_size_bytes"
        case deviceFsKind = "device_fs_kind"
    }
}

/// Mounts disk images and block devices through the FSKit extensions.
/// An image is turned into block devices by `hdiutil attach`, run by the
/// unsandboxed agent, and each device is then mounted through
/// DiskArbitration, which picks the FSKit extension that claims it; a
/// `/dev/` path goes to DiskArbitration directly. Nothing here needs root.
/// Companion to `MountManager` (File Provider) — FSKit extensions live in
/// their own lane because they bypass NSFileProvider entirely.
///
/// The bundled FSKit extensions must be registered with pluginkit (which
/// happens automatically once the host app has launched at least once
/// with the embedded .appex in place).
@MainActor
final class FSKitMountService {
    static let shared = FSKitMountService()

    private let logger = Logger(subsystem: "com.antimatterstudios.diskjockey", category: "FSKitMount")
    private let imageEject = ImageEjectSequence()

    enum FSKitError: LocalizedError {
        case processFailed(exitCode: Int32, stderr: String)
        case invalidMountName(String)

        var errorDescription: String? {
            switch self {
            case .processFailed(let code, let stderr):
                return "mount exited \(code): \(stderr)"
            case .invalidMountName(let name):
                return "invalid mount name \"\(name)\": must be non-empty and contain no slashes"
            }
        }
    }

    // MARK: - Attach

    /// One volume Disk Arbitration mounted: the device it mounted, and the
    /// mount point DA's own description reports for it.
    struct MountedVolume {
        let device: String
        /// `kDADiskDescriptionVolumePathKey`, read back after the mount;
        /// nil when DA reported none.
        let mountPoint: String?

        /// For a log line: the mount point DA reported, never one guessed
        /// from a name.
        var described: String {
            mountPoint ?? "\(device) (DA reported no mount point)"
        }
    }

    /// Mount an image or block device through Disk Arbitration.
    ///
    /// The caller chooses neither the mount point nor the driver, so neither
    /// is a parameter. `DADiskMountWithArguments` is given no path, so
    /// diskarbitrationd mounts each volume at `/Volumes/<its own label>`;
    /// and it picks the driver (Apple's, or one of our FSKit modules) by
    /// probing the device, with no argument that names a filesystem type.
    /// A partition table is mounted slice by slice, as `hdiutil attach`
    /// reports the slices; there is no per-call partition option.
    /// A qcow2 or VHDX image holding a bare filesystem goes through the
    /// agent's owned DriverKit attachment instead of hdiutil, which cannot
    /// read it, and its whole media mounts read-only (diskjockey#515).
    /// - Parameter source: absolute path to a filesystem image or /dev/diskN node.
    /// - Parameter imageURL: the image's URL, which the DriverKit route needs.
    /// - Parameter container: the container the probe reports.
    /// - Returns: every volume mounted, with the mount point DA reports.
    @discardableResult
    func attach(imagePath source: String, imageURL: URL? = nil,
                container: String = "raw") async throws -> [MountedVolume] {
        // Block device path — use DA directly, no root needed.
        // diskarbitrationd handles privilege and invokes the appropriate
        // driver (Apple or FSKit extension) based on fs probing.
        if source.hasPrefix("/dev/") {
            guard let session = DASessionCreate(kCFAllocatorDefault) else {
                throw FSKitError.processFailed(exitCode: -1, stderr: "Failed to create DA session")
            }
            DASessionSetDispatchQueue(session, .global(qos: .userInitiated))
            logger.info("attach (DA) \(source, privacy: .public)")
            let volume = try await Self.mountSliceWithDA(source, session: session)
            logger.info("DA mounted \(source, privacy: .public) -> \(volume.described, privacy: .public)")
            return [volume]
        }

        if ImageAttachmentRoute(container: container) == .driverKit {
            return [try await attachWholeDiskDriverKit(imageURL: imageURL, container: container)]
        }

        logger.info("attach (hdiutil) \(source, privacy: .public)")
        let hdiResult = try await Self.runHdiutilAttach(at: source)
        guard let daSession = DASessionCreate(kCFAllocatorDefault) else {
            _ = try? await Self.runHdiutilDetach(hdiResult.parentDevice)
            throw FSKitError.processFailed(exitCode: -1, stderr: "Failed to create DA session")
        }
        DASessionSetDispatchQueue(daSession, .global(qos: .userInitiated))
        // Mount slices if image has a partition table; otherwise mount the whole-disk device.
        let targets = hdiResult.slices.isEmpty ? [hdiResult.parentDevice] : hdiResult.slices
        var mounted: [MountedVolume] = []
        var lastError: Error?
        for target in targets {
            do {
                let volume = try await Self.mountSliceWithDA(target, session: daSession)
                logger.info("DA mounted \(target, privacy: .public) -> \(volume.described, privacy: .public)")
                mounted.append(volume)
            } catch {
                logger.error("DA mount \(target, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                lastError = error
            }
        }
        if mounted.isEmpty {
            _ = try? await Self.runHdiutilDetach(hdiResult.parentDevice)
            throw lastError ?? FSKitError.processFailed(exitCode: -1, stderr: "All DA mounts failed")
        }
        imageEject.register(attachment: .hdiutil(hdiResult.parentDevice),
                            devices: mounted.map(\.device), mountPaths: mounted.compactMap(\.mountPoint))
        return mounted
    }

    /// Multi-partition attach: probe the image's partition table, then
    /// mount every supported partition via Disk Arbitration (no root).
    /// diskarbitrationd handles the privileged mount(2) and invokes
    /// Apple drivers (FAT32/exFAT/HFS+/APFS) or our FSKit extensions
    /// (ext4/NTFS) depending on what probing discovers on each slice.
    ///
    /// For raw images: hdiutil attach turns the file into block devices,
    /// then DA mounts each slice. The fd-inheritance path (`imageURL`)
    /// lets hdiutil read the file via our in-process security-scoped
    /// access instead of needing its own open() permission.
    ///
    /// For container images (qcow2/vhd/vhdx/vmdk): Apple drivers need
    /// block devices and are skipped. Our FSKit extensions handle the
    /// container format internally.
    ///
    /// Returns every volume mounted, with the mount point DA reports for it.
    /// DA mounts each one at its own label, so there is no prefix to pass.
    func attachAllPartitions(imagePath source: String,
                             imageURL: URL? = nil,
                             partitions: [DiskProbeResult.Partition],
                             container: String = "raw") async throws -> [MountedVolume] {
        let route = ImageAttachmentRoute(container: container)
        let hdiutilCompatible = route == .hdiutil

        struct Classified {
            var supported: [(part: DiskProbeResult.Partition, fs: String)] = []
            var skipped: [DiskProbeResult.Partition] = []
        }
        var c = Classified()
        for part in partitions {
            // DiskJockey's own filesystems, through their FSKit extensions
            // (the extension key doubles as the mount fsType), then Apple's,
            // on either attachment route (diskjockey#351, #486).
            if let fs = route.mountType(forProbeKind: part.fsKind) {
                c.supported.append((part, fs))
            } else {
                c.skipped.append(part)
            }
        }
        for s in c.skipped {
            logger.info("skip partition \(s.index) (\(s.fsKind, privacy: .public)): no driver (container=\(container, privacy: .public))")
        }
        if c.supported.isEmpty { return [] }

        guard route != .unsupported else {
            throw FSKitError.processFailed(exitCode: -1,
                stderr: "\(container.uppercased()): no attachment route for this container.")
        }
        guard let session = DASessionCreate(kCFAllocatorDefault) else {
            throw FSKitError.processFailed(exitCode: -1, stderr: "Failed to create DA session")
        }
        DASessionSetDispatchQueue(session, .global(qos: .userInitiated))

        // hdiutil attaches raw, VHD and VMDK images and mounts read-write;
        // qcow2 and VHDX attach through the agent's owned DriverKit media
        // and mount read-only (diskjockey#479).
        let partitionSpans = c.supported.map {
            PartitionSpan(index: $0.part.index, start: $0.part.start, length: $0.part.length)
        }
        let requestedIndices = c.supported.map(\.part.index)
        let steps: ImageMountSteps<ImageAttachment, MountedVolume>
        var ejectAttachment: ImageEjectAttachment?
        if hdiutilCompatible {
            steps = ImageMountSteps(
                attach: {
                    // The fd-inheritance path avoids the sandbox block that
                    // prevents hdiutil from opening security-scoped URLs.
                    let hdiResult = try await Self.runHdiutilAttach(at: source, imageURL: imageURL)
                    ejectAttachment = .hdiutil(hdiResult.parentDevice)
                    self.logger.info("hdiutil attach \(source, privacy: .public) -> \(hdiResult.parentDevice, privacy: .public) (\(hdiResult.slices.count, privacy: .public) slices)")
                    return .hdiutil(hdiResult)
                },
                waitForPartitions: { attachment, _ in
                    guard case .hdiutil(let hdiResult) = attachment else {
                        throw FSKitError.processFailed(exitCode: -1,
                            stderr: "hdiutil attachment missing for partition mapping")
                    }
                    var spans: [SliceSpan] = []
                    for slice in hdiResult.slices {
                        guard let bsd = Self.bsdName(of: slice),
                              let range = Self.mediaRange(ofBSDName: bsd) else {
                            throw FSKitError.processFailed(exitCode: -1,
                                stderr: "could not read byte range of \(slice)")
                        }
                        spans.append(SliceSpan(device: slice, start: range.offset, length: range.size))
                    }
                    guard let mapped = PartitionSliceMap.match(
                        partitionIndices: requestedIndices,
                        partitions: partitionSpans,
                        slices: spans
                    ) else {
                        throw FSKitError.processFailed(exitCode: -1,
                            stderr: "hdiutil slices did not match the probed partition ranges one-to-one")
                    }
                    return mapped
                },
                mount: { try await self.mountLogged($0, readOnly: $1, session: session) },
                detach: { attachment in
                    guard case .hdiutil(let hdiResult) = attachment else { return }
                    self.logger.info("attachAllPartitions \(source, privacy: .public): all DA mounts failed")
                    _ = try? await Self.runHdiutilDetach(hdiResult.parentDevice)
                })
        } else {
            guard let imageURL else {
                throw FSKitError.processFailed(exitCode: -1,
                    stderr: "\(container.uppercased()): the DriverKit route needs the image's URL.")
            }
            steps = ImageMountSteps(
                attach: {
                    // The first virtual image is what activates the dext;
                    // nothing at launch asks the user to approve a driver.
                    try await SystemExtensionActivator.shared.activate()
                    let owned = try await DriverKitImageAttachment.attach(imageURL: imageURL)
                    ejectAttachment = .driverKit(owned.attachmentID)
                    self.logger.info("DriverKit attach \(source, privacy: .public) -> \(owned.device, privacy: .public) (attachment \(owned.attachmentID, privacy: .public))")
                    return .driverKit(owned)
                },
                waitForPartitions: { attachment, indices in
                    guard case .driverKit(let owned) = attachment else { return [:] }
                    return try await Self.waitForSlices(of: owned.device, indices: indices, session: session)
                },
                mount: { try await self.mountLogged($0, readOnly: $1, session: session) },
                detach: { attachment in
                    guard case .driverKit(let owned) = attachment else { return }
                    do { try await owned.detach() } catch {
                        self.logger.error("DriverKit detach \(owned.attachmentID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    }
                })
        }
        let mounted = try await ImageMountSequence.run(route: route,
                                                       partitions: requestedIndices,
                                                       steps: steps)
        if let ejectAttachment, !mounted.isEmpty {
            imageEject.register(attachment: ejectAttachment, devices: mounted.map(\.device),
                                mountPaths: mounted.compactMap(\.mountPoint))
        }
        return mounted
    }

    /// What `attachAllPartitions` attached, so cleanup detaches the same thing.
    enum ImageAttachment {
        case hdiutil(HdiutilAttachResult)
        case driverKit(DriverKitImageAttachment)
    }

    private func mountLogged(_ device: String, readOnly: Bool,
                                    session: DASession) async throws -> MountedVolume {
        do {
            let volume = try await Self.mountSliceWithDA(device, session: session, readOnly: readOnly)
            logger.info("DA mounted \(device, privacy: .public) -> \(volume.described, privacy: .public)")
            return volume
        } catch {
            logger.error("DA mount \(device, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// How long the DriverKit route waits for its media's partitions to
    /// reach Disk Arbitration before detaching.
    static let driverKitMediaTimeout: Duration = .seconds(15)

    /// A qcow2 or VHDX image holding a bare filesystem, with no partition
    /// table (diskjockey#515): the owned DriverKit media is the filesystem,
    /// so once it reaches Disk Arbitration the whole disk mounts read-only.
    /// Media that never appears, or a refused mount, detaches the attachment.
    private func attachWholeDiskDriverKit(imageURL: URL?,
                                          container: String) async throws -> MountedVolume {
        guard let imageURL else {
            throw FSKitError.processFailed(exitCode: -1,
                stderr: "\(container.uppercased()): the DriverKit route needs the image's URL.")
        }
        guard let session = DASessionCreate(kCFAllocatorDefault) else {
            throw FSKitError.processFailed(exitCode: -1, stderr: "Failed to create DA session")
        }
        DASessionSetDispatchQueue(session, .global(qos: .userInitiated))
        var ejectAttachment: ImageEjectAttachment?
        let steps = ImageMountSteps<DriverKitImageAttachment, MountedVolume>(
            attach: {
                try await SystemExtensionActivator.shared.activate()
                let owned = try await DriverKitImageAttachment.attach(imageURL: imageURL)
                ejectAttachment = .driverKit(owned.attachmentID)
                self.logger.info("DriverKit attach \(imageURL.path, privacy: .public) -> \(owned.device, privacy: .public) (attachment \(owned.attachmentID, privacy: .public), whole disk)")
                return owned
            },
            waitForPartitions: { _, _ in [:] },
            mount: { try await self.mountLogged($0, readOnly: $1, session: session) },
            detach: { owned in
                do { try await owned.detach() } catch {
                    self.logger.error("DriverKit detach \(owned.attachmentID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                }
            },
            wholeDisk: { owned in try await Self.waitForWholeDisk(owned.device, session: session) })
        let mounted = try await ImageMountSequence.runWholeDisk(route: .driverKit, steps: steps)
        if let ejectAttachment {
            imageEject.register(attachment: ejectAttachment, devices: [mounted.device],
                                mountPaths: [mounted.mountPoint].compactMap { $0 })
        }
        return mounted
    }

    /// Wait until DA describes a DriverKit attachment's whole disk, and
    /// return its device, or throw at the timeout.
    private static func waitForWholeDisk(_ whole: String, session: DASession) async throws -> String {
        let base = whole.hasPrefix("/dev/") ? String(whole.dropFirst(5)) : whole
        let clock = ContinuousClock()
        let deadline = clock.now + driverKitMediaTimeout
        while true {
            if let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, base),
               DADiskCopyDescription(disk) != nil {
                return "/dev/\(base)"
            }
            guard clock.now < deadline else {
                throw FSKitError.processFailed(exitCode: -1,
                    stderr: "DriverKit media \(base) did not appear within \(driverKitMediaTimeout)")
            }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Wait until DA describes each selected partition of a DriverKit
    /// attachment (`<whole>s<index + 1>`), or throw at the timeout.
    private static func waitForSlices(of whole: String, indices: [Int],
                                      session: DASession) async throws -> [Int: String] {
        let base = whole.hasPrefix("/dev/") ? String(whole.dropFirst(5)) : whole
        let wanted = Dictionary(uniqueKeysWithValues: indices.map { ($0, "/dev/\(base)s\($0 + 1)") })
        let clock = ContinuousClock()
        let deadline = clock.now + driverKitMediaTimeout
        while true {
            let ready = wanted.values.allSatisfy { device in
                guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session,
                                                         String(device.dropFirst(5))) else { return false }
                return DADiskCopyDescription(disk) != nil
            }
            if ready { return wanted }
            guard clock.now < deadline else {
                throw FSKitError.processFailed(exitCode: -1,
                    stderr: "DriverKit media \(base) did not present its partitions within \(driverKitMediaTimeout)")
            }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    /// hdiutil-attach result. The parent is the whole-disk node, slices
    /// are individual partition nodes (each is mountable via Apple's
    /// driver).
    struct HdiutilAttachResult {
        let parentDevice: String       // e.g. "/dev/disk5"
        let slices: [String]           // e.g. ["/dev/disk5s1", "/dev/disk5s2"]
    }

    static func runHdiutilAttach(at path: String, imageURL: URL? = nil) async throws -> HdiutilAttachResult {
        return try await DJAgentClient.shared.attachImage(atPath: path, imageURL: imageURL)
    }

    static func runHdiutilDetach(_ device: String) async throws {
        try await DJAgentClient.shared.detachDevice(device)
    }

    /// The BSD name for a /dev/diskN[sM] device path, or nil if malformed.
    static func bsdName(of device: String) -> String? {
        let name = device.hasPrefix("/dev/") ? String(device.dropFirst(5)) : device
        guard !name.isEmpty, !name.contains("/") else { return nil }
        return name
    }

    /// Byte offset and length of an attached slice, read from IOKit's
    /// IOMedia node (`Base` and `Size`). Used to match hdiutil slices to
    /// probed partitions by byte range, never by slice number.
    static func mediaRange(ofBSDName bsd: String) -> (offset: UInt64, size: UInt64)? {
        let service: io_service_t = bsd.withCString { name in
            guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, name) else { return 0 }
            return IOServiceGetMatchingService(kIOMainPortDefault, matching)
        }
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let baseRef = IORegistryEntryCreateCFProperty(
                  service, "Base" as CFString, kCFAllocatorDefault, 0),
              let sizeRef = IORegistryEntryCreateCFProperty(
                  service, "Size" as CFString, kCFAllocatorDefault, 0),
              let base = baseRef.takeRetainedValue() as? NSNumber,
              let size = sizeRef.takeRetainedValue() as? NSNumber else { return nil }
        return (base.uint64Value, size.uint64Value)
    }

    // MARK: - Disk Arbitration helpers

    private final class DACallbackBox {
        let resume: (Error?) -> Void
        init(_ resume: @escaping (Error?) -> Void) { self.resume = resume }
    }

    /// Mount a block device via Disk Arbitration. diskarbitrationd runs as root
    /// and handles the privileged mount(2) call — the sandboxed app needs no
    /// elevated privileges. For FSKit-registered filesystems (ext4, NTFS) the
    /// daemon probes installed extensions and invokes the appropriate one.
    ///
    /// Returns the mount point DA's description reports once the mount has
    /// completed: DA chose it, so DA is the only authority on where it is.
    private static func mountSliceWithDA(_ bsdName: String, session: DASession,
                                         readOnly: Bool = false) async throws -> MountedVolume {
        let devName = bsdName.hasPrefix("/dev/") ? String(bsdName.dropFirst(5)) : bsdName
        guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, devName) else {
            throw FSKitError.processFailed(exitCode: -1, stderr: "DA: no disk object for \(bsdName)")
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let box = DACallbackBox { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
            let ptr = Unmanaged.passRetained(box).toOpaque()
            let cb: DADiskMountCallback = { (_, dissenter, ctx) in
                guard let ctx else { return }
                let b = Unmanaged<DACallbackBox>.fromOpaque(ctx).takeRetainedValue()
                if let d = dissenter {
                    let code = DADissenterGetStatus(d)
                    let msg = (DADissenterGetStatusString(d) as String?) ?? "DA error \(code)"
                    b.resume(FSKitError.processFailed(exitCode: code, stderr: msg))
                } else {
                    b.resume(nil)
                }
            }
            // Request the access explicitly. Without "rw", diskarbitrationd
            // treats disk images and removable media as read-only by default, which
            // causes FSBlockDeviceResource.isWritable to return false and the FSKit
            // extension to see a read-only resource. DriverKit images ask for "rdonly".
            var args: [Unmanaged<CFString>?] = [Unmanaged.passRetained((readOnly ? "rdonly" : "rw") as CFString), nil]
            DADiskMountWithArguments(disk, nil, DADiskMountOptions(kDADiskMountOptionDefault), cb, ptr, &args)
            args[0]?.release()
        }
        return MountedVolume(device: bsdName, mountPoint: mountedPath(of: bsdName, session: session))
    }

    /// Query the mount path of an already-mounted block device from DA.
    private static func mountedPath(of bsdName: String, session: DASession) -> String? {
        let devName = bsdName.hasPrefix("/dev/") ? String(bsdName.dropFirst(5)) : bsdName
        guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, devName),
              let desc = DADiskCopyDescription(disk) as NSDictionary?,
              let url  = desc[kDADiskDescriptionVolumePathKey] as? URL else { return nil }
        return url.path
    }

    /// Run the staged blk.probe binary against `path` and return its
    /// JSON-decoded result. Throws if the binary is missing or fails.
    static func runDiskProbe(at path: String) throws -> DiskProbeResult {
        guard let probe = locateBlkProbeBinary() else {
            throw FSKitError.processFailed(exitCode: -1, stderr: "blk.probe binary not found in app bundle or lib/blk.probe/")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: probe)
        proc.arguments = [path]
        // Draining stdout to EOF and only then stderr is still a
        // deadlock: if the child fills stderr while this side is blocked
        // on stdout, each waits for the other one stream over. The
        // runner reads both concurrently.
        let result = try ProcessRunner.run(proc)
        if result.status != 0 {
            throw FSKitError.processFailed(exitCode: result.status, stderr: result.stderrText)
        }
        return try JSONDecoder().decode(DiskProbeResult.self, from: result.stdout)
    }

    /// Find the blk.probe binary. Checks (in order):
    ///   1. App bundle Resources (the shipped path)
    ///   2. `lib/blk.probe/blk.probe` relative to the project root, by
    ///      walking up from this source file. Lets dev builds work
    ///      without an Xcode "Copy Files" build phase.
    private static func locateBlkProbeBinary() -> String? {
        if let url = Bundle.main.url(forResource: "blk.probe", withExtension: nil),
           FileManager.default.isExecutableFile(atPath: url.path) {
            return url.path
        }
        // Walk up from #filePath looking for "lib/blk.probe/blk.probe".
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("lib/blk.probe/blk.probe").path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
            dir = dir.deletingLastPathComponent()
            if dir.path == "/" { break }
        }
        return nil
    }

    // MARK: - Detach

    /// Both UI eject entry points use the attachment retained at mount time.
    /// The agent's owned detach unmounts all volumes before removing media;
    /// no DriverKit or privileged unmount operation runs in the sandbox.
    func ejectImage(mountPath: String, device: String? = nil) async throws -> Bool {
        var bsd = device
        if bsd == nil, let session = DASessionCreate(kCFAllocatorDefault),
           let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session,
                                                URL(fileURLWithPath: mountPath) as CFURL),
           let name = DADiskGetBSDName(disk) {
            bsd = String(cString: name)
        }
        return try await imageEject.eject(mountPath: mountPath, device: bsd,
            detachDriverKit: { try await DJAgentClient.shared.detachDriverKitImage($0) },
            detachHdiutil: { try await Self.runHdiutilDetach($0) })
    }

    /// Unmount a volume under /Volumes via NSWorkspace. NSWorkspace routes
    /// through diskarbitrationd which handles the privileged umount(2) call
    /// — no root required in the sandboxed app.
    func detach(name: String) async throws {
        try Self.validateMountName(name)
        let url = URL(fileURLWithPath: "/Volumes/\(name)")
        logger.info("detach \(url.path, privacy: .public)")
        if try await ejectImage(mountPath: url.path) { return }
        try NSWorkspace.shared.unmountAndEjectDevice(at: url)
    }

    // MARK: - Helpers

    private static func validateMountName(_ name: String) throws {
        guard !name.isEmpty, !name.contains("/"), !name.contains("..") else {
            throw FSKitError.invalidMountName(name)
        }
    }

}

// MARK: - User-facing menu helper

@MainActor
enum FSKitAttachController {
    /// Opens a file picker for an ext4 image then triggers `attach`.
    /// Meant to be called from a menu item; runs async, surfaces errors via
    /// `NSAlert`.
    /// Prompt the user to pick an active mount under /Volumes and unmount it.
    static func promptAndDetach(logRepository: LogRepository? = nil) {
        let panel = NSOpenPanel()
        panel.title = "Choose a volume to detach"
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Pick the /Volumes/<name> entry to unmount."
        guard panel.runModal() == .OK, let url = panel.url else { return }

        // /Volumes/<name> → just <name>.
        let name = url.lastPathComponent
        logRepository?.logFSKit("detach requested for /Volumes/\(name)", category: "info")
        Task { @MainActor in
            do {
                try await FSKitMountService.shared.detach(name: name)
                logRepository?.logFSKit("detached /Volumes/\(name)", category: "info")
                let ok = NSAlert()
                ok.messageText = "Detached /Volumes/\(name)"
                ok.runModal()
            } catch {
                logRepository?.logFSKit(
                    "detach /Volumes/\(name) failed: \(error.localizedDescription)",
                    category: "error")
                let fail = NSAlert(error: error)
                fail.runModal()
            }
        }
    }

    /// Container types we recognise wrapping a filesystem. The extension
    /// itself unwraps the container (peeks the same magic on its
    /// FSBlockDeviceResource and stacks the appropriate reader before
    /// handing the device down to the FS driver). Host only needs the
    /// label so we can prompt the user for the inner FS.
    enum DetectedContainer { case qcow2, vhd, vhdx, vmdk

        var label: String {
            switch self {
            case .qcow2: return "QCOW2"
            case .vhd:   return "VHD"
            case .vhdx:  return "VHDX"
            case .vmdk:  return "VMDK"
            }
        }
    }

    /// Probe the first KB or so of a file to identify which FSKit
    /// driver should mount it. Returns `(fsType, container)` —
    /// - `fsType` is a known FSKit short name ("ext4"/"ntfs") when the
    ///   filesystem is directly recognisable at offset 0;
    /// - `container` is set when the file is a known disk-image
    ///   wrapper (qcow2) and the inner filesystem can't be sniffed
    ///   from raw bytes.
    /// Both nil → unknown raw image, caller falls back to user pick.
    static func detectFSType(at url: URL) -> (fsType: String?, container: DetectedContainer?) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return (nil, nil) }
        defer { try? handle.close() }

        // Container detection at offset 0:
        //   QCOW2 — "QFI\xfb"     (51 46 49 fb)
        //   VHDX  — "vhdxfile"    (8 bytes)
        //   VMDK  — "KDMV"        (4 bytes; monolithicSparse)
        //   VHD   — footer-at-end with "conectix" cookie. Dynamic /
        //           differencing VHDs also have a footer COPY at offset
        //           0; fixed VHDs only have the trailing footer. Probing
        //           the trailing 512 covers all three modes.
        if let head = try? handle.read(upToCount: 16), head.count >= 11 {
            if head.count >= 4
                && head[0] == 0x51 && head[1] == 0x46
                && head[2] == 0x49 && head[3] == 0xFB {
                return (nil, .qcow2)
            }
            if head.count >= 8 && head.subdata(in: 0..<8) == Data("vhdxfile".utf8) {
                return (nil, .vhdx)
            }
            if head.count >= 4 && head.subdata(in: 0..<4) == Data("KDMV".utf8) {
                return (nil, .vmdk)
            }
            // Dynamic / differencing VHD: footer copy at offset 0 too.
            if head.count >= 8 && head.subdata(in: 0..<8) == Data("conectix".utf8) {
                return (nil, .vhd)
            }

            // NTFS: bytes [3, 11) of sector 0 are "NTFS    " (OEM ID).
            let oem = head.subdata(in: 3..<11)
            if oem == Data("NTFS    ".utf8) { return ("ntfs", nil) }
        }

        // Fixed VHD: footer at file_size - 512, cookie "conectix".
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.uint64Value, size >= 512 {
            do {
                try handle.seek(toOffset: size - 512)
                if let footer = try handle.read(upToCount: 8),
                   footer == Data("conectix".utf8) {
                    return (nil, .vhd)
                }
            } catch { /* fall through to ext4 probe */ }
        }

        // Any filesystem the app ships an extension for, by the classifier
        // the partition probe uses (diskjockey#351).
        do {
            try handle.seek(toOffset: 0)
            if let head = try handle.read(upToCount: Int(SwiftPartitionProbe.sniffWindow)),
               let key = ShippedFilesystems.extensionKey(
                   forProbeKind: SwiftPartitionProbe.classify(head)) {
                return (key, nil)
            }
        } catch {
            return (nil, nil)
        }

        // ext4: superblock magic 0xEF53 at byte offset 1080 (0x438),
        // little-endian.
        do {
            try handle.seek(toOffset: 1080)
            if let magic = try handle.read(upToCount: 2),
               magic.count == 2, magic[0] == 0x53, magic[1] == 0xEF {
                return ("ext4", nil)
            }
        } catch {
            return (nil, nil)
        }

        return (nil, nil)
    }

    /// Single entry point for "user pointed us at a disk image, mount
    /// it." Used by both the sidebar "Add Disk Image" button and the
    /// drag-and-drop handler. First probes the partition table via the
    /// staged blk.probe binary — if there's an MBR/GPT with supported
    /// partitions, mounts each one separately, where DA puts it (its own
    /// label under /Volumes). Falls back to whole-device mount when probe
    /// fails or finds no partition table.
    static func attachUserPickedImage(at url: URL, logRepository: LogRepository? = nil) {
        // Try blk.probe first — it handles containers (qcow2/vhd/vhdx/vmdk)
        // and raw images with MBR/GPT tables or a single filesystem.
        let probe: DiskProbeResult?
        do {
            probe = try FSKitMountService.runDiskProbe(at: url.path)
        } catch {
            logRepository?.logFSKit("blk.probe failed for \(url.lastPathComponent): \(error)", category: "warn")
            probe = nil
        }

        // Multi-partition path: MBR or GPT with at least one partition.
        if let probe, probe.table != "none", !probe.partitions.isEmpty {
            attachMultiPartition(url: url, probe: probe, logRepository: logRepository)
            return
        }

        // Single-FS path. Prefer blk.probe's whole-device sniff (sees through
        // container formats) then fall back to direct magic-byte detection.
        let detected = detectFSType(at: url)
        let resolvedFsType: String? = {
            if let kind = probe?.deviceFsKind,
               let key = ShippedFilesystems.extensionKey(forProbeKind: kind) {
                return key
            }
            return detected.fsType
        }()

        // Disk Arbitration picks the driver by probing, and takes no
        // filesystem type, so there is nothing to ask the user to choose: an
        // image nothing here recognised is offered as "mount anyway", and
        // macOS decides.
        if resolvedFsType == nil {
            let ask = NSAlert()
            switch detected.container {
            case .some(let kind):
                ask.messageText = "\(kind.label) disk image detected"
                ask.informativeText = "\(url.lastPathComponent) is a \(kind.label) container. macOS probes what is inside it and mounts it with whichever installed driver recognises the filesystem, or reports that none does."
            case .none:
                ask.messageText = "Couldn't detect filesystem"
                ask.informativeText = "\(url.lastPathComponent) doesn't look like a raw ext4 or NTFS partition image. macOS can still probe it and mount it with whichever installed driver recognises it, or report that none does."
            }
            ask.addButton(withTitle: "Mount Anyway")
            ask.addButton(withTitle: "Cancel")
            guard ask.runModal() == .alertFirstButtonReturn else { return }
        }

        let probed = resolvedFsType.map { " (probed as \($0))" } ?? ""
        logRepository?.logFSKit("attach requested: \(url.path)\(probed)", category: "info")
        Task { @MainActor in
            do {
                let mounted = try await FSKitMountService.shared.attach(
                    imagePath: url.path, imageURL: url, container: probe?.container ?? "raw")
                logRepository?.logFSKit(
                    "mounted \(url.path) at \(mounted.map(\.described).joined(separator: ", "))",
                    category: "info")
            } catch {
                logRepository?.logFSKit(
                    "mount \(url.path) failed: \(error.localizedDescription)",
                    category: "error")
                let fail = NSAlert(error: error)
                fail.runModal()
            }
        }
    }

    /// Multi-partition flow. Show the user the partition list (with
    /// supported / skipped breakdown) and mount everything we can in
    /// one privileged shell invocation.
    private static func attachMultiPartition(url: URL,
                                             probe: DiskProbeResult,
                                             logRepository: LogRepository?) {
        // DiskJockey-shipped drivers: every FSKit extension the app ships
        // (ShippedFilesystems). Apple-shipped drivers: FAT16/FAT32
        // (mount_msdos), exFAT (mount_exfat), HFS+ (mount_hfs), APFS
        // (mount_apfs), reachable from any container with an attachment
        // route — hdiutil for raw/VHD/VMDK, DriverKit read-only for
        // qcow2/VHDX (diskjockey#486).
        let ourKinds = ShippedFilesystems.probeKinds
        let appleKinds: Set<String> = ["fat32", "fat16", "exfat", "hfs_plus", "apfs"]
        let containerSupportsApple = ImageAttachmentRoute(container: probe.container).reachesAppleFilesystems
        func isSupported(_ p: DiskProbeResult.Partition) -> Bool {
            if ourKinds.contains(p.fsKind) { return true }
            if appleKinds.contains(p.fsKind) && containerSupportsApple { return true }
            return false
        }
        let supported = probe.partitions.filter(isSupported)
        let skipped = probe.partitions.filter { !isSupported($0) }

        if supported.isEmpty {
            let alert = NSAlert()
            alert.messageText = "No mountable partitions"
            var msg = "\(url.lastPathComponent) has \(probe.partitions.count) partition(s) (\(probe.table.uppercased())) but none can be mounted."
            if !containerSupportsApple {
                let appleInside = probe.partitions.filter { appleKinds.contains($0.fsKind) }
                if !appleInside.isEmpty {
                    msg += " \(appleInside.count) FAT32/exFAT/HFS+/APFS partition(s) require a raw, VHD, VMDK, qcow2 or VHDX source. Convert with a disk-image converter tool (e.g. `qemu-img convert -O raw`)."
                }
            }
            alert.informativeText = msg
            alert.runModal()
            return
        }

        let lines = probe.partitions.map { p -> String in
            let support = isSupported(p) ? "✓" : "—"
            let label = p.label.flatMap { $0.isEmpty ? nil : " \"\($0)\"" } ?? ""
            let mb = String(format: "%.1f", Double(p.length) / (1024 * 1024))
            let driver: String
            if ourKinds.contains(p.fsKind) { driver = " — DiskJockey driver" }
            else if appleKinds.contains(p.fsKind) && containerSupportsApple { driver = " — Apple driver via hdiutil" }
            else if appleKinds.contains(p.fsKind) { driver = " — needs raw/VHD/VMDK source" }
            else { driver = " — no driver" }
            return "  \(support) p\(p.index): \(p.fsKind)\(label), \(mb) MiB\(driver)"
        }.joined(separator: "\n")

        let alert = NSAlert()
        alert.messageText = "\(plural(probe.partitions.count, "partition")) detected (\(probe.table.uppercased()))"
        var info = "\(url.lastPathComponent) (\(probe.container)):\n\(lines)\n\nWill mount \(plural(supported.count, "partition")). Each volume will appear under its own label in /Volumes."
        if !skipped.isEmpty {
            info += "\n\(plural(skipped.count, "partition")) skipped."
        }
        alert.informativeText = info
        alert.addButton(withTitle: "Mount All")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        logRepository?.logFSKit(
            "attach-all-partitions \(probe.container) \(supported.count)p: \(url.path)",
            category: "info")
        Task { @MainActor in
            do {
                let mounted = try await FSKitMountService.shared.attachAllPartitions(
                    imagePath: url.path,
                    imageURL: url,
                    partitions: probe.partitions,
                    container: probe.container)
                logRepository?.logFSKit(
                    "mounted \(mounted.count) partition(s): \(mounted.map(\.described).joined(separator: ", "))",
                    category: "info")
            } catch {
                logRepository?.logFSKit(
                    "attach-all-partitions failed: \(error.localizedDescription)",
                    category: "error")
                let fail = NSAlert(error: error)
                fail.runModal()
            }
        }
    }

    /// Open a file picker then route through `attachUserPickedImage`.
    /// Entry point for the sidebar "Add Disk Image" button and the File menu.
    static func promptAndAttachAuto(logRepository: LogRepository? = nil) {
        let panel = NSOpenPanel()
        panel.title = "Choose a disk image"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Pick a disk image to mount. Filesystem will be detected automatically."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            var probe: DiskProbeResult? = SwiftPartitionProbe.probe(at: url)
            if probe == nil {
                probe = try? await DJAgentClient.shared.probeImage(atPath: url.path)
            }
            if let p = probe, p.table != "none", !p.partitions.isEmpty {
                attachMultiPartition(url: url, probe: p, logRepository: logRepository)
                return
            }
            attachUserPickedImage(at: url, logRepository: logRepository)
        }
    }
}

// MARK: - Helpers

private func plural(_ n: Int, _ word: String) -> String {
    n == 1 ? "1 \(word)" : "\(n) \(word)s"
}

// MARK: - LogRepository convenience

extension LogRepository {
    /// Append a user-visible log entry tagged with the FSKit source.
    ///
    /// WRITTEN THROUGH AppLog, NOT STRAIGHT INTO THE ARRAY, and the
    /// difference is the whole reason this comment is long.
    ///
    /// `LogRepository` is an in-memory store: `addLogEntry` inserts into a
    /// published array for the Logs panel and touches nothing else. Every
    /// message the attach/detach flow produced therefore existed only inside
    /// the running process — not in `app.ndjson`, not in the unified log,
    /// gone the moment the app quit. On 2026-09-10 a user reported "I try to
    /// add a disk image and nothing happens", and the whole flow had left no
    /// trace anywhere on disk to read: the helper it depends on was missing,
    /// the throw was caught, the message went into an array nobody could see
    /// from outside, and diagnosing it took hours of guessing instead of one
    /// `grep`.
    ///
    /// `AppLog` writes the NDJSON file in the shared container, and
    /// `LogTailService` watches that directory and feeds every `*.ndjson`
    /// line back into this very repository — so routing through it keeps the
    /// Logs panel working AND leaves the evidence on disk. One path, not two,
    /// so there is nothing to keep in step.
    fileprivate func logFSKit(_ message: String, category: String) {
        let level: AppLogLevel
        switch category {
        case "error": level = .error
        case "warn":  level = .warn
        case "debug": level = .debug
        default:      level = .info
        }
        AppLog.shared.event(kind: "app.fskit", fields: ["source": "FSKit"],
                            level: level, message: message,
                            scope: AppLogScope.lifecycle)
    }
}
