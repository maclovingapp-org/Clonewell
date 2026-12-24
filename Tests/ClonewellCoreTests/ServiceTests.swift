import Foundation
import Synchronization
import Testing
@testable import ClonewellCore

/// Collects service events so a test can wait for a run to finish.
final class EventLog: Sendable {
    private let finished = Mutex<[RunRecord]>([])

    func record(_ event: ServiceEvent) {
        if case .runFinished(let record) = event { finished.withLock { $0.append(record) } }
    }

    func waitForRun(of kind: RunKind, timeout: TimeInterval = 120) async -> RunRecord? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let record = finished.withLock({ $0.first { $0.kind == kind } }) {
                finished.withLock { $0.removeAll { $0.id == record.id } }
                return record
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}

/// hdiutil can list an image for a moment after it was detached.
func detachedSoon(_ suffix: String) async -> Bool {
    for _ in 0..<40 {
        if !DiskImage.attachedImages().contains(where: { $0.image.hasSuffix(suffix) }) { return true }
        try? await Task.sleep(for: .milliseconds(250))
    }
    return false
}

@Suite("Backup service", .serialized)
struct ServiceTests {
    @Test func taskRunsOnScheduleIntoADiskImageAndRestores() async throws {
        let source = try TestVolume(name: "CW-SvcSource")
        try AwkwardFixture.populate(root: source.root, includeUnreadable: false)
        let work = NSTemporaryDirectory() + "clonewell-svc-" + UUID().uuidString.prefix(6)
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: work) }
        let image = work + "/Backup.sparsebundle"
        try mountImages(in: work + "/mounts")
        defer { DiskImage.mountFolder.withLock { $0 = nil } }
        try DiskImage.create(at: image, size: 600 << 20, volumeName: "CW-SvcImage")

        let log = EventLog()
        let service = BackupService(folder: URL(fileURLWithPath: work + "/data"), version: "test") { log.record($0) }
        // An hourly task created two hours ago is overdue: the scheduler runs it at once.
        var task = BackupTask(name: "Fixture", source: Endpoint(kind: .folder, path: source.root, displayName: "Fixture"),
                              destination: .diskImage(image),
                              schedule: Schedule(frequency: .hourly, minute: 0),
                              createdAt: Date().addingTimeInterval(-7_200))
        task.options.verifyAfterCopy = .copiedFiles
        #expect(await service.handle(.saveTask(task)).failureMessage == nil)

        // The preview names the disk image and plans the copy.
        guard case .preflight(let preflight) = await service.handle(.preflight(task.id)) else { Issue.record("no preflight"); return }
        #expect(preflight.canStart, "\(preflight.checks)")
        #expect((preflight.plan?.counts.copied ?? 0) > 50)
        #expect(preflight.destination?.connection == "Disk image")

        await service.startScheduling()
        let record = try #require(await log.waitForRun(of: .copy))
        #expect(record.trigger == .missedSchedule)
        #expect(record.outcome == .succeeded, "\(record.outcome) \(record.problems)")
        #expect(record.verification?.isClean == true)
        #expect((record.verification?.filesChecked ?? 0) > 50)

        // The image was detached after the run.
        #expect(await detachedSoon("Backup.sparsebundle"))

        // History, status and the next slot.
        guard case .history(let records) = await service.handle(.history(task.id)) else { Issue.record("no history"); return }
        #expect(records.first?.id == record.id)
        guard case .statuses(let statuses) = await service.handle(.statuses) else { Issue.record("no status"); return }
        #expect(statuses.first?.lastSuccess != nil)
        #expect((statuses.first?.nextRun ?? .distantPast) > Date())

        // Browse the copy and put a file back.
        guard case .browse(let items) = await service.handle(.browse(taskID: task.id, archive: nil, path: "Documents")) else {
            Issue.record("no browse"); return
        }
        #expect(items.contains { $0.name == "Notes.txt" })
        if case .browse = await service.handle(.browse(taskID: task.id, archive: nil, path: "../..")) {
            Issue.record("browsing escaped the copy")
        }
        let target = work + "/Restored"
        guard case .restored(let result) = await service.handle(.restore(taskID: task.id, archive: nil, items: ["Documents/Notes.txt"],
                                                                         to: target, replaceExisting: false)) else {
            Issue.record("no restore"); return
        }
        #expect(result.problems.isEmpty)
        #expect(FileManager.default.fileExists(atPath: target + "/Notes.txt"))

        // Health check on the image.
        guard case .health(let report) = await service.handle(.health(task.id)) else { Issue.record("no health"); return }
        #expect(report.lines.contains { $0.id == "speed" })

