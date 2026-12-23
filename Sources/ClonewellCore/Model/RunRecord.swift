import Foundation

/// What started a run.
public enum RunTrigger: String, Codable, Sendable {
    case manual, schedule, missedSchedule, destinationConnected, beforeSleep
}

/// What a run did.
public enum RunKind: String, Codable, Sendable {
    case copy, verify, prune, restore, startableCopy
}

/// How a run ended.
public enum RunOutcome: Codable, Sendable, Hashable {
    case running
    case succeeded
    /// Finished, but some items could not be copied or did not verify.
    case finishedWithProblems
    case failed(reason: String)
    case cancelled
    /// The run was stopped by a crash, a restart or a disconnected disk. The previous copy is intact.
    case interrupted

    public var isSuccess: Bool {
        switch self {
        case .succeeded, .finishedWithProblems: true
        default: false
        }
    }

    public var isFailure: Bool {
        switch self {
        case .failed, .interrupted: true
        default: false
        }
    }
}

/// Counts of what a plan would do or a run did.
public struct ChangeCounts: Codable, Sendable, Hashable {
    /// New items on the destination.
    public var copied = 0
    /// Items whose content changed: the old version went to the archive.
    public var replaced = 0
    /// Items no longer on the source: moved to the archive.
    public var removed = 0
    /// Items whose permissions, owner, flags or extended attributes changed but not their content.
    public var metadataUpdated = 0
    public var unchanged = 0
    public var directoriesCreated = 0
    /// Bytes of file data written (new and replaced files).
    public var bytesCopied: Int64 = 0
    /// Bytes moved into the safety archive (replaced and removed files).
    public var bytesArchived: Int64 = 0
    /// Bytes of the unchanged files.
    public var bytesUnchanged: Int64 = 0
    public var excluded = 0
    public var problems = 0

    public init() {}

    public var changedItems: Int { copied + replaced + removed + metadataUpdated }
    public var isEmpty: Bool { changedItems == 0 && directoriesCreated == 0 }

    public static func + (lhs: ChangeCounts, rhs: ChangeCounts) -> ChangeCounts {
        var r = lhs
        r.copied += rhs.copied
        r.replaced += rhs.replaced
        r.removed += rhs.removed
        r.metadataUpdated += rhs.metadataUpdated
        r.unchanged += rhs.unchanged
        r.directoriesCreated += rhs.directoriesCreated
        r.bytesCopied += rhs.bytesCopied
        r.bytesArchived += rhs.bytesArchived
        r.bytesUnchanged += rhs.bytesUnchanged
        r.excluded += rhs.excluded
        r.problems += rhs.problems
        return r
    }
}

/// One item a run could not handle. `path` is relative to the task's source or destination root.
public struct RunProblem: Codable, Sendable, Hashable {
    public var path: String
    public var message: String
    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
}

/// The result of comparing checksums on both sides.
public struct VerificationSummary: Codable, Sendable, Hashable {
    public var filesChecked = 0
    public var bytesChecked: Int64 = 0
    /// Files whose checksums differ, relative paths.
    public var mismatches: [String] = []
    /// Files missing on the destination or unreadable on either side.
    public var unreadable: [String] = []
    /// Source files that changed after the copy was made, so they were not compared.
    public var changedSinceCopy = 0
    public var finishedAt: Date?

    public init() {}

    public var isClean: Bool { mismatches.isEmpty && unreadable.isEmpty }
}

/// One entry in a task's history.
public struct RunRecord: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var taskID: UUID
    public var kind: RunKind
    public var trigger: RunTrigger
    public var startedAt: Date
    public var finishedAt: Date?
    public var outcome: RunOutcome
    public var counts: ChangeCounts
    /// True when the copy was read from a frozen snapshot of the source.
    public var frozenSource: Bool
    /// Why the source was not frozen, when it was not.
    public var frozenSourceNote: String?
    public var problems: [RunProblem]
    public var verification: VerificationSummary?
    /// The safety archive folder this run moved old versions into, if any.
    public var archiveName: String?
    /// Archive folders removed to make room.
    public var prunedArchives: [String]
    /// A short note for restore and startable-copy runs ("Put back 3 items").
    public var note: String?

    public init(
        id: UUID = UUID(),
        taskID: UUID,
        kind: RunKind,
        trigger: RunTrigger,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        outcome: RunOutcome = .running,
        counts: ChangeCounts = ChangeCounts(),
        frozenSource: Bool = false,
        frozenSourceNote: String? = nil,
        problems: [RunProblem] = [],
        verification: VerificationSummary? = nil,
        archiveName: String? = nil,
        prunedArchives: [String] = [],
        note: String? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.kind = kind
        self.trigger = trigger
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.outcome = outcome
        self.counts = counts
        self.frozenSource = frozenSource
        self.frozenSourceNote = frozenSourceNote
        self.problems = problems
        self.verification = verification
        self.archiveName = archiveName
        self.prunedArchives = prunedArchives
        self.note = note
    }

    public var duration: TimeInterval? { finishedAt.map { $0.timeIntervalSince(startedAt) } }
}

/// The relative paths a run changed, kept beside its record (capped per list).
public struct RunChanges: Codable, Sendable, Hashable {
    public static let cap = 2_000

    public var copied: [String] = []
    public var replaced: [String] = []
    public var removed: [String] = []
    public var metadataUpdated: [String] = []

    public init() {}

    mutating func add(_ path: String, to keyPath: WritableKeyPath<RunChanges, [String]>) {
        if self[keyPath: keyPath].count < Self.cap { self[keyPath: keyPath].append(path) }
    }
}

/// Live progress of a run.
public struct RunProgress: Codable, Sendable, Hashable {
    public enum Phase: String, Codable, Sendable {
        case preparing, freezingSource, comparing, copying, finishing, verifying, pruning, restoring, erasing, done
    }

    public var taskID: UUID
    public var runID: UUID
    public var kind: RunKind
    public var phase: Phase
    public var counts: ChangeCounts
    /// Items looked at so far while comparing.
    public var itemsExamined: Int
    /// Bytes expected for this phase, when known (copy uses the preflight plan, verify the scan).
    public var bytesTotal: Int64?
    public var bytesDone: Int64
    public var startedAt: Date
    /// The top-level folder being worked on, for a calm "In Users" line. Never a full path.
    public var area: String?

    public init(taskID: UUID, runID: UUID, kind: RunKind, phase: Phase, startedAt: Date) {
        self.taskID = taskID
        self.runID = runID
        self.kind = kind
        self.phase = phase
        self.counts = ChangeCounts()
        self.itemsExamined = 0
        self.bytesTotal = nil
        self.bytesDone = 0
        self.startedAt = startedAt
        self.area = nil
    }

    /// 0...1 when the total is known.
    public var fraction: Double? {
        guard let total = bytesTotal, total > 0 else { return nil }
        return min(1, Double(bytesDone) / Double(total))
    }
}
