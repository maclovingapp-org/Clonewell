import Darwin
import Foundation
import Testing
@testable import ClonewellCore

/// Volume bookkeeping the system makes on any mounted image.
let systemItems: Set<String> = [".fseventsd", ".Spotlight-V100", ".Trashes", ".TemporaryItems", ".DocumentRevisions-V100"]

@Suite("Copy engine on disk images", .serialized)
struct CopyEngineTests {
    /// Journey 1: copy a volume with every awkward kind of file, then check metadata and checksums.
    @Test func firstCopyKeepsEverything() throws {
        let source = try TestVolume(name: "CW-Source")
        let destination = try TestVolume(name: "CW-Copy")
        let manifest = try AwkwardFixture.populate(root: source.root)

        let plan = try CopyRunner.plan(request(source, destination.root))
        #expect(plan.counts.copied > 60)
        #expect(plan.counts.replaced == 0)
        #expect(plan.counts.removed == 0)

        let result = CopyRunner.run(request(source, destination.root, options: TaskOptions(verifyAfterCopy: .everything)))
        // The one file nobody may read is reported, not skipped silently.
        #expect(result.record.problems.map(\.path) == [manifest.unreadable])
        #expect(result.record.outcome == .finishedWithProblems)
        #expect(result.record.counts.copied == plan.counts.copied - 1)

        let skip = systemItems.union([manifest.excludedByMark, manifest.unreadable])
        let before = TreeSnapshot.capture(source.root, skip: skip)
        let after = TreeSnapshot.capture(destination.root, skip: skip)
        let differences = TreeSnapshot.differences(before, after)
        #expect(differences.isEmpty, "\(differences.joined(separator: "\n"))")

        // Excluded items are not copied.
        #expect(!FileManager.default.fileExists(atPath: destination.path(manifest.excludedByMark)))
        #expect(!FileManager.default.fileExists(atPath: destination.path(".fseventsd/0000000000000001")))

        // Hard links stay linked.
        let inodes = Set(manifest.hardLinks.compactMap { DirectoryReader.entry(atPath: destination.path($0))?.inode })
        #expect(inodes.count == 1)

        // The sparse file stays sparse.
        let sparse = try #require(DirectoryReader.entry(atPath: destination.path(manifest.sparse)))
        #expect(sparse.size == 256 << 20)
        #expect(sparse.blocks * 512 < 4 << 20)

        // Clones are clones again on the copy.
        let cloneIDs = manifest.clones.compactMap { path -> UInt64? in
            let fd = open(destination.path(path), O_RDONLY)
            defer { close(fd) }
            return CloneInfo.read(fd: fd).flatMap { $0.mayShareBlocks ? $0.cloneID : nil }
        }
        #expect(cloneIDs.count == 3)
        #expect(Set(cloneIDs).count == 1)

        // Checksums of both sides agree.
        let summary = Verifier.verify(Verifier.Request(sourceRoot: source.root, destinationRoot: destination.root,
                                                       sourceIsVolume: false))
        #expect(summary.mismatches.isEmpty)
        #expect(summary.unreadable == [manifest.unreadable])
        #expect(summary.filesChecked > 50)
    }

