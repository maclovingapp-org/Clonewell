import Foundation

/// One backup: copy `source` to `destination` on a schedule.
public struct BackupTask: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var source: Endpoint
    public var destination: Endpoint
    public var schedule: Schedule
    public var options: TaskOptions
    public var createdAt: Date
    /// A paused task keeps its schedule but does not run on its own.
    public var isPaused: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        source: Endpoint,
        destination: Endpoint,
        schedule: Schedule = .manual,
        options: TaskOptions = TaskOptions(),
        createdAt: Date = Date(),
        isPaused: Bool = false
    ) {
        self.id = id
        self.name = name
        self.source = source
        self.destination = destination
        self.schedule = schedule
        self.options = options
        self.createdAt = createdAt
        self.isPaused = isPaused
    }
}

/// Where a task copies from or to.
public struct Endpoint: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// A whole volume, found by its UUID wherever it is mounted.
        case volume
        /// A folder on a volume.
        case folder
        /// A disk image file that Clonewell attaches for each run (destinations only).
        case diskImage
    }

    public var kind: Kind
    /// The mount point when the task was set up (volume), the folder, or the image file.
    public var path: String
    /// The name shown in the interface: the volume's or folder's name.
    public var displayName: String
    /// The volume's UUID, so a volume is recognised when it mounts somewhere else or is renamed.
    /// For a folder, the UUID of the volume it is on.
    public var volumeUUID: String?

    public init(kind: Kind, path: String, displayName: String, volumeUUID: String? = nil) {
        self.kind = kind
        self.path = path
        self.displayName = displayName
        self.volumeUUID = volumeUUID
    }

    public static func folder(_ path: String) -> Endpoint {
        Endpoint(kind: .folder, path: path, displayName: (path as NSString).lastPathComponent)
    }

    public static func diskImage(_ path: String) -> Endpoint {
        Endpoint(kind: .diskImage, path: path,
                 displayName: ((path as NSString).lastPathComponent as NSString).deletingPathExtension)
    }
}

/// When a task runs on its own.
public struct Schedule: Codable, Sendable, Hashable {
    public enum Frequency: String, Codable, Sendable, CaseIterable {
        case manual, hourly, daily, weekly, whenConnected
    }

    public var frequency: Frequency
    /// Minute past the hour (hourly, daily, weekly).
    public var minute: Int
    /// Hour of the day, 0 to 23 (daily, weekly).
    public var hour: Int
    /// Day of the week, 1 (Sunday) to 7 (Saturday), as in `Calendar` (weekly).
    public var weekday: Int
    /// Also copy when the Mac is about to sleep on its own.
    public var beforeSleep: Bool

    public init(frequency: Frequency, minute: Int = 0, hour: Int = 22, weekday: Int = 1, beforeSleep: Bool = false) {
        self.frequency = frequency
        self.minute = min(max(minute, 0), 59)
        self.hour = min(max(hour, 0), 23)
        self.weekday = min(max(weekday, 1), 7)
        self.beforeSleep = beforeSleep
    }

    public static let manual = Schedule(frequency: .manual)
}

/// How a task copies, verifies and keeps old versions.
public struct TaskOptions: Codable, Sendable, Hashable {
    public enum VerifyMode: String, Codable, Sendable, CaseIterable {
        /// No checksum pass after copying.
        case none
        /// Re-read and compare the files this run copied.
        case copiedFiles
        /// Re-read and compare every file on both sides.
        case everything
    }

    public var verifyAfterCopy: VerifyMode
    public var archive: ArchivePolicy
    /// Extra paths to leave out, relative to the source root ("Users/me/Movies", "*.tmp").
    public var extraExclusions: [String]
    /// Copy from a frozen snapshot of the source when Clonewell can make one.
    public var useSnapshot: Bool

    public init(
        verifyAfterCopy: VerifyMode = .copiedFiles,
        archive: ArchivePolicy = ArchivePolicy(),
        extraExclusions: [String] = [],
        useSnapshot: Bool = true
    ) {
        self.verifyAfterCopy = verifyAfterCopy
        self.archive = archive
        self.extraExclusions = extraExclusions
        self.useSnapshot = useSnapshot
    }
}

/// The safety archive rule: files replaced or removed on the destination are moved into a dated
/// archive folder on the destination. Archives are removed oldest first when a run needs the space,
/// and also once they are older than `maximumAgeDays`, when that is set.
public struct ArchivePolicy: Codable, Sendable, Hashable {
    public var keepArchives: Bool
    public var maximumAgeDays: Int?

    public init(keepArchives: Bool = true, maximumAgeDays: Int? = nil) {
        self.keepArchives = keepArchives
        self.maximumAgeDays = maximumAgeDays
    }
}
