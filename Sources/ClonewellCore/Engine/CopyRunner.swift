import Darwin
import Foundation
import os

/// Everything a copy run needs, already resolved to paths (a snapshot mount, an attached image).
public struct CopyRequest: Sendable {
    public var taskID: UUID
    public var runID: UUID
    public var trigger: RunTrigger
    public var sourceRoot: String
    public var destinationRoot: String
    public var sourceIsVolume: Bool
    public var sourceName: String
    public var options: TaskOptions
    public var frozenSource: Bool
    public var frozenSourceNote: String?
    /// Bytes the plan expects to write, if a plan was made.
    public var expectedBytes: Int64?
    /// Bytes the plan expects to move into the archive (which can be given up if space runs out).
    public var expectedArchivedBytes: Int64 = 0
    public var startedAt: Date
    /// Paths left out literally, relative to the source.
    public var exactExclusions: [String] = []
    /// The volumes this run was checked against. Planning can take a long time; if another disk has been
    /// mounted at the same place since, the run must not start.
    public var sourceVolumeUUID: String?
    public var destinationVolumeUUID: String?
    /// Seconds between progress reports.
    public var progressInterval: Double = 0.2

    public init(taskID: UUID, runID: UUID = UUID(), trigger: RunTrigger, sourceRoot: String, destinationRoot: String,
                sourceIsVolume: Bool, sourceName: String, options: TaskOptions, frozenSource: Bool = false,
                frozenSourceNote: String? = nil, expectedBytes: Int64? = nil, startedAt: Date = Date()) {
        self.taskID = taskID
        self.runID = runID
        self.trigger = trigger
        self.sourceRoot = sourceRoot
        self.destinationRoot = destinationRoot
        self.sourceIsVolume = sourceIsVolume
        self.sourceName = sourceName
        self.options = options
        self.frozenSource = frozenSource
        self.frozenSourceNote = frozenSourceNote
        self.expectedBytes = expectedBytes
        self.startedAt = startedAt
    }
}

/// What a dry run found.
public struct CopyPlan: Sendable, Codable, Hashable {
    public var counts: ChangeCounts
    public var changes: RunChanges
    public var problems: [RunProblem]
    public var madeAt: Date

    public init(counts: ChangeCounts, changes: RunChanges, problems: [RunProblem], madeAt: Date) {
        self.counts = counts
        self.changes = changes
        self.problems = problems
        self.madeAt = madeAt
    }
}

/// The outcome of a copy run.
public struct CopyResult: Sendable {
    public var record: RunRecord
    public var changes: RunChanges
    /// Files written, for verifying just those; `nil` when there were too many to list.
    public var copiedFiles: [String]?
}

public enum CopyRunner {
    private static let log = Logger(subsystem: ClonewellIdentity.logSubsystem, category: "copy")

    /// Space kept free on the destination beyond what a run writes: 5% of the disk, at most 1 GB.
    public static func safetyMargin(totalBytes: Int64) -> Int64 {
        min(1 << 30, totalBytes / 20)
    }

    /// Compares the trees and reports what a run would copy, replace and remove. Changes nothing.
    public static func plan(_ request: CopyRequest, cancel: CancellationFlag = CancellationFlag(),
                            progress: @escaping @Sendable (RunProgress) -> Void = { _ in }) throws -> CopyPlan {
        let state = try? DestinationState.load(destinationRoot: request.destinationRoot)
        let facts = VolumeFacts.of(request.destinationRoot)
        let sync = TreeSync(config: configuration(for: request, state: state, facts: facts, dryRun: true),
                            archive: nil, cancel: cancel,
                            progress: progressHandler(request, phase: .comparing, progress))
        try sync.run()
        return CopyPlan(counts: sync.counts, changes: sync.changes, problems: sync.problems, madeAt: Date())
    }

