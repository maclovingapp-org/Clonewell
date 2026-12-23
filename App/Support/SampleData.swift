#if DEBUG
import ClonewellCore
import Foundation

/// Debug only: fixed sample data for screenshots (`-ClonewellSample`). Never used in normal use.
final class SampleHost: EngineHost {
    let kind = HostKind.sample
    var onEvent: ((ServiceEvent) -> Void)?
    var empty: Bool
    var limited: Bool

    init(empty: Bool = CommandLine.arguments.contains("-SampleEmpty"), limited: Bool = CommandLine.arguments.contains("-SampleLimited")) {
        self.empty = empty
        self.limited = limited
    }

    static let macID = UUID(uuidString: "6D2A0F7E-1C8B-4E5A-9C3D-000000000001")!
    static let projectsID = UUID(uuidString: "6D2A0F7E-1C8B-4E5A-9C3D-000000000002")!
    static let photosID = UUID(uuidString: "6D2A0F7E-1C8B-4E5A-9C3D-000000000003")!
    static let now = Date()

    static func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3_600) }

    static var tasks: [BackupTask] {
        var mac = BackupTask(id: macID, name: "This Mac",
                             source: Endpoint(kind: .volume, path: Disks.startupDataPath, displayName: "Macintosh HD", volumeUUID: "A"),
                             destination: Endpoint(kind: .volume, path: "/Volumes/Archive Disk", displayName: "Archive Disk", volumeUUID: "B"),
                             schedule: Schedule(frequency: .daily, minute: 0, hour: 22), createdAt: ago(24 * 41))
        mac.options.archive.maximumAgeDays = nil
        let projects = BackupTask(id: projectsID, name: "Projects",
                                  source: Endpoint(kind: .folder, path: "/Users/sam/Projects", displayName: "Projects"),
                                  destination: Endpoint(kind: .diskImage, path: "/Volumes/Pocket/Projects Copy.sparsebundle",
                                                        displayName: "Projects Copy"),
                                  schedule: Schedule(frequency: .hourly, minute: 15), createdAt: ago(24 * 12))
        let photos = BackupTask(id: photosID, name: "Photo Library",
                                source: Endpoint(kind: .folder, path: "/Users/sam/Pictures", displayName: "Pictures"),
                                destination: Endpoint(kind: .volume, path: "/Volumes/Studio Drive", displayName: "Studio Drive", volumeUUID: "C"),
                                schedule: Schedule(frequency: .whenConnected), createdAt: ago(24 * 5))
        return [mac, projects, photos]
    }

    static func record(_ task: UUID, _ hoursAgo: Double, kind: RunKind = .copy, trigger: RunTrigger = .schedule,
                       outcome: RunOutcome = .succeeded, copied: Int = 0, replaced: Int = 0, removed: Int = 0,
                       bytes: Int64 = 0, minutes: Double = 4, verified: Int? = nil, note: String? = nil) -> RunRecord {
        var record = RunRecord(taskID: task, kind: kind, trigger: trigger, startedAt: ago(hoursAgo))
        record.finishedAt = record.startedAt.addingTimeInterval(minutes * 60)
        record.outcome = outcome
        record.counts.copied = copied
        record.counts.replaced = replaced
        record.counts.removed = removed
        record.counts.bytesCopied = bytes
        record.counts.unchanged = 1_284_311
        record.frozenSource = kind == .copy
        record.note = note
        if replaced + removed > 0 { record.archiveName = SafetyArchive.folderName(for: record.startedAt) }
        if let verified {
            var v = VerificationSummary()
            v.filesChecked = verified
            v.bytesChecked = bytes
            record.verification = v
        }
        return record
    }

    static var macHistory: [RunRecord] {
        [
            record(macID, 2.2, copied: 214, replaced: 37, removed: 5, bytes: 1_840_000_000, minutes: 3.4, verified: 251),
            record(macID, 26.1, copied: 1_093, replaced: 120, removed: 41, bytes: 6_120_000_000, minutes: 9, verified: 1_213),
            record(macID, 31, kind: .restore, trigger: .manual, note: "Put back 3 items to Documents from the archive of 2026-11-10 22.00.04."),
            record(macID, 49.5, trigger: .missedSchedule, copied: 88, replaced: 12, bytes: 410_000_000, minutes: 2.5, verified: 100),
            {
                var r = record(macID, 52, kind: .verify, trigger: .manual, minutes: 46)
                var v = VerificationSummary()
                v.filesChecked = 1_284_402
                v.bytesChecked = 412_000_000_000
                v.changedSinceCopy = 1_904
                r.verification = v
                return r
            }(),
            record(macID, 74, outcome: .failed(reason: "Archive Disk was disconnected during the copy. Every item on it is either the new or the previous version."),
                   copied: 401, bytes: 2_300_000_000, minutes: 6),
            {
                var r = record(macID, 98, kind: .prune, trigger: .manual)
                r.prunedArchives = ["2026-10-02 22.00.03", "2026-10-03 22.00.01"]
                r.note = "Removed 2 archives and freed 14.2 GB."
                return r
            }(),
            record(macID, 122, copied: 3_120, replaced: 211, removed: 64, bytes: 9_800_000_000, minutes: 14, verified: 3_331),
        ]
    }

    static var photosRunning: RunProgress {
        var progress = RunProgress(taskID: photosID, runID: UUID(), kind: .copy, phase: .copying, startedAt: ago(0.12))
        progress.counts.copied = 1_406
        progress.counts.replaced = 12
        progress.bytesTotal = 18_400_000_000
        progress.bytesDone = 7_720_000_000
        progress.itemsExamined = 48_220
        return progress
    }

    func send(_ request: ServiceRequest) async -> ServiceResponse {
        switch request {
        case .environment:
            return .environment(EnvironmentInfo(isRoot: !limited, helperVersion: "1.0.0", hasFullDiskAccess: !limited))
        case .tasks:
            return .tasks(empty ? [] : Self.tasks)
        case .statuses:
            if empty { return .statuses([]) }
            return .statuses([
                TaskStatus(taskID: Self.macID, running: nil, lastRun: Self.macHistory.first, lastSuccess: Self.ago(2.2),
                           nextRun: ScheduleCalculator.nextSlot(Self.tasks[0].schedule, after: Self.now), destinationConnected: true,
                           waitingForDestination: false),
                TaskStatus(taskID: Self.projectsID, running: nil,
                           lastRun: Self.record(Self.projectsID, 0.6, outcome: .failed(reason: "Projects Copy isn't connected.")),
                           lastSuccess: Self.ago(20), nextRun: Self.now, destinationConnected: false, waitingForDestination: true),
                TaskStatus(taskID: Self.photosID, running: Self.photosRunning, lastRun: nil, lastSuccess: Self.ago(72),
                           nextRun: nil, destinationConnected: true, waitingForDestination: false),
            ])
        case .history(let id):
            switch id {
            case Self.macID: return .history(Self.macHistory)
            case Self.projectsID:
                return .history([
                    Self.record(Self.projectsID, 0.6, outcome: .failed(reason: "Projects Copy isn't connected."), minutes: 0),
                    Self.record(Self.projectsID, 20, copied: 12, replaced: 4, bytes: 3_400_000, minutes: 0.3, verified: 16),
                ])
            default:
                return .history([Self.record(Self.photosID, 72, trigger: .destinationConnected, copied: 22_031, bytes: 61_000_000_000,
                                             minutes: 38, verified: 22_031)])
            }
        case .changes:
            var changes = RunChanges()
            changes.replaced = ["Users/sam/Documents/Budget 2026.numbers", "Users/sam/Library/Mail/V10/MailData/Envelope Index"]
            changes.removed = ["Users/sam/Downloads/old-installer.dmg"]
            changes.copied = ["Users/sam/Documents/Letters/To the council.pages", "Users/sam/Pictures/Scans/receipt-0412.pdf"]
            return .changes(changes)
        case .preflight(let id):
            return .preflight(Self.preflight(id))
        case .archives:
            return .archives([
                ArchiveInfo(name: "a", date: Self.ago(2.2), bytes: 1_200_000_000),
                ArchiveInfo(name: "b", date: Self.ago(26.1), bytes: 3_900_000_000),
                ArchiveInfo(name: "c", date: Self.ago(49.5), bytes: 380_000_000),
                ArchiveInfo(name: "d", date: Self.ago(122), bytes: 7_100_000_000),
            ])
        case .browse(_, _, let path):
            let base = Self.ago(30)
            if path.isEmpty {
                return .browse(["Applications", "Library", "Users"].map {
                    BrowseItem(name: $0, path: $0, type: .directory, size: 0, modified: base)
                })
            }
            return .browse([
                BrowseItem(name: "Letters", path: path + "/Letters", type: .directory, size: 0, modified: base),
                BrowseItem(name: "Budget 2026.numbers", path: path + "/Budget 2026.numbers", type: .file, size: 412_000, modified: base),
                BrowseItem(name: "Garden plan.pdf", path: path + "/Garden plan.pdf", type: .file, size: 2_100_000, modified: base),
                BrowseItem(name: "Notes.txt", path: path + "/Notes.txt", type: .file, size: 3_200, modified: base),
            ])
        case .health:
            return .health(HealthReport(checkedAt: Self.now, volume: Self.archiveDisk, lines: [
                .init(id: "smart", title: "Disk self-test", value: "The disk reports no faults.", level: .good),
                .init(id: "fsck", title: "File system", value: "No problems found.", level: .good),
                .init(id: "space", title: "Free space", value: "612 GB of 2 TB", level: .good),
                .init(id: "speed", title: "Speed", value: "Writes at 412 MB/s, reads at 455 MB/s.", level: .good),
            ]))
        default:
            return .ok
        }
    }

    static var volumes: [VolumeDescription] {
        [
            VolumeDescription(mountPoint: Disks.startupDataPath, name: "This Mac (Macintosh HD)", uuid: "A", fileSystem: "apfs",
                              totalBytes: 994_000_000_000, availableBytes: 402_000_000_000, connection: "Internal", isInternal: true,
                              isEncrypted: true, isReadOnly: false, isRemovable: false, device: "disk3s5", isStartupData: true),
            archiveDisk,
            VolumeDescription(mountPoint: "/Volumes/Studio Drive", name: "Studio Drive", uuid: "C", fileSystem: "apfs",
                              totalBytes: 4_000_000_000_000, availableBytes: 2_900_000_000_000, connection: "Thunderbolt",
                              isInternal: false, isEncrypted: false, isReadOnly: false, isRemovable: true, device: "disk8s1",
                              isStartupData: false),
        ]
    }

    static var archiveDisk: VolumeDescription {
        VolumeDescription(mountPoint: "/Volumes/Archive Disk", name: "Archive Disk", uuid: "B", fileSystem: "apfs",
                          totalBytes: 2_000_000_000_000, availableBytes: 612_000_000_000, connection: "USB", isInternal: false,
                          isEncrypted: true, isReadOnly: false, isRemovable: true, device: "disk6s1", isStartupData: false)
    }

    static func preflight(_ id: UUID) -> Preflight {
        if id == projectsID {
            return Preflight(taskID: id, checks: [
                PreflightCheck("connected", "Not connected", "Projects Copy isn't connected.", .blocking),
            ], plan: nil, source: nil, destination: nil, madeAt: now)
        }
        var counts = ChangeCounts()
        counts.copied = 214
        counts.replaced = 37
        counts.removed = 5
        counts.metadataUpdated = 18
        counts.bytesCopied = 1_840_000_000
        var changes = RunChanges()
        changes.replaced = ["Users/sam/Documents/Budget 2026.numbers", "Users/sam/Library/Mail/V10/MailData/Envelope Index",
                            "Users/sam/Library/Messages/chat.db"]
        changes.removed = ["Users/sam/Downloads/old-installer.dmg", "Users/sam/Desktop/Screenshot 2026-11-12.png"]
        changes.copied = ["Users/sam/Documents/Letters/To the council.pages"]
        return Preflight(taskID: id, checks: [
            PreflightCheck("destination", "Destination", archiveDisk.plainDescription, .good),
            PreflightCheck("format", "Format", "APFS", .good),
            PreflightCheck("encryption", "Encryption", "Encrypted", .good),
            PreflightCheck("space", "Space", "612 GB free, about 1.84 GB to write.", .good),
            PreflightCheck("frozen", "Point in time", "Copied from a frozen snapshot of the source.", .good),
            PreflightCheck("problems", "Unreadable items", "2 items can't be read and will be skipped.", .notice),
        ], plan: CopyPlan(counts: counts, changes: changes, problems: [], madeAt: now),
        source: nil, destination: archiveDisk, madeAt: now)
    }
}
#endif
