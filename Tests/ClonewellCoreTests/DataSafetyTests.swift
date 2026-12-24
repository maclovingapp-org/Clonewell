import Darwin
import Foundation
import Synchronization
import Testing
@testable import ClonewellCore

private func write(_ text: String, _ path: String) throws {
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
}

private func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

/// Pulls the plug on one of these tests' own images.
private func unplug(_ mountPoint: String) {
    _ = try? CommandRunner.run("/usr/bin/hdiutil", ["detach", mountPoint, "-force", "-quiet"])
}

private func names(_ folder: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
}

@Suite("A copy never loses what it holds", .serialized)
struct DataSafetyTests {
    @Test func aFolderOnAVanishedDiskIsAnErrorNotEmpty() throws {
        let volume = try TestVolume(name: "CW-Gone")
        for i in 0..<20 { try write("x", volume.path("Docs/f\(i)")) }
        let fd = try DirectoryReader.open(volume.path("Docs"))
        defer { close(fd) }
        #expect(try DirectoryReader.list(fd).count == 20)
        unplug(volume.mountPoint)
        #expect(throws: PosixError.self) { try DirectoryReader.list(fd) }
    }

    @Test func losingTheSourceMidRunRemovesNothing() throws {
        let source = try TestVolume(name: "CW-Pulled"), destination = try TestVolume(name: "CW-Keeps")
        for d in 0..<30 { for i in 0..<20 { try write("v1", source.path("d\(d)/f\(i)")) } }
        #expect(CopyRunner.run(request(source, destination.root)).record.outcome == .succeeded)
        let before = TreeSnapshot.capture(destination.root)
        var second = request(source, destination.root)
        second.progressInterval = 0
        let pulled = Atomic<Bool>(false), mountPoint = source.mountPoint
        let result = CopyRunner.run(second) { progress in
            if progress.itemsExamined > 200, !pulled.exchange(true, ordering: .relaxed) { unplug(mountPoint) }
        }
        #expect(result.record.counts.removed == 0)
        if case .failed = result.record.outcome {} else { Issue.record("\(result.record.outcome)") }
        #expect(Set(TreeSnapshot.capture(destination.root).keys) == Set(before.keys))
        #expect(try DestinationState.load(destinationRoot: destination.root)?.runInProgress == nil)
    }