    /// Runs the copy. Never throws: every ending becomes a `RunRecord`.
    public static func run(_ request: CopyRequest, cancel: CancellationFlag = CancellationFlag(),
                           progress: @escaping @Sendable (RunProgress) -> Void = { _ in }) -> CopyResult {
        var record = RunRecord(id: request.runID, taskID: request.taskID, kind: .copy, trigger: request.trigger,
                               startedAt: request.startedAt, frozenSource: request.frozenSource,
                               frozenSourceNote: request.frozenSourceNote)
        func finish(_ outcome: RunOutcome, changes: RunChanges = RunChanges(), copied: [String]? = []) -> CopyResult {
            record.outcome = outcome
            record.finishedAt = Date()
            return CopyResult(record: record, changes: changes, copiedFiles: copied)
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: request.sourceRoot) else {
            return finish(.failed(reason: "The source isn't available."))
        }
        guard let facts = VolumeFacts.of(request.destinationRoot), fm.fileExists(atPath: request.destinationRoot) else {
            return finish(.failed(reason: "The destination isn't connected."))
        }
        if facts.isReadOnly { return finish(.failed(reason: "The destination is read-only.")) }
        if let uuid = request.destinationVolumeUUID, VolumeFacts.uuid(of: request.destinationRoot) != uuid {
            return finish(.failed(reason: "A different disk is mounted at the destination now. Nothing was changed."))
        }
        if let uuid = request.sourceVolumeUUID, VolumeFacts.uuid(of: request.sourceRoot) != uuid {
            return finish(.failed(reason: "A different disk is mounted at the source now. Nothing was changed."))
        }

        let archive = SafetyArchive(destinationRoot: request.destinationRoot)
        do {
            try fm.createDirectory(atPath: archive.clonewellFolder, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o755])
        } catch {
            return finish(.failed(reason: "Clonewell can't write to the destination."))
        }