    /// Journey 2: change, add and delete; only the changes are copied, old versions are archived,
    /// and an archived file can be restored.
    @Test func secondRunCopiesOnlyChangesAndArchives() throws {
        let source = try TestVolume(name: "CW-Source2")
        let destination = try TestVolume(name: "CW-Copy2")
        try AwkwardFixture.populate(root: source.root, includeUnreadable: false)
        // The run starts a moment after the fixture is written, as it would in real use.
        let first = CopyRunner.run(request(source, destination.root, startedAt: Date().addingTimeInterval(2)))
        #expect(first.record.outcome == .succeeded)

        // Unchanged: nothing to do.
        let idle = try CopyRunner.plan(request(source, destination.root))
        #expect(idle.counts.changedItems == 0, "\(idle.changes)")

        // Change one file, add one, remove one, change a permission.
        let originalNotes = try Data(contentsOf: URL(fileURLWithPath: source.path("Documents/Notes.txt")))
        try Data("Edited notes.\n".utf8).write(to: URL(fileURLWithPath: source.path("Documents/Notes.txt")))
        try Data("new".utf8).write(to: URL(fileURLWithPath: source.path("Documents/New.txt")))
        try FileManager.default.removeItem(atPath: source.path("Media/Small/item-3.dat"))
        chmod(source.path("Documents/Report 2026.pdf"), 0o600)

        let plan = try CopyRunner.plan(request(source, destination.root))
        #expect(plan.counts.copied == 1)
        #expect(plan.counts.replaced == 1)
        #expect(plan.counts.removed == 1)
        #expect(plan.counts.metadataUpdated >= 1)
        #expect(plan.changes.replaced == ["Documents/Notes.txt"])
        #expect(plan.changes.removed == ["Media/Small/item-3.dat"])

        let second = CopyRunner.run(request(source, destination.root))
        #expect(second.record.outcome == .succeeded)
        #expect(second.record.counts.copied == 1)
        #expect(second.record.counts.replaced == 1)
        #expect(second.record.counts.removed == 1)
        #expect(second.record.counts.bytesCopied < 100)
        let archiveName = try #require(second.record.archiveName)

        // Old versions are in the dated archive.
        let archive = SafetyArchive(destinationRoot: destination.root)
        let entry = try #require(archive.list().first { $0.name == archiveName })
        let archivedNotes = try Data(contentsOf: URL(fileURLWithPath: entry.path + "/Documents/Notes.txt"))
        #expect(archivedNotes == originalNotes)
        #expect(FileManager.default.fileExists(atPath: entry.path + "/Media/Small/item-3.dat"))

        // Restore the old version next to the source.
        let restoreTarget = source.path("Restored")
        let restored = Restorer.restore(Restorer.Request(items: [entry.path + "/Documents/Notes.txt"], to: restoreTarget))
        #expect(restored.problems.isEmpty)
        #expect(try Data(contentsOf: URL(fileURLWithPath: restoreTarget + "/Notes.txt")) == originalNotes)

        // The copy now matches the source again.
        let skip = systemItems.union(["Excluded by mark", "Restored"])
        let differences = TreeSnapshot.differences(TreeSnapshot.capture(source.root, skip: skip),
                                                   TreeSnapshot.capture(destination.root, skip: skip))
        #expect(differences.isEmpty, "\(differences.joined(separator: "\n"))")
    }

    /// Journey 3: a run stopped part way leaves a usable copy, and the next run finishes it.
    @Test func interruptedRunIsFinishedByTheNextOne() throws {
        let source = try TestVolume(name: "CW-Source3")
        let destination = try TestVolume(name: "CW-Copy3")
        try AwkwardFixture.populate(root: source.root, includeUnreadable: false)
        try FileManager.default.createDirectory(atPath: source.path("Bulk"), withIntermediateDirectories: true)
        for i in 0..<300 {
            try Data(repeating: UInt8(i % 255), count: 64_000).write(to: URL(fileURLWithPath: source.path("Bulk/file-\(i)")))
        }

        // Stop the run once it has copied some files.
        let cancel = CancellationFlag()
        var stopRequest = request(source, destination.root)
        stopRequest.progressInterval = 0
        let stopped = CopyRunner.run(stopRequest, cancel: cancel) { progress in
            if progress.counts.copied > 40 { cancel.cancel() }
        }
        #expect(stopped.record.outcome == .cancelled)
        #expect(stopped.record.counts.copied > 0)

        // Every item already on the copy is complete: no temporary files, nothing half-written.
        let partial = TreeSnapshot.capture(destination.root)
        let original = TreeSnapshot.capture(source.root)
        for (path, facts) in partial where facts.type == .file {
            #expect(!path.contains(TreeSync.temporaryPrefix))
            #expect(facts.checksum == original[path]?.checksum, "\(path)")
        }

        // Simulate a crash as well: a stray temporary file and a run still marked in progress.
        try Data("half".utf8).write(to: URL(fileURLWithPath: destination.path("Bulk/\(TreeSync.temporaryPrefix)crash")))
        var state = try #require(try DestinationState.load(destinationRoot: destination.root))
        state.runInProgress = UUID()
        try state.save(destinationRoot: destination.root)

        let finished = CopyRunner.run(request(source, destination.root))
        #expect(finished.record.outcome == .succeeded)
        #expect(finished.record.note != nil)
        #expect(!FileManager.default.fileExists(atPath: destination.path("Bulk/\(TreeSync.temporaryPrefix)crash")))
        #expect(try DestinationState.load(destinationRoot: destination.root)?.runInProgress == nil)
        let skip = systemItems.union(["Excluded by mark"])
        let differences = TreeSnapshot.differences(TreeSnapshot.capture(source.root, skip: skip),
                                                   TreeSnapshot.capture(destination.root, skip: skip))
        #expect(differences.isEmpty, "\(differences.joined(separator: "\n"))")
    }

