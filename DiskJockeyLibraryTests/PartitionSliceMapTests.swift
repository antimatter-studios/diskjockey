//
//  PartitionSliceMapTests.swift — hdiutil slices are matched to probed
//  partitions by byte range, not by slice number.
//

import Testing
@testable import DiskJockeyLibrary

@Suite("Partition slice map")
struct PartitionSliceMapTests {

    @Test func mbrLeadingEmptySlotMapsToTheCorrectSlices() {
        // MBR slot 0 empty; slots 1 and 2 populated. Probe indexes are 1 and
        // 2, while hdiutil names the two populated slices s1 and s2.
        let partitions = [
            PartitionSpan(index: 1, start: 1_048_576, length: 67_108_864),
            PartitionSpan(index: 2, start: 68_157_440, length: 67_108_864),
        ]
        let slices = [
            SliceSpan(device: "/dev/disk9s1", start: 1_048_576, length: 67_108_864),
            SliceSpan(device: "/dev/disk9s2", start: 68_157_440, length: 67_108_864),
        ]

        let mapped = PartitionSliceMap.match(
            partitionIndices: [1, 2],
            partitions: partitions,
            slices: slices
        )

        #expect(mapped == [1: "/dev/disk9s1", 2: "/dev/disk9s2"])
    }

    @Test func sliceOrderDoesNotAffectTheMapping() {
        let partitions = [
            PartitionSpan(index: 1, start: 4096, length: 8192),
            PartitionSpan(index: 2, start: 12288, length: 4096),
        ]
        let slices = [
            SliceSpan(device: "/dev/disk9s2", start: 12288, length: 4096),
            SliceSpan(device: "/dev/disk9s1", start: 4096, length: 8192),
        ]

        let mapped = PartitionSliceMap.match(
            partitionIndices: [1, 2],
            partitions: partitions,
            slices: slices
        )

        #expect(mapped == [1: "/dev/disk9s1", 2: "/dev/disk9s2"])
    }

    @Test func missingSliceFailsClosed() {
        let partitions = [
            PartitionSpan(index: 1, start: 4096, length: 8192),
            PartitionSpan(index: 2, start: 12288, length: 4096),
        ]
        let slices = [
            SliceSpan(device: "/dev/disk9s1", start: 4096, length: 8192),
        ]

        #expect(PartitionSliceMap.match(
            partitionIndices: [1, 2], partitions: partitions, slices: slices
        ) == nil)
    }

    @Test func wrongLengthFailsClosed() {
        let partitions = [
            PartitionSpan(index: 1, start: 4096, length: 8192),
        ]
        let slices = [
            SliceSpan(device: "/dev/disk9s1", start: 4096, length: 4096),
        ]

        #expect(PartitionSliceMap.match(
            partitionIndices: [1], partitions: partitions, slices: slices
        ) == nil)
    }

    @Test func ambiguousSliceRangeFailsClosed() {
        let partitions = [
            PartitionSpan(index: 1, start: 4096, length: 8192),
        ]
        let slices = [
            SliceSpan(device: "/dev/disk9s1", start: 4096, length: 8192),
            SliceSpan(device: "/dev/disk9s2", start: 4096, length: 8192),
        ]

        #expect(PartitionSliceMap.match(
            partitionIndices: [1], partitions: partitions, slices: slices
        ) == nil)
    }

    @Test func selectedPartitionsMayCoexistWithSkippedSlice() {
        let partitions = [
            PartitionSpan(index: 1, start: 4096, length: 8192),
        ]
        let slices = [
            SliceSpan(device: "/dev/disk9s1", start: 4096, length: 8192),
            SliceSpan(device: "/dev/disk9s2", start: 12288, length: 4096),
        ]

        #expect(PartitionSliceMap.match(
            partitionIndices: [1], partitions: partitions, slices: slices
        ) == [1: "/dev/disk9s1"])
    }
}
