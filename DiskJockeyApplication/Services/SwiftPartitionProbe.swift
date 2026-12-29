import Foundation

/// Native Swift partition-table probe. Reads directly from the URL
/// (respects security-scoped access — no subprocess), so it works even in
/// the MAS sandbox where a child process can't open a file the parent got
/// via drag-and-drop or the Open panel.
///
/// Handles raw .img / .dd files (MBR and GPT). Container formats (QCOW2,
/// VHD, VHDX, VMDK) are not decompressed here — fall back to blk.probe
/// for those.
///
/// Note: the magic-byte / superblock constants below are the authoritative
/// source in Swift. Long-term intent is to push filesystem detection into
/// rust-partitions so the Rust layer owns all signature knowledge.
enum SwiftPartitionProbe {

    // MARK: - Filesystem signature constants

    /// All magic bytes and superblock offsets used by `classify`.
    /// Grouped by filesystem family so they can be validated against spec.
    private enum FSMagic {
        // MBR boot-sector signature — last two bytes of the 512-byte sector.
        // Ref: IBM PC BIOS convention; same bytes appear in each VBR.
        static let bootSectorSignature: [UInt8] = [0x55, 0xAA]
        static let bootSectorSignatureOffset = 510

        // SquashFS magic at offset 0 ("hsqs" LE).
        static let squashfsBytes: [UInt8] = [0x68, 0x73, 0x71, 0x73]

        // EROFS: superblock magic 0xE0F5E1E2 (EROFS_SUPER_MAGIC_V1)
        // little-endian, at absolute byte 1024 (the superblock starts at
        // 1024; s_magic is its first field). On disk → bytes E2 E1 F5 E0.
        // Matches the authoritative probe in ErofsFileSystem.probeResource.
        static let erofsSuperblockOffset = 1024
        static let erofsBytes: [UInt8] = [0xE2, 0xE1, 0xF5, 0xE0]

        // XFS: "XFSB" at byte 0 (sb_magicnum, big-endian), and sb_blocksize
        // beside it a power of two from 512 to 64 KiB -- the rule blk.probe
        // applies, which keeps a stray "XFSB" from naming a filesystem.
        static let xfsBytes: [UInt8] = Array("XFSB".utf8)

        // Btrfs: the primary superblock is at 64 KiB, its magic "_BHRfS_M"
        // 64 bytes in, and `bytenr` 48 bytes in names the superblock's own
        // offset, so a mirror copy or a stray magic is not taken for it.
        static let btrfsSuperblockOffset = 0x10000
        static let btrfsBytes: [UInt8] = Array("_BHRfS_M".utf8)

        // bcachefs: a 16-byte magic at offset 0x18 of the superblock, which
        // starts at byte 4096 (sector 8). Matches the authoritative probe
        // in DiskJockeyBCACHEFS (BcachefsSuperblock).
        static let bcachefsMagicOffset = 4096 + 0x18
        static let bcachefsMagic: [UInt8] = [
            0xc6, 0x85, 0x73, 0xf6, 0x66, 0xce, 0x90, 0xa9,
            0xd9, 0x6a, 0x60, 0xcf, 0x80, 0x3d, 0xf7, 0xef,
        ]

        // QCOW2: "QFI\xfb" at offset 0 (magic + version marker).
        static let qcow2Bytes: [UInt8] = [0x51, 0x46, 0x49, 0xFB]