    @Test func losingTheDestinationMidRunFailsAndWritesNothingElsewhere() throws {
        let source = try TestVolume(name: "CW-Src9"), destination = try TestVolume(name: "CW-Dst9")
        for d in 0..<30 { for i in 0..<20 { try write("v1", source.path("d\(d)/f\(i)")) } }
        #expect(CopyRunner.run(request(source, destination.root)).record.outcome == .succeeded)
        for d in 0..<30 { for i in 0..<20 { try write("version two", source.path("d\(d)/f\(i)")) } }
        var second = request(source, destination.root)
        second.progressInterval = 0
        let pulled = Atomic<Bool>(false), mountPoint = destination.mountPoint
        let result = CopyRunner.run(second) { progress in
            if progress.counts.replaced > 50, !pulled.exchange(true, ordering: .relaxed) { unplug(mountPoint) }
        }
        if case .failed = result.record.outcome {} else { Issue.record("\(result.record.outcome)") }
        #expect(result.record.problems.count < 50)
        // The mount point is now an ordinary folder on this Mac's own disk (or gone). It must stay empty.
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: destination.mountPoint)) ?? []).isEmpty)
    }

    @Test func renamingOnlyTheCapitalsKeepsTheItems() throws {
        let source = try TestVolume(name: "CW-Case"), destination = try TestVolume(name: "CW-CaseCopy")
        for name in ["photos/a.jpg", "photos/b.jpg", "Zebra/z.txt"] { try write(name, source.path(name)) }
        try write("note", source.path("readme"))
        #expect(CopyRunner.run(request(source, destination.root)).record.outcome == .succeeded)
        for (from, to) in [("photos", "Photos"), ("Zebra", "zebra"), ("readme", "README")] {
            #expect(rename(source.path(from), source.path(to)) == 0)
        }
        let plan = try CopyRunner.plan(request(source, destination.root))
        let result = CopyRunner.run(request(source, destination.root))
        #expect(result.record.outcome == .succeeded)
        #expect(names(destination.root) == ["Photos", "README", "zebra"])
        #expect(names(destination.path("Photos")) == ["a.jpg", "b.jpg"])
        #expect(read(destination.path("README")) == "note")
        #expect(read(destination.path("zebra/z.txt")) == "Zebra/z.txt")
        #expect(result.record.counts.removed == 0 && plan.counts.removed == 0)
        #expect(result.record.counts.bytesCopied == plan.counts.bytesCopied)
    }

    @Test func namesTheDestinationCannotTellApartAreReported() throws {
        let source = try TestVolume(name: "CW-CaseSens", fileSystem: "Case-sensitive APFS")
        let destination = try TestVolume(name: "CW-CaseFold")
        try write("upper", source.path("Notes.txt")); try write("lower", source.path("notes.txt"))
        try write("1", source.path("Dir/one")); try write("2", source.path("dir/two"))
        for _ in 0..<2 {
            let result = CopyRunner.run(request(source, destination.root))
            #expect(result.record.outcome == .finishedWithProblems)
            #expect(result.record.problems.map(\.path).sorted() == ["dir", "notes.txt"])
            #expect(read(destination.path("Notes.txt")) == "upper")
            #expect(names(destination.path("Dir")) == ["one"])
            #expect(SafetyArchive(destinationRoot: destination.root).list().isEmpty)
        }
    }

    @Test func aFailedRestorePutsTheExistingItemBack() throws {
        let folder = NSTemporaryDirectory() + "cw-restore-" + UUID().uuidString.prefix(6)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try write("mine", folder + "/Report.txt")
        let result = Restorer.restore(.init(items: ["/nonexistent/Report.txt"], to: folder, replaceExisting: true))
        #expect(result.problems.count == 1)
        #expect(names(folder) == ["Report.txt"])
        #expect(read(folder + "/Report.txt") == "mine")
    }

    /// "/Users/me" really lives at "/System/Volumes/Data/Users/me"; the temporary folder is linked the same way.
    @Test func aFrozenFolderMapsToItselfNotToTheWholeDisk() throws {
        let folder = NSTemporaryDirectory() + "cw-map-" + UUID().uuidString.prefix(6)
        try FileManager.default.createDirectory(atPath: folder + "/Docs", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let volume = try #require(VolumeFacts.of(folder)).mountPoint
        let frozen = FrozenSource(mountPoint: "/snap", snapshotName: "n", snapshotDate: "d", volumeMountPoint: volume)
        let mapped = String(describing: frozen.map(folder + "/Docs"))
        #expect(mapped.contains("/snap/") && mapped.contains((folder as NSString).lastPathComponent + "/Docs"), "\(mapped)")
    }

    @Test func aRunRefusesADiskThatWasSwappedAfterTheCheck() throws {
        let source = try TestVolume(name: "CW-Swap"), destination = try TestVolume(name: "CW-SwapDst")
        try write("new", source.path("f")); try write("theirs", destination.path("other"))
        var swapped = request(source, destination.root)
        swapped.destinationVolumeUUID = UUID().uuidString
        let result = CopyRunner.run(swapped)
        if case .failed = result.record.outcome {} else { Issue.record("\(result.record.outcome)") }
        #expect(names(destination.root) == ["other"])
        #expect(!FileManager.default.fileExists(atPath: destination.path(".Clonewell")))
        swapped.destinationVolumeUUID = VolumeFacts.uuid(of: destination.root)
        swapped.sourceVolumeUUID = VolumeFacts.uuid(of: source.root)
        #expect(swapped.destinationVolumeUUID != nil && swapped.destinationVolumeUUID != swapped.sourceVolumeUUID)
        #expect(CopyRunner.run(swapped).record.outcome == .succeeded)
    }

    @Test func aFolderOnAnotherDiskAtTheSamePathIsNotTheSource() throws {
        let volume = try TestVolume(name: "CW-Same")
        try write("x", volume.path("Docs/a"))
        var endpoint = Endpoint.folder(volume.path("Docs"))
        endpoint.volumeUUID = VolumeFacts.uuid(of: volume.root)
        if case .failure(let failure) = EndpointResolver.source(endpoint) { Issue.record("\(failure)") }
        endpoint.volumeUUID = UUID().uuidString
        if case .success = EndpointResolver.source(endpoint) { Issue.record("accepted another disk") }
        // Folders on the startup disk are reached through firmlinks. The editor stores their UUID this way.
        for path in ["/Users", NSTemporaryDirectory()] {
            let stored = try URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            let folder = Endpoint(kind: .folder, path: path, displayName: "t", volumeUUID: stored)
            #expect(stored != nil)
            if case .failure(let failure) = EndpointResolver.source(folder) { Issue.record("\(path): \(failure)") }
        }
    }

    @Test func aDiskImageInsideItsOwnSourceIsLeftOut() throws {
        let work = NSTemporaryDirectory() + "clonewell-self-" + UUID().uuidString.prefix(6)
        defer { try? FileManager.default.removeItem(atPath: work) }
        let folder = work + "/Home [1]"
        try write("keep", folder + "/note.txt")
        try DiskImage.create(at: folder + "/My * Backup.sparsebundle", size: 128 << 20, volumeName: "CW-Self")
        try write("keep too", folder + "/Sub/My * Backup.sparsebundle/fake")
        try mountImages(in: work + "/mounts")
        defer { DiskImage.mountFolder.withLock { $0 = nil } }
        let task = BackupTask(name: "Self", source: .folder(folder), destination: .diskImage(folder + "/My * Backup.sparsebundle"))
        let (record, changes) = BackupService.copyJob(task, trigger: .manual, runID: UUID(), startedAt: Date(),
                                                      cancel: CancellationFlag()) { _ in }
        #expect(record.outcome == .succeeded, "\(record.outcome) \(record.problems)")
        #expect(changes?.copied.filter { !$0.hasPrefix("Sub") } == ["note.txt"])
        #expect(changes?.copied.contains("Sub/My * Backup.sparsebundle/fake") == true)
        #expect(record.verification?.isClean == true)
    }
}

