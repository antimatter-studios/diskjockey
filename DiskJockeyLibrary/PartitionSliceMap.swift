//
// PartitionSliceMap.swift — matches partition-table entries to attached
// block-device slices by byte range rather than by name or position.
//
// hdiutil numbers its slices independently of the partition-table slot: an
// MBR with an empty slot 0 and populated slots 1 and 2 produces diskNs1 and
// diskNs2 for probe indexes 1 and 2. Matching only on start and length, and
// requiring an exact one-to-one mapping, keeps a mismatch from mounting the
// wrong partition read-write.
//

import Foundation

/// A probed partition's identity on disk.
public struct PartitionSpan: Equatable, Sendable {
    public let index: Int
    public let start: UInt64
    public let length: UInt64

    public init(index: Int, start: UInt64, length: UInt64) {
        self.index = index
        self.start = start
        self.length = length
    }
}

/// An attached slice's device node and its on-disk byte range.
public struct SliceSpan: Equatable, Sendable {
    public let device: String
    public let start: UInt64
    public let length: UInt64

    public init(device: String, start: UInt64, length: UInt64) {
        self.device = device
        self.start = start
        self.length = length
    }
}

public enum PartitionSliceMap {

    /// Map each requested partition index to the one slice with the same
    /// start and length. Returns nil unless every requested partition has a
    /// unique match, every match is used once, and the slice devices are
    /// distinct. Unrequested slices are allowed (they belong to skipped
    /// partitions).
    public static func match(
        partitionIndices: [Int],
        partitions: [PartitionSpan],
        slices: [SliceSpan]
    ) -> [Int: String]? {
        if partitionIndices.isEmpty { return [:] }
        guard Set(slices.map(\.device)).count == slices.count else { return nil }
        var byIndex: [Int: PartitionSpan] = [:]
        for p in partitions {
            guard byIndex[p.index] == nil else { return nil }
            byIndex[p.index] = p
        }
        var result: [Int: String] = [:]
        var used = Set<String>()
        for index in partitionIndices {
            guard result[index] == nil, let p = byIndex[index] else { return nil }
            let matches = slices.filter { $0.start == p.start && $0.length == p.length }
            guard matches.count == 1, let slice = matches.first else { return nil }
            guard used.insert(slice.device).inserted else { return nil }
            result[index] = slice.device
        }
        return result
    }
}
