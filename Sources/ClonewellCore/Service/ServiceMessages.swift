import Foundation

/// One check before a run, in the order the preview lists them.
public struct PreflightCheck: Codable, Sendable, Hashable, Identifiable {
    public enum Level: String, Codable, Sendable, Comparable {
        case good, notice, warning, blocking
        private var rank: Int { [.good: 0, .notice: 1, .warning: 2, .blocking: 3][self]! }
        public static func < (a: Level, b: Level) -> Bool { a.rank < b.rank }
    }

    public var id: String
    public var title: String
    public var detail: String
    public var level: Level

    public init(_ id: String, _ title: String, _ detail: String, _ level: Level) {
        self.id = id
        self.title = title
        self.detail = detail
        self.level = level
    }
}

/// What the person sees before a run: the checks, and what will be copied, replaced and removed.
public struct Preflight: Codable, Sendable, Hashable {
    public var taskID: UUID
    public var checks: [PreflightCheck]
    public var plan: CopyPlan?
    public var source: VolumeDescription?
    public var destination: VolumeDescription?
    public var madeAt: Date

    public init(taskID: UUID, checks: [PreflightCheck], plan: CopyPlan?, source: VolumeDescription?,
                destination: VolumeDescription?, madeAt: Date) {
        self.taskID = taskID
        self.checks = checks
        self.plan = plan
        self.source = source
        self.destination = destination
        self.madeAt = madeAt
    }

    public var canStart: Bool { !checks.contains { $0.level == .blocking } }
    /// A warning the person must acknowledge (another app's backup on the disk).
    public var needsAcknowledgement: Bool { checks.contains { $0.level == .warning && $0.id == "foreign" } }
}

/// The state of one task right now.
public struct TaskStatus: Codable, Sendable, Hashable {
    public var taskID: UUID
    public var running: RunProgress?
    public var lastRun: RunRecord?
    public var lastSuccess: Date?
    public var nextRun: Date?
    public var destinationConnected: Bool
    public var waitingForDestination: Bool

    public init(taskID: UUID, running: RunProgress?, lastRun: RunRecord?, lastSuccess: Date?, nextRun: Date?,
                destinationConnected: Bool, waitingForDestination: Bool) {
        self.taskID = taskID
        self.running = running
        self.lastRun = lastRun
        self.lastSuccess = lastSuccess
        self.nextRun = nextRun
        self.destinationConnected = destinationConnected
        self.waitingForDestination = waitingForDestination
    }
}

/// One item in the restore browser.
public struct BrowseItem: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    /// Relative to the copy's root (or the archive's root).
    public var path: String
    public var type: EntryType
    public var size: Int64
    public var modified: Date
    public var id: String { path }

    public init(name: String, path: String, type: EntryType, size: Int64, modified: Date) {
        self.name = name
        self.path = path
        self.type = type
        self.size = size
        self.modified = modified
    }
}

/// One archive folder with its size.
public struct ArchiveInfo: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var date: Date
    public var bytes: Int64
    public var id: String { name }

    public init(name: String, date: Date, bytes: Int64) {
        self.name = name
        self.date = date
        self.bytes = bytes
    }
}

/// Facts about whoever runs the service.
public struct EnvironmentInfo: Codable, Sendable, Hashable {
    public var isRoot: Bool
    public var helperVersion: String
    public var hasFullDiskAccess: Bool

    public init(isRoot: Bool, helperVersion: String, hasFullDiskAccess: Bool) {
        self.isRoot = isRoot
        self.helperVersion = helperVersion
        self.hasFullDiskAccess = hasFullDiskAccess
    }
}

public enum ServiceRequest: Codable, Sendable {
    case environment
    case tasks
    case saveTask(BackupTask)
    case deleteTask(UUID)
    case importTasks([BackupTask])
    case statuses
    case history(UUID)
    case changes(taskID: UUID, runID: UUID)
    case preflight(UUID)
    case startCopy(UUID, trigger: RunTrigger)
    case startVerify(UUID)
    case cancel(UUID)
    case archives(UUID)
    /// nil removes every archive.
    case prune(UUID, olderThanDays: Int?)
    case browse(taskID: UUID, archive: String?, path: String)
    /// Detaches a disk image attached for browsing.
    case endBrowse(UUID)
    case restore(taskID: UUID, archive: String?, items: [String], to: String, replaceExisting: Bool)
    case health(UUID)
    case startableCopy(StartableCopyRequest)
    case cancelStartableCopy
}

public extension ServiceRequest {
    /// Requests that choose what is read, written, erased or removed. The helper does these as root, so it
    /// takes them only from an administrator of the Mac; anyone may run and follow the tasks already set up.
    var needsAdministrator: Bool {
        switch self {
        case .saveTask, .deleteTask, .importTasks, .prune, .browse, .restore, .startableCopy: true
        case .environment, .tasks, .statuses, .history, .changes, .preflight, .startCopy, .startVerify, .cancel, .archives,
             .endBrowse, .health, .cancelStartableCopy: false
        }
    }
}

public enum ServiceResponse: Codable, Sendable {
    case ok
    case environment(EnvironmentInfo)
    case tasks([BackupTask])
    case statuses([TaskStatus])
    case history([RunRecord])
    case changes(RunChanges?)
    case preflight(Preflight)
    case started(UUID)
    case archives([ArchiveInfo])
    case browse([BrowseItem])
    case restored(Restorer.Result)
    case health(HealthReport)
    case failure(String)
}

public enum ServiceEvent: Codable, Sendable {
    case progress(RunProgress)
    case runFinished(RunRecord)
    case tasksChanged
    case startableProgress(Int)
    case startableFinished(String?)
}

public extension ServiceResponse {
    var failureMessage: String? {
        if case .failure(let message) = self { return message }
        return nil
    }
}