@Suite("Who may ask the helper for what")
struct HelperAccessTests {
    private func ask(_ request: ServiceRequest, administrator: Bool) async throws -> ServiceResponse {
        let folder = NSTemporaryDirectory() + "cw-access-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let endpoint = HelperEndpoint(service: BackupService(folder: URL(fileURLWithPath: folder), version: "t") { _ in },
                                      isAdministrator: administrator)
        let data = await withCheckedContinuation { c in endpoint.perform(ServiceCoding.encode(request)) { c.resume(returning: $0) } }
        return try #require(ServiceCoding.decode(ServiceResponse.self, from: data))
    }

    @Test func onlyAdministratorsChooseWhatRootReadsAndWrites() async throws {
        let task = BackupTask(name: "T", source: .folder("/a"), destination: .folder("/b"))
        let restricted: [ServiceRequest] = [
            .saveTask(task), .importTasks([task]), .deleteTask(task.id), .prune(task.id, olderThanDays: nil),
            .browse(taskID: task.id, archive: nil, path: ""),
            .restore(taskID: task.id, archive: nil, items: ["x"], to: "/Library/LaunchDaemons", replaceExisting: true),
            .startableCopy(StartableCopyRequest(targetMountPoint: "/Volumes/None", targetUUID: nil, typedName: "None")),
        ]
        for request in restricted {
            #expect(try await ask(request, administrator: false).failureMessage == "Only an administrator of this Mac can do this.")
        }
        #expect(try await ask(.saveTask(task), administrator: true).failureMessage == nil)
        #expect(try await ask(.statuses, administrator: false).failureMessage == nil)
        #expect(Administrators.include(0))
        #expect(!Administrators.include(4_294_967_294))  // "nobody"
    }
}