        // ext2/3/4: 0xEF53 little-endian at absolute byte 1080
        // (superblock starts at 1024; s_magic is at superblock offset 56).
        static let extSuperblockOffset = 1080
        static let extMagic: UInt16 = 0xEF53
        // Superblock-relative offsets for feature flags.
        static let extSuperblockBase    = 1024
        static let extCompatFlagOffset  = 0x5C   // s_feature_compat
        static let extIncompatFlagOffset = 0x60  // s_feature_incompat
        // ext4 incompatible features that distinguish it from ext2/3.
        // Ref: fs/ext4/ext4.h EXT4_FEATURE_INCOMPAT_*.
        static let ext4IncompatFlags: UInt32 =
            0x0040  // EXTENTS
          | 0x0080  // 64BIT
          | 0x0100  // MMP
          | 0x0200  // FLEX_BG
          | 0x0400  // EA_INODE
          | 0x1000  // DIRDATA
          | 0x2000  // CSUM_SEED
          | 0x4000  // LARGEDIR
          | 0x8000  // INLINE_DATA
        // ext3 compat flag: COMPAT_HAS_JOURNAL.
        static let ext3HasJournalFlag: UInt32 = 0x0004

        // HFS+: volume header magic 'H+' (0x482B) or 'HX' (0x4858) at offset 1024.
        static let hfsPlusOffset = 1024

        // APFS: 'NXSB' superblock magic at offset 32.
        static let apfsOffset = 32

        // Linux swap: "SWAPSPACE2" occupies the last 10 bytes of the first page.
        // The page size varies by kernel config; probe each common value.
        static let swapSignature = Array("SWAPSPACE2".utf8)
        static let swapPageSizes = [4096, 8192, 16384, 32768, 65536]

        // ISO 9660: Primary Volume Descriptor marker 'CD001' at offset 0x8001.
        static let iso9660Offset = 0x8001
    }

    // MARK: - Top-level entry point

    /// Probe `url`. Returns nil if the file can't be read or is clearly a
    /// container format that needs blk.probe.
    static func probe(at url: URL) -> DiskProbeResult? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        // Read the first sector.
        guard let sector0 = try? handle.read(upToCount: 512),
              sector0.count >= 512 else { return nil }

        let fileSize = Self.fileSize(url: url)

        // Skip known container formats — blk.probe handles those.
        if isContainerFormat(sector0: sector0, handle: handle, fileSize: fileSize) { return nil }

        // GPT: signature "EFI PART" at LBA 1 bytes 0-8.
        if let sector1 = try? readBytes(handle: handle, at: 512, count: 512),
           sector1.prefix(8).elementsEqual("EFI PART".utf8) {
            let parts = parseGPT(handle: handle, header: sector1)
            return DiskProbeResult(
                path: url.path,
                container: "raw",
                containerSizeBytes: fileSize,
                table: "gpt",
                deviceFsKind: nil,
                partitions: parts
            )
        }

        let mbrSigOffset = FSMagic.bootSectorSignatureOffset
        if sector0[mbrSigOffset] == FSMagic.bootSectorSignature[0] &&
           sector0[mbrSigOffset + 1] == FSMagic.bootSectorSignature[1] {
            // Protective MBR (single 0xEE entry) means GPT was supposed to be
            // here but the GPT header is missing or unreadable — treat as none.
            let parts = parseMBR(sector0: sector0, handle: handle)
            if !parts.isEmpty {
                return DiskProbeResult(
                    path: url.path,
                    container: "raw",
                    containerSizeBytes: fileSize,
                    table: "mbr",
                    deviceFsKind: nil,
                    partitions: parts
                )
            }
        }