        // One run per destination at a time.
        let lockPath = (archive.clonewellFolder as NSString).appendingPathComponent("lock")
        let lockFD = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard lockFD >= 0 else { return finish(.failed(reason: "Clonewell can't write to the destination.")) }
        defer { close(lockFD) }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            return finish(.failed(reason: "Another copy to this destination is already running."))
        }
        // When a disk is pulled out, its mount folder can remain as an ordinary folder on this Mac.
        // Everything written by path checks that it is still on the destination.
        var lockFacts = stat()
        fstat(lockFD, &lockFacts)
        let device = lockFacts.st_dev

        var state: DestinationState
        do {
            state = try DestinationState.load(destinationRoot: request.destinationRoot) ?? DestinationState()
        } catch StoreError.newerFormat {
            return finish(.failed(reason: "A newer version of Clonewell made this copy. Update Clonewell to continue."))
        } catch {
            state = DestinationState()
        }
        let resumed = state.runInProgress != nil
        state.taskID = request.taskID
        state.sourceName = request.sourceName
        state.runInProgress = request.runID
        state.runInProgressStart = request.startedAt
        do { try state.save(destinationRoot: request.destinationRoot) } catch {
            return finish(.failed(reason: "Clonewell can't write to the destination."))
        }
        if resumed { record.note = "The previous run stopped part way. This run finished it." }

        let session = ArchiveSession(archive: archive, startedAt: request.startedAt, device: device)
        var pruned: [String] = []
        let root = request.destinationRoot

        var droppedCurrentArchive = false
        // Make room before writing anything, so a run that can't fit never starts.
        if let expected = request.expectedBytes {
            let target = expected + safetyMargin(totalBytes: facts.totalBytes)
            if VolumeFacts.freeBytes(root) < target {
                pruned += archive.prune(until: target, keeping: [session.name]) { VolumeFacts.freeBytes(root) }
            }
            // Old versions this run would archive can be given up for space, so they count as room.
            let reclaimable = request.options.archive.keepArchives ? request.expectedArchivedBytes : 0
            if VolumeFacts.freeBytes(root) + reclaimable < target {
                state.runInProgress = nil
                try? state.save(destinationRoot: root)
                record.prunedArchives = pruned
                let need = ByteCountFormatter.string(fromByteCount: target - VolumeFacts.freeBytes(root) - reclaimable,
                                                     countStyle: .file)
                return finish(.failed(reason: "The destination needs \(need) more free space for this copy. Nothing was changed."))
            }
        }

        let sync = TreeSync(
            config: configuration(for: request, state: state, facts: facts, dryRun: false),
            archive: session,
            cancel: cancel,
            makeRoom: { needed in
                guard archive.isOnDevice(device) else { return false }
                // Oldest archives go first.
                let removed = archive.prune(until: VolumeFacts.freeBytes(root) + needed, keeping: [session.name]) {
                    VolumeFacts.freeBytes(root)
                }
                pruned += removed
                if !removed.isEmpty { return true }
                // Then the old versions this run has set aside.
                if session.discardContents() {
                    droppedCurrentArchive = true
                    return true
                }
                return false
            },
            progress: progressHandler(request, phase: .copying, expectedBytes: request.expectedBytes, progress)
        )

        let outcome: RunOutcome
        do {
            try sync.run()
            outcome = sync.counts.problems == 0 ? .succeeded : .finishedWithProblems
            state.lastCompleteRunStart = request.startedAt
            state.lastCompleteRunEnd = Date()
        } catch SyncError.cancelled {
            outcome = .cancelled
        } catch SyncError.destinationFull {
            outcome = .failed(reason: "The destination is full, and there were no older archives left to remove. "
                + "Every item on it is either the new or the previous version; nothing is half-copied.")
        } catch SyncError.sourceUnavailable {
            outcome = .failed(reason: "The source disappeared during the copy.")
        } catch SyncError.destinationUnavailable {
            outcome = .failed(reason: "The destination was disconnected during the copy.")
        } catch {
            outcome = .failed(reason: String(describing: error))
        }
        state.runInProgress = nil
        state.runInProgressStart = nil
        let isConnected = archive.isOnDevice(device)
        if isConnected { try? state.save(destinationRoot: root) }

        if isConnected, let days = request.options.archive.maximumAgeDays, request.options.archive.keepArchives {
            pruned += archive.prune(olderThanDays: days, keeping: [session.name])
        }
        record.counts = sync.counts
        record.problems = sync.problems
        record.archiveName = session.used && FileManager.default.fileExists(atPath: session.root) ? session.name : nil
        if droppedCurrentArchive {
            let note = "The destination needed the space, so old versions from this run were not kept."
            record.note = record.note.map { $0 + " " + note } ?? note
        }
        record.prunedArchives = pruned
        log.info("Copy run finished: \(sync.counts.changedItems, privacy: .public) changes, \(sync.counts.problems, privacy: .public) problems")
        return finish(outcome, changes: sync.changes, copied: sync.copiedFiles)
    }

    static func configuration(for request: CopyRequest, state: DestinationState?, facts: VolumeFacts?, dryRun: Bool) -> SyncConfiguration {
        let isRoot = geteuid() == 0
        let honoursOwnership = !(facts?.ignoresOwnership ?? true)
        var config = SyncConfiguration(
            sourceRoot: request.sourceRoot,
            destinationRoot: request.destinationRoot,
            rules: ExclusionRules.forTask(sourceIsVolume: request.sourceIsVolume, extra: request.options.extraExclusions,
                                          exact: request.exactExclusions),
            dryRun: dryRun,
            isRoot: isRoot,
            preserveOwnership: isRoot && honoursOwnership,
            nanosecondTimes: facts?.isAPFS ?? true,
            metadataRefreshSince: state?.lastCompleteRunStart.map { Int($0.timeIntervalSince1970) },
            keepArchives: request.options.archive.keepArchives,
            preserveClones: facts?.isAPFS ?? false
        )
        config.destinationHonoursOwnership = honoursOwnership
        config.destinationIgnoresCase = VolumeFacts.ignoresCase(request.destinationRoot)
        config.sourceIgnoresCase = VolumeFacts.ignoresCase(request.sourceRoot)
        config.progressInterval = request.progressInterval
        return config
    }

    private static func progressHandler(_ request: CopyRequest, phase: RunProgress.Phase, expectedBytes: Int64? = nil,
                                        _ sink: @escaping @Sendable (RunProgress) -> Void) -> (ChangeCounts, Int, Int64, String?) -> Void {
        { counts, examined, currentFile, area in
            var progress = RunProgress(taskID: request.taskID, runID: request.runID, kind: .copy, phase: phase,
                                       startedAt: request.startedAt)
            progress.counts = counts
            progress.itemsExamined = examined
            progress.bytesTotal = expectedBytes
            progress.bytesDone = counts.bytesCopied + currentFile
            progress.area = area
            sink(progress)
        }
    }
}