    @Test func destinationOnlyItemsAndTypeChangesAreArchived() throws {
        let source = try TestVolume(name: "CW-Source4")
        let destination = try TestVolume(name: "CW-Copy4")
        try FileManager.default.createDirectory(atPath: source.path("A"), withIntermediateDirectories: true)
        try Data("file".utf8).write(to: URL(fileURLWithPath: source.path("A/thing")))
        _ = CopyRunner.run(request(source, destination.root))

        // "thing" becomes a folder; a stray file appears on the copy.
        try FileManager.default.removeItem(atPath: source.path("A/thing"))
        try FileManager.default.createDirectory(atPath: source.path("A/thing"), withIntermediateDirectories: true)
        try Data("inside".utf8).write(to: URL(fileURLWithPath: source.path("A/thing/inside")))
        try Data("stray".utf8).write(to: URL(fileURLWithPath: destination.path("A/stray")))

        let result = CopyRunner.run(request(source, destination.root))
        #expect(result.record.outcome == .succeeded)
        #expect(result.record.counts.replaced == 1)
        #expect(result.record.counts.removed == 1)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: destination.path("A/thing/inside"), isDirectory: &isDirectory))
        let archive = try #require(SafetyArchive(destinationRoot: destination.root).list().last)
        #expect(FileManager.default.fileExists(atPath: archive.path + "/A/thing"))
        #expect(FileManager.default.fileExists(atPath: archive.path + "/A/stray"))
    }

    /// Verification finds a copy whose bytes rotted while its size and dates stayed the same, and
    /// skips (and counts) a source file that changed after the copy.
    @Test func verificationCatchesSilentCorruption() throws {
        let source = try TestVolume(name: "CW-Verify")
        let destination = try TestVolume(name: "CW-VerifyCopy")
        try FileManager.default.createDirectory(atPath: source.path("Data"), withIntermediateDirectories: true)
        for i in 0..<20 {
            try Data(repeating: UInt8(i), count: 100_000).write(to: URL(fileURLWithPath: source.path("Data/f\(i)")))
        }
        #expect(CopyRunner.run(request(source, destination.root)).record.outcome == .succeeded)

        // Flip bytes in one copy, keeping its size and modification time.
        let damaged = destination.path("Data/f3")
        let before = DirectoryReader.entry(atPath: damaged)!
        let fd = open(damaged, O_WRONLY)
        var junk = [UInt8](repeating: 0xEE, count: 64)
        _ = pwrite(fd, &junk, 64, 5_000)
        close(fd)
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), timespec(tv_sec: before.mtimeSec, tv_nsec: before.mtimeNsec)]
        utimensat(AT_FDCWD, damaged, &times, 0)
        // Change a source file after the copy.
        try Data("newer".utf8).write(to: URL(fileURLWithPath: source.path("Data/f5")))

        let summary = Verifier.verify(Verifier.Request(sourceRoot: source.root, destinationRoot: destination.root,
                                                       sourceIsVolume: false, skipChangedSinceCopy: true))
        #expect(summary.mismatches == ["Data/f3"])
        #expect(summary.changedSinceCopy == 1)
        #expect(summary.filesChecked == 19)
    }
}