        // No partition table — sniff the whole device.
        let fsKind = sniffFS(handle: handle, at: 0, maxBytes: min(fileSize, sniffWindow))
        return DiskProbeResult(
            path: url.path,
            container: "raw",
            containerSizeBytes: fileSize,
            table: "none",
            deviceFsKind: fsKind == "unknown" ? nil : fsKind,
            partitions: []
        )
    }

    // MARK: - Container detection

    private static func isContainerFormat(sector0: Data, handle: FileHandle, fileSize: UInt64) -> Bool {
        if sector0.prefix(4).elementsEqual(FSMagic.qcow2Bytes)      { return true } // QCOW2
        if sector0.prefix(8).elementsEqual("vhdxfile".utf8)          { return true } // VHDX
        if sector0.prefix(4).elementsEqual("KDMV".utf8)              { return true } // VMDK sparse
        if sector0.prefix(8).elementsEqual("conectix".utf8)          { return true } // Dynamic VHD
        if fileSize >= 512,
           let footer = try? readBytes(handle: handle, at: fileSize - 512, count: 8),
           footer.elementsEqual("conectix".utf8)                      { return true } // Fixed VHD
        return false
    }

    // MARK: - MBR parsing

    private static func parseMBR(sector0: Data, handle: FileHandle) -> [DiskProbeResult.Partition] {
        var parts: [DiskProbeResult.Partition] = []
        for i in 0..<4 {
            let entry = sector0[(446 + i * 16)...]
            let typeCode = entry[entry.startIndex + 4]
            // Skip empty, extended, and GPT-protective entries.
            guard typeCode != 0x00,
                  typeCode != 0x05, typeCode != 0x0F, typeCode != 0x85,
                  typeCode != 0xEE else { continue }

            let lbaStart = UInt64(le32(entry, offset: 8))
            let lbaCount = UInt64(le32(entry, offset: 12))
            guard lbaStart > 0, lbaCount > 0 else { continue }

            let byteStart  = lbaStart * 512
            let byteLength = lbaCount * 512

            let fsKind = sniffFS(handle: handle, at: byteStart, maxBytes: min(byteLength, sniffWindow))
            let resolved = resolveTypeCode(typeCode, sniffed: fsKind)

            parts.append(DiskProbeResult.Partition(
                index: i,
                start: byteStart,
                length: byteLength,
                fsKind: resolved,
                typeByte: Int(typeCode),
                typeGuid: "00000000-0000-0000-0000-000000000000",
                label: nil
            ))
        }
        return parts
    }

    // MARK: - GPT parsing

    private static func parseGPT(handle: FileHandle, header: Data) -> [DiskProbeResult.Partition] {
        guard header.count >= 92 else { return [] }
        let entryStartLBA = le64(header, offset: 72)
        let entryCount    = UInt64(le32(header, offset: 80))
        let entrySize     = UInt64(le32(header, offset: 84))
        guard entrySize >= 128, entrySize <= maxGPTEntrySize,
              entryCount > 0, entryCount <= maxGPTEntryCount else { return [] }

        // An entry-array LBA too large to express as a byte offset makes the
        // whole table unreadable, not just one entry of it.
        guard let entryTableStart = byteOffset(lba: entryStartLBA) else { return [] }

        var parts: [DiskProbeResult.Partition] = []
        for i in 0..<entryCount {
            let (indexOffset, indexOverflow) = i.multipliedReportingOverflow(by: entrySize)
            guard !indexOverflow else { continue }
            let (entryOffset, offsetOverflow) = entryTableStart.addingReportingOverflow(indexOffset)
            guard !offsetOverflow else { continue }

            guard let entry = try? readBytes(handle: handle, at: entryOffset,
                                             count: gptEntryReadBytes),
                  entry.count >= 56 else { continue }

            // Type GUID (first 16 bytes). All-zeros = unused entry.
            let typeBytes = Data(entry[0..<16])
            guard typeBytes.contains(where: { $0 != 0 }) else { continue }

            // A single unrepresentable entry is skipped; the rest of an
            // otherwise-parseable table still yields its partitions.
            guard let partStart = byteOffset(lba: le64(entry, offset: 32)),
                  let partEnd   = byteOffset(lba: le64(entry, offset: 40)),
                  partEnd > partStart else { continue }
            // GPT's last-LBA is inclusive, so the span is one sector more than
            // the difference — and that last sector can be what tips it over.
            let (partLength, lengthOverflow) = (partEnd - partStart).addingReportingOverflow(512)
            guard !lengthOverflow else { continue }

            let typeGuid = formatGPTGUID(typeBytes)

            // Partition name (UTF-16LE at offset 56, up to 72 bytes = 36 chars)
            let nameData = Data(entry[56..<min(entry.count, 128)])
            let label = String(bytes: nameData, encoding: .utf16LittleEndian)?
                .trimmingCharacters(in: .init(charactersIn: "\0"))
                .trimmingCharacters(in: .whitespaces)

            let fsKind = sniffFS(handle: handle, at: partStart, maxBytes: min(partLength, sniffWindow))
            let resolved = resolveGPTType(typeGuid, sniffed: fsKind)

            parts.append(DiskProbeResult.Partition(
                index: parts.count,
                start: partStart,
                length: partLength,
                fsKind: resolved,
                typeByte: 0,
                typeGuid: typeGuid,
                label: label?.isEmpty == true ? nil : label
            ))
        }
        return parts
    }

    // MARK: - Filesystem sniffing

    /// How much of a filesystem is read to name it: past the Btrfs
    /// superblock at 64 KiB, the deepest one classify reads. It was 36 KiB,
    /// which no Btrfs filesystem could be named from (diskjockey#351).
    static let sniffWindow: UInt64 = UInt64(FSMagic.btrfsSuperblockOffset + 0x100)

    /// Bounds on the GPT entry array read from an untrusted image header.
    /// Both fields are on-disk UInt32 values; without an upper bound a crafted
    /// header can ask one probe to allocate gigabytes on the main actor.
    static let maxGPTEntryCount: UInt64 = 256
    static let maxGPTEntrySize: UInt64 = 4096
    /// Only the first 128 bytes of an entry are ever read (type GUID, LBAs,
    /// and the 72-byte name).
    static let gptEntryReadBytes = 128

    // Internal for unit testing with pre-built Data buffers.
    static func sniffFS(handle: FileHandle, at offset: UInt64, maxBytes: UInt64) -> String {
        guard let buf = try? readBytes(handle: handle, at: offset, count: Int(min(maxBytes, sniffWindow))),
              !buf.isEmpty else { return "unknown" }
        return classify(buf)
    }

    // Internal so classify/classifyExt can be unit-tested without a real disk image.
    static func classify(_ buf: Data) -> String {
        let b = Array(buf)

        if b.count >= 4 && b[0..<4].elementsEqual(FSMagic.squashfsBytes) { return "squashfs" }

        if b.count >= 8 && b[0..<4].elementsEqual(FSMagic.xfsBytes) {
            let blockSize = UInt32(b[4]) << 24 | UInt32(b[5]) << 16 | UInt32(b[6]) << 8 | UInt32(b[7])
            if blockSize >= 512, blockSize <= 65536, blockSize & (blockSize - 1) == 0 { return "xfs" }
        }

        let btrfs = FSMagic.btrfsSuperblockOffset
        if b.count >= btrfs + 0x48,
           b[(btrfs + 0x40)..<(btrfs + 0x48)].elementsEqual(FSMagic.btrfsBytes) {
            let bytenr = (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[btrfs + 0x30 + $1]) << (8 * $1) }
            if bytenr == UInt64(btrfs) { return "btrfs" }
        }

        // EROFS: superblock magic 0xE0F5E1E2 (LE) at byte 1024.
        let erofsOff = FSMagic.erofsSuperblockOffset
        if b.count >= erofsOff + 4 &&
           b[erofsOff..<erofsOff+4].elementsEqual(FSMagic.erofsBytes) { return "erofs" }

        // bcachefs: the superblock magic at byte 4096 + 0x18.
        let bchOff = FSMagic.bcachefsMagicOffset
        if b.count >= bchOff + 16 &&
           b[bchOff..<bchOff+16].elementsEqual(FSMagic.bcachefsMagic) { return "bcachefs" }

        // FAT / NTFS / exFAT: all start with a boot sector ending in 0x55 0xAA.
        let sigOff = FSMagic.bootSectorSignatureOffset
        if b.count >= sigOff + 2 &&
           b[sigOff] == FSMagic.bootSectorSignature[0] &&
           b[sigOff + 1] == FSMagic.bootSectorSignature[1] {
            if b.count >= 11 && Data(b[3..<11]) == Data("NTFS    ".utf8)      { return "ntfs"  }
            if b.count >= 11 && Data(b[3..<11]) == Data("EXFAT   ".utf8)      { return "exfat" }
            if b.count >= 0x5A && Data(b[0x52..<0x5A]) == Data("FAT32   ".utf8) { return "fat32" }
            if b.count >= 0x3E && (Data(b[0x36..<0x3E]) == Data("FAT16   ".utf8) ||
                                   Data(b[0x36..<0x3E]) == Data("FAT12   ".utf8)) { return "fat16" }
        }

        // ext2/3/4: superblock magic 0xEF53 at byte 1080.
        let extOff = FSMagic.extSuperblockOffset
        if b.count >= extOff + 2 {
            let magic = UInt16(b[extOff]) | (UInt16(b[extOff + 1]) << 8)
            if magic == FSMagic.extMagic { return classifyExt(b) }
        }

        // HFS+: volume header magic 'H+' or 'HX' at offset 1024.
        let hfsOff = FSMagic.hfsPlusOffset
        if b.count >= hfsOff + 2 && (Data(b[hfsOff..<hfsOff+2]) == Data("H+".utf8) ||
                                      Data(b[hfsOff..<hfsOff+2]) == Data("HX".utf8)) {
            return "hfs_plus"
        }

        // APFS: 'NXSB' container superblock magic at offset 32.
        let apfsOff = FSMagic.apfsOffset
        if b.count >= apfsOff + 4 && Data(b[apfsOff..<apfsOff+4]) == Data("NXSB".utf8) {
            return "apfs"
        }

        // Linux swap: "SWAPSPACE2" in the last 10 bytes of the first page.
        let swapSig = FSMagic.swapSignature
        for pageSize in FSMagic.swapPageSizes {
            if b.count >= pageSize &&
               b[(pageSize - swapSig.count)..<pageSize].elementsEqual(swapSig) {
                return "linux_swap"
            }
        }

        // ISO 9660: Primary Volume Descriptor marker 'CD001' at offset 0x8001.
        let isoOff = FSMagic.iso9660Offset
        if b.count >= isoOff + 5 && Data(b[isoOff..<isoOff+5]) == Data("CD001".utf8) {
            return "iso9660"
        }

        return "unknown"
    }

    // Internal for unit testing alongside classify.
    static func classifyExt(_ b: [UInt8]) -> String {
        let sb  = FSMagic.extSuperblockBase
        let inc = FSMagic.extIncompatFlagOffset
        let com = FSMagic.extCompatFlagOffset
        guard b.count >= sb + inc + 4 else { return "ext2" }

        let incompat = UInt32(b[sb+inc])   | (UInt32(b[sb+inc+1]) << 8)
                     | (UInt32(b[sb+inc+2]) << 16) | (UInt32(b[sb+inc+3]) << 24)
        let compat   = UInt32(b[sb+com])   | (UInt32(b[sb+com+1]) << 8)
                     | (UInt32(b[sb+com+2]) << 16) | (UInt32(b[sb+com+3]) << 24)

        if incompat & FSMagic.ext4IncompatFlags  != 0 { return "ext4" }
        if compat   & FSMagic.ext3HasJournalFlag != 0 { return "ext3" }
        return "ext2"
    }

    // MARK: - Type resolution

    /// Resolve the filesystem identity for an MBR partition. The magic
    /// **sniff is authoritative** — the MBR type byte is only a hint and is
    /// NEVER substituted as a filesystem identity. A wrong guess here
    /// mis-routes the mount (a SquashFS image in an 0x83 slice must not be
    /// assumed ext4), so an unrecognized partition stays `"unknown"` rather
    /// than "whatever, try it anyway". The lone exception is Linux swap
    /// (0x82): a role marker that is never mounted as a volume, so labelling
    /// it from the type byte when the sniff can't see the swap signature
    /// carries no misroute risk.
    private static func resolveTypeCode(_ code: UInt8, sniffed: String) -> String {
        if sniffed != "unknown" { return sniffed }
        if code == 0x82 { return "linux_swap" }
        return "unknown"
    }

    /// Resolve the filesystem identity for a GPT partition. Same policy as
    /// `resolveTypeCode`: the magic sniff is authoritative; the type GUID is
    /// only a hint / role marker and is never substituted as a mountable
    /// filesystem identity. Unrecognized → `"unknown"`.
    private static func resolveGPTType(_ guid: String, sniffed: String) -> String {
        if sniffed != "unknown" { return sniffed }
        switch guid.lowercased() {
        case "0657fd6d-a4ab-43c4-84e5-0933c84b4f4f": // Linux swap — role marker, not a mounted fs
            return "linux_swap"
        default:
            // Linux data / Windows basic data / EFI / BIOS boot / anything
            // else: the GUID says a filesystem *may* be present, never
            // *which* one. Without a magic match we don't guess.
            return "unknown"
        }
    }

    // MARK: - Low-level helpers

    /// Convert an on-disk LBA to a byte offset, or nil when the sector count
    /// is too large for the byte offset to be expressed in a `UInt64`.
    ///
    /// Every LBA reaching this comes off the disk with no upper bound, and
    /// Swift's `*` and `+` on fixed-width integers trap on overflow in
    /// **every** build configuration — there is no equivalent of the
    /// `overflow-checks = false` release default this project's Rust crates
    /// have to reason about separately. So an unchecked conversion here is not
    /// a wrong number on a corrupt or crafted image, it is the shipped app
    /// terminating the moment it probes one. Callers drop the entry, or the
    /// whole table, instead.
    private static func byteOffset(lba: UInt64) -> UInt64? {
        let (bytes, overflow) = lba.multipliedReportingOverflow(by: 512)
        return overflow ? nil : bytes
    }

    private static func readBytes(handle: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count) else { return Data() }
        return data
    }

    private static func fileSize(url: URL) -> UInt64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { UInt64($0) } ?? 0
    }

    private static func le32(_ data: Data, offset: Int) -> UInt32 {
        let s = data.index(data.startIndex, offsetBy: offset)
        return UInt32(data[s]) |
               (UInt32(data[s+1]) << 8) |
               (UInt32(data[s+2]) << 16) |
               (UInt32(data[s+3]) << 24)
    }

    private static func le64(_ data: Data, offset: Int) -> UInt64 {
        let s = data.index(data.startIndex, offsetBy: offset)
        return UInt64(data[s]) |
               (UInt64(data[s+1]) << 8) |
               (UInt64(data[s+2]) << 16) |
               (UInt64(data[s+3]) << 24) |
               (UInt64(data[s+4]) << 32) |
               (UInt64(data[s+5]) << 40) |
               (UInt64(data[s+6]) << 48) |
               (UInt64(data[s+7]) << 56)
    }

    private static func formatGPTGUID(_ bytes: Data) -> String {
        // GPT GUID: first 3 groups are little-endian, last 2 are big-endian.
        guard bytes.count >= 16 else { return "00000000-0000-0000-0000-000000000000" }
        let b = Array(bytes)
        let d1 = UInt32(b[0]) | (UInt32(b[1])<<8) | (UInt32(b[2])<<16) | (UInt32(b[3])<<24)
        let d2 = UInt16(b[4]) | (UInt16(b[5])<<8)
        let d3 = UInt16(b[6]) | (UInt16(b[7])<<8)
        return String(format: "%08x-%04x-%04x-%02x%02x-%02x%02x%02x%02x%02x%02x",
                      d1, d2, d3, b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])
    }
}