        // An on-demand verification.
        _ = await service.handle(.startVerify(task.id))
        let verify = try #require(await log.waitForRun(of: .verify))
        #expect(verify.verification?.mismatches.isEmpty == true, "\(String(describing: verify.verification))")
        // Leave nothing attached.
        _ = await service.handle(.endBrowse(task.id))
        await service.shutdown()
        #expect(await detachedSoon("Backup.sparsebundle"))
        for attached in DiskImage.attachedImages() where attached.image.contains("clonewell-svc-") { DiskImage.detach(attached.mountPoint) }
        try? await Task.sleep(for: .seconds(4))
        let late = DiskImage.attachedImages().filter { $0.image.contains("clonewell-svc-") }
        #expect(late.isEmpty, "re-attached after clean-up: \(late)")
    }

    @Test func blockingChecksStopARun() async throws {
        let source = try TestVolume(name: "CW-SvcOverlap")
        let service = BackupService(folder: URL(fileURLWithPath: NSTemporaryDirectory() + "cw-" + UUID().uuidString), version: "t") { _ in }
        let task = BackupTask(name: "Overlap", source: .folder(source.root), destination: .folder(source.root + "/Inside"))
        _ = await service.handle(.saveTask(task))
        guard case .preflight(let preflight) = await service.handle(.preflight(task.id)) else { return }
        #expect(!preflight.canStart)
        #expect(preflight.checks.contains { $0.id == "overlap" })
    }

    @Test func attachedImagesAreListed() throws {
        let volume = try TestVolume(name: "CW-Listed")
        for _ in 0..<5 {
            #expect(DiskImage.attachedImages().contains { $0.mountPoint == volume.mountPoint })
        }
    }

    @Test func pathsCannotEscapeTheCopy() {
        #expect(BackupService.safeRelative("a/../../etc") == nil)
        #expect(BackupService.safeRelative("Users/me") == "Users/me")
        #expect(BackupService.base(root: "/tmp", archive: "../x") == nil)
        #expect(BackupService.isProtected("/System/Library"))
        #expect(!BackupService.isProtected("/Users/me/Desktop"))
    }

    @Test func startableCopyGuards() {
        let builtIn = VolumeDescription(mountPoint: "/System/Volumes/Data", name: "Macintosh HD", uuid: "A", fileSystem: "apfs",
                                         totalBytes: 1, availableBytes: 1, connection: "Internal", isInternal: true,
                                         isEncrypted: true, isReadOnly: false, isRemovable: false, device: "disk3s5", isStartupData: true)
        var external = builtIn
        external.mountPoint = "/Volumes/Spare"
        external.name = "Spare"
        external.uuid = "B"
        external.isInternal = false
        external.isStartupData = false
        external.connection = "USB"
        external.device = "disk990s2"
        let good = StartableCopyRequest(targetMountPoint: "/Volumes/Spare", targetUUID: "B", typedName: "Spare")
        #expect(StartableCopy.refusal(for: good, target: external, startupDevices: ["disk3s1s1", "disk3s5"]) == nil)
        // The same disk as the running system, a disk without an identity, one macOS can't describe, and another source.
        #expect(StartableCopy.refusal(for: good, target: external, startupDevices: ["disk990s1"]) != nil)
        #expect(StartableCopy.refusal(for: good, target: external, startupDevices: ["disk99s1"]) == nil)
        #expect(StartableCopy.refusal(for: StartableCopyRequest(targetMountPoint: "/Volumes/Spare", targetUUID: nil, typedName: "Spare"),
                                      target: external, startupDevices: []) != nil)
        var unknown = external
        unknown.connection = "Internal"
        #expect(StartableCopy.refusal(for: good, target: unknown, startupDevices: []) != nil)
        #expect(StartableCopy.refusal(for: StartableCopyRequest(targetMountPoint: "/Volumes/Spare", targetUUID: "B", typedName: "Spare",
                                                                sourceMountPoint: "/Volumes/Other"),
                                      target: external, startupDevices: []) != nil)
        #expect(StartableCopy.refusal(for: good, target: builtIn) != nil)
        #expect(StartableCopy.refusal(for: StartableCopyRequest(targetMountPoint: "/Volumes/Spare", targetUUID: "B", typedName: "spare"),
                                      target: external) != nil)
        #expect(StartableCopy.refusal(for: StartableCopyRequest(targetMountPoint: "/Volumes/Spare", targetUUID: "C", typedName: "Spare"),
                                      target: external) != nil)
        #expect(StartableCopy.arguments(for: good) == ["restore", "--source", "/", "--target", "/Volumes/Spare", "--erase", "--noprompt"])
        #expect(StartableCopy.percent(fromLine: "Restoring  ....10....20....30") == 30)
    }
}
