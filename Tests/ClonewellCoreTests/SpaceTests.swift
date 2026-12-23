import Darwin
import Foundation
import Testing
@testable import ClonewellCore

@Suite("A full destination", .serialized)
struct SpaceTests {
    private func writeRandom(_ path: String, megabytes: Int, seed: UInt64) throws {
        var generator = SeededGenerator(seed: seed)
        var data = Data(count: megabytes << 20)
        data.withUnsafeMutableBytes { raw in
            let words = raw.bindMemory(to: UInt64.self)
            for i in 0..<words.count { words[i] = generator.next() }
        }
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: path))
    }

    private func plannedRequest(_ source: TestVolume, _ destination: TestVolume) throws -> CopyRequest {
        var r = request(source, destination.root)
        let plan = try CopyRunner.plan(r)
        r.expectedBytes = plan.counts.bytesCopied
        r.expectedArchivedBytes = plan.counts.bytesArchived
        return r
    }

    /// Journey 4: fill the destination. Older archives are pruned, a run that cannot fit is refused
    /// with a clear message before anything changes, and a run that runs out of space part way
    /// stops cleanly with every item whole.
    @Test func fillingTheDestination() throws {
        let source = try TestVolume(name: "CW-Big", size: 1 << 30)
        let destination = try TestVolume(name: "CW-Small", size: 200 << 20)
        let room = VolumeFacts.of(destination.root)!.availableBytes
        // Fill about 60% of the destination.
        let fileMB = 12
        let count = Int(room / Int64(fileMB << 20)) * 3 / 5
        for i in 0..<count { try writeRandom(source.path("Data/part-\(i).bin"), megabytes: fileMB, seed: UInt64(i + 1)) }

        let first = CopyRunner.run(try plannedRequest(source, destination))
        #expect(first.record.outcome == .succeeded)

        // Change every file: the old versions fill the archive and leave no room for the new ones.
        for i in 0..<count { try writeRandom(source.path("Data/part-\(i).bin"), megabytes: fileMB, seed: UInt64(100 + i)) }
        let second = CopyRunner.run(try plannedRequest(source, destination))
        #expect(second.record.outcome == .succeeded, "\(second.record.outcome)")
        #expect(second.record.note?.contains("needed the space") == true)
        let skip = systemItems
        #expect(TreeSnapshot.differences(TreeSnapshot.capture(source.root, skip: skip),
                                         TreeSnapshot.capture(destination.root, skip: skip)).isEmpty)

        // A small change makes an archive; then a run that needs room prunes it first.
        try writeRandom(source.path("Data/part-0.bin"), megabytes: fileMB, seed: 999)
        let third = CopyRunner.run(try plannedRequest(source, destination))
        #expect(third.record.outcome == .succeeded)
        let archived = try #require(third.record.archiveName)
        let free = VolumeFacts.freeBytes(destination.root)
        let extraMB = Int(free >> 20) - 8
        try writeRandom(source.path("Data/extra.bin"), megabytes: max(extraMB, 4), seed: 7)
        let fourth = CopyRunner.run(try plannedRequest(source, destination))
        #expect(fourth.record.outcome.isSuccess, "\(fourth.record.outcome)")
        // Oldest archives go first, as many as the run needs.
        #expect(!fourth.record.prunedArchives.isEmpty)
        #expect(fourth.record.prunedArchives == fourth.record.prunedArchives.sorted())
        #expect(fourth.record.prunedArchives.first! <= archived)

        // Too big to ever fit: refused before anything changes.
        let before = TreeSnapshot.capture(destination.root, skip: skip)
        try writeRandom(source.path("Data/huge.bin"), megabytes: Int(room >> 20) + 20, seed: 8)
        let refused = CopyRunner.run(try plannedRequest(source, destination))
        guard case .failed(let reason) = refused.record.outcome else {
            Issue.record("expected a refusal, got \(refused.record.outcome)")
            return
        }
        #expect(reason.contains("Nothing was changed"))
        #expect(TreeSnapshot.differences(before, TreeSnapshot.capture(destination.root, skip: skip)).isEmpty)

        // Without a plan the run discovers the shortage part way: it stops, and nothing is half-written.
        let unplanned = CopyRunner.run(request(source, destination.root))
        guard case .failed(let full) = unplanned.record.outcome else {
            Issue.record("expected a full destination, got \(unplanned.record.outcome)")
            return
        }
        #expect(full.contains("full"))
        let copy = TreeSnapshot.capture(destination.root, skip: skip)
        let original = TreeSnapshot.capture(source.root, skip: skip)
        for (path, facts) in copy where facts.type == .file {
            #expect(!path.contains(TreeSync.temporaryPrefix))
            #expect(facts.checksum == original[path]?.checksum, "\(path)")
        }
        #expect(copy["Data/huge.bin"] == nil)
    }
}
