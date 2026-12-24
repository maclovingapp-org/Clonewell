import Darwin
import Foundation
import os

/// Clonewell's engine host. The privileged helper runs one as root (with its data in
/// `/Library/Application Support/Clonewell`); without the helper the app runs one in its own
/// process with the person's rights. Both speak `ServiceRequest` / `ServiceResponse`.
public actor BackupService {
    public static let startableTaskID = UUID(uuidString: "00000000-0000-0000-0000-00000000C10E")!
    private static let log = Logger(subsystem: ClonewellIdentity.logSubsystem, category: "service")

    public let folder: URL
    private let taskStore: TaskStore
    private let history: HistoryStore
    private let version: String
    private var tasks: [BackupTask]
    private var active: [UUID: ActiveRun] = [:]
    private var waiting: Set<UUID> = []
    private var browsing: [UUID: String] = [:]
    private var startableCancel: CancellationFlag?
    private let eventSink: @Sendable (ServiceEvent) -> Void
    private var events: SystemEvents?
    private var timer: WakeTimer?
    private var lastSleepRun: [UUID: Date] = [:]

    private struct ActiveRun {
        var runID: UUID
        var cancel: CancellationFlag
        var progress: RunProgress
    }

    public init(folder: URL, version: String, eventSink: @escaping @Sendable (ServiceEvent) -> Void) {
        self.folder = folder
        self.version = version
        self.eventSink = eventSink
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        taskStore = TaskStore(folder: folder)
        history = HistoryStore(folder: folder)
        let loaded = taskStore.load()
        tasks = loaded
        history.markUnfinishedAsInterrupted(taskIDs: loaded.map(\.id) + [Self.startableTaskID])
        SnapshotProvider.cleanUpLeftovers()
    }

    deinit {
        events?.stop()
        timer?.cancel()
    }

    // MARK: Requests

    public func handle(_ request: ServiceRequest) async -> ServiceResponse {
        switch request {
        case .environment:
            return .environment(EnvironmentInfo(isRoot: geteuid() == 0, helperVersion: version,
                                                hasFullDiskAccess: Self.hasFullDiskAccess()))
        case .tasks:
            return .tasks(tasks)
        case .saveTask(let task):
            if let index = tasks.firstIndex(where: { $0.id == task.id }) { tasks[index] = task } else { tasks.append(task) }
            return persistTasks()
        case .deleteTask(let id):
            active[id]?.cancel.cancel()
            tasks.removeAll { $0.id == id }
            history.removeAll(taskID: id)
            return persistTasks()
        case .importTasks(let imported):
            for task in imported where !tasks.contains(where: { $0.id == task.id }) { tasks.append(task) }
            return persistTasks()
        case .statuses:
            return .statuses(tasks.map(status(for:)))
        case .history(let id):
            var records = history.records(for: id)
            if let running = active[id] {
                records.removeAll { $0.id == running.runID }
                var live = RunRecord(id: running.runID, taskID: id, kind: running.progress.kind, trigger: .manual,
                                     startedAt: running.progress.startedAt)
                live.counts = running.progress.counts
                records.insert(live, at: 0)
            }
            return .history(records)
        case .changes(let taskID, let runID):
            guard let record = history.records(for: taskID).first(where: { $0.id == runID }) else { return .changes(nil) }
            return .changes(history.changes(for: record))
        case .preflight(let id):
            guard let task = task(id) else { return .failure("This task no longer exists.") }
            return .preflight(await blocking { Self.preflight(task) })
        case .startCopy(let id, let trigger):
            guard let task = task(id) else { return .failure("This task no longer exists.") }
            guard active[id] == nil else { return .failure("This task is already running.") }
            return .started(startCopy(task, trigger: trigger))
        case .startVerify(let id):
            guard let task = task(id) else { return .failure("This task no longer exists.") }
            guard active[id] == nil else { return .failure("This task is already running.") }
            return .started(startVerify(task))
        case .cancel(let id):
            active[id]?.cancel.cancel()
            return .ok
        case .archives(let id):
            guard let task = task(id) else { return .failure("This task no longer exists.") }
            guard let root = browseRoot(task) else { return .failure("\(task.destination.displayName) isn't connected.") }
            return .archives(await blocking {
                let archive = SafetyArchive(destinationRoot: root)
                return archive.list().reversed().map { ArchiveInfo(name: $0.name, date: $0.date, bytes: archive.size(of: $0)) }
            })
        case .prune(let id, let days):
            guard let task = task(id) else { return .failure("This task no longer exists.") }
            guard active[id] == nil else { return .failure("Wait for the current run to finish.") }
            guard let root = browseRoot(task) else { return .failure("\(task.destination.displayName) isn't connected.") }
            let before = VolumeFacts.freeBytes(root)
            let removed: [String] = await blocking {
                let archive = SafetyArchive(destinationRoot: root)
                if let days { return archive.prune(olderThanDays: days, keeping: []) }
                return archive.list().compactMap { entry in (try? archive.remove(entry)).map { entry.name } }
            }
            var record = RunRecord(taskID: id, kind: .prune, trigger: .manual)
            record.prunedArchives = removed
            record.outcome = .succeeded
            record.finishedAt = Date()
            let freed = max(0, VolumeFacts.freeBytes(root) - before)
            record.note = removed.isEmpty ? "No archives were old enough to remove."
                : "Removed \(PlainLanguage.items(removed.count, "archive")) and freed \(PlainLanguage.bytes(freed))."
            history.save(record)
            eventSink(.runFinished(record))
            return .ok
        case .browse(let id, let archiveName, let path):
            guard let task = task(id) else { return .failure("This task no longer exists.") }
            guard let root = browseRoot(task) else { return .failure("\(task.destination.displayName) isn't connected.") }
            guard let base = Self.base(root: root, archive: archiveName), let relative = Self.safeRelative(path) else {
                return .failure("That folder isn't part of the copy.")
            }
            return .browse(await blocking { Self.list(base: base, relative: relative, hideClonewell: archiveName == nil) })
        case .endBrowse(let id):
            if active[id] == nil, let mounted = browsing.removeValue(forKey: id) {
                await blocking { DiskImage.detach(mounted) }
            }
            return .ok
        case .restore(let id, let archiveName, let items, let target, let replace):
            guard let task = task(id) else { return .failure("This task no longer exists.") }
            guard let root = browseRoot(task) else { return .failure("\(task.destination.displayName) isn't connected.") }
            guard let base = Self.base(root: root, archive: archiveName) else { return .failure("That archive no longer exists.") }
            let paths = items.compactMap(Self.safeRelative).map { (base as NSString).appendingPathComponent($0) }
            guard paths.count == items.count, !Self.isProtected(target) else { return .failure("Clonewell can't restore there.") }
            let result = await blocking { Restorer.restore(Restorer.Request(items: paths, to: target, replaceExisting: replace)) }
            var record = RunRecord(taskID: id, kind: .restore, trigger: .manual)
            record.outcome = result.problems.isEmpty ? .succeeded : .finishedWithProblems
            record.problems = result.problems
            record.finishedAt = Date()
            let place = (target as NSString).lastPathComponent
            let from = archiveName.map { " from the archive of \($0)" } ?? ""
            record.note = "Put back \(PlainLanguage.items(result.restored.count, "item")) to \(place)\(from)."
            history.save(record)
            eventSink(.runFinished(record))
            return .restored(result)
        case .health(let id):
            guard let task = task(id) else { return .failure("This task no longer exists.") }
            guard let root = browseRoot(task) else { return .failure("\(task.destination.displayName) isn't connected.") }
            return .health(await blocking { HealthCheck.run(root: root) })
        case .startableCopy(let request):
            guard startableCancel == nil else { return .failure("A startable copy is already running.") }
            return .started(startStartableCopy(request))
        case .cancelStartableCopy:
            startableCancel?.cancel()
            return .ok
        }
    }

    /// Stops the timer and the system listeners: another host (the helper) takes over scheduling.
    public func stopScheduling() {
        timer?.cancel()
        timer = nil
        events?.stop()
        events = nil
    }

    /// Detaches every image attached for browsing.
    public func shutdown() {
        for (_, mounted) in browsing { DiskImage.detach(mounted) }
        browsing.removeAll()
    }

    // MARK: Tasks and status

    private func task(_ id: UUID) -> BackupTask? { tasks.first { $0.id == id } }

    private func persistTasks() -> ServiceResponse {
        do {
            try taskStore.save(tasks)
        } catch StoreError.newerFormat {
            return .failure("These tasks were saved by a newer Clonewell. Update Clonewell to change them.")
        } catch {
            return .failure("Clonewell couldn't save the tasks.")
        }
        eventSink(.tasksChanged)
        scheduleNextWake()
        return .ok
    }

    private func lastCopy(_ id: UUID) -> RunRecord? {
        history.records(for: id).first { $0.kind == .copy && $0.outcome != .running }
    }

    private func status(for task: BackupTask) -> TaskStatus {
        let records = history.records(for: task.id).filter { $0.kind == .copy }
        let last = records.first { $0.outcome != .running }
        let lastSuccess = records.first { $0.outcome.isSuccess }?.startedAt
        return TaskStatus(
            taskID: task.id,
            running: active[task.id]?.progress,
            lastRun: last,
            lastSuccess: lastSuccess,
            nextRun: task.isPaused ? nil : ScheduleCalculator.dueDate(task, lastRun: last?.startedAt),
            destinationConnected: EndpointResolver.destinationAvailable(task.destination),
            waitingForDestination: waiting.contains(task.id)
        )
    }

    // MARK: Copy runs

    private func startCopy(_ task: BackupTask, trigger: RunTrigger) -> UUID {
        let runID = UUID()
        let cancel = CancellationFlag()
        let progress = RunProgress(taskID: task.id, runID: runID, kind: .copy, phase: .preparing, startedAt: Date())
        active[task.id] = ActiveRun(runID: runID, cancel: cancel, progress: progress)
        waiting.remove(task.id)
        eventSink(.progress(progress))
        var running = RunRecord(id: runID, taskID: task.id, kind: .copy, trigger: trigger, startedAt: progress.startedAt)
        running.outcome = .running
        history.save(running)
        if let mounted = browsing.removeValue(forKey: task.id) { DiskImage.detach(mounted) }
        Task { await self.executeCopy(task, trigger: trigger, runID: runID, startedAt: progress.startedAt, cancel: cancel) }
        return runID
    }

    private func executeCopy(_ task: BackupTask, trigger: RunTrigger, runID: UUID, startedAt: Date, cancel: CancellationFlag) async {
        let sink: @Sendable (RunProgress) -> Void = { [weak self] progress in
            Task { await self?.update(progress) }
        }
        let (record, changes) = await blocking {
            SleepGuard.whileRunning("Clonewell is copying") {
                Self.copyJob(task, trigger: trigger, runID: runID, startedAt: startedAt, cancel: cancel, progress: sink)
            }
        }
        active[task.id] = nil
        history.save(record, changes: changes)
        history.trim(taskID: task.id)
        eventSink(.runFinished(record))
        Self.log.info("Run finished for a task")
        scheduleNextWake()
    }

    private func update(_ progress: RunProgress) {
        guard var run = active[progress.taskID], run.runID == progress.runID else { return }
        run.progress = progress
        active[progress.taskID] = run
        eventSink(.progress(progress))
    }

    /// The whole copy, synchronously: resolve, check, freeze, plan, copy, verify, clean up.
    static func copyJob(_ task: BackupTask, trigger: RunTrigger, runID: UUID, startedAt: Date, cancel: CancellationFlag,
                        progress: @escaping @Sendable (RunProgress) -> Void) -> (RunRecord, RunChanges?) {
        func failed(_ reason: String) -> (RunRecord, RunChanges?) {
            var record = RunRecord(id: runID, taskID: task.id, kind: .copy, trigger: trigger, startedAt: startedAt)
            record.outcome = .failed(reason: reason)
            record.finishedAt = Date()
            return (record, nil)
        }
        var phase = RunProgress(taskID: task.id, runID: runID, kind: .copy, phase: .freezingSource, startedAt: startedAt)
        progress(phase)
        let resolved: ResolvedEndpoints
        switch EndpointResolver.forRun(task, runID: runID, freeze: true) {
        case .failure(let failure): return failed(failure.plainReason)
        case .success(let value): resolved = value
        }
        defer { resolved.cleanUp() }

        let blocking = checks(task, resolved: resolved, plan: nil).filter { $0.level == .blocking }
        if let first = blocking.first { return failed(first.detail) }

        var request = CopyRequest(taskID: task.id, runID: runID, trigger: trigger, sourceRoot: resolved.readRoot,
                                  destinationRoot: resolved.destinationRoot, sourceIsVolume: resolved.sourceIsVolume,
                                  sourceName: task.source.displayName, options: task.options,
                                  frozenSource: resolved.frozen != nil, frozenSourceNote: resolved.frozenNote,
                                  startedAt: startedAt)
        request.exactExclusions = resolved.selfExclusions
        request.destinationVolumeUUID = resolved.destinationVolume?.uuid
        if resolved.frozen == nil { request.sourceVolumeUUID = resolved.sourceVolume?.uuid }
        phase.phase = .comparing
        progress(phase)
        do {
            let plan = try CopyRunner.plan(request, cancel: cancel, progress: progress)
            request.expectedBytes = plan.counts.bytesCopied
            request.expectedArchivedBytes = plan.counts.bytesArchived
        } catch SyncError.cancelled {
            var record = RunRecord(id: runID, taskID: task.id, kind: .copy, trigger: trigger, startedAt: startedAt)
            record.outcome = .cancelled
            record.finishedAt = Date()
            return (record, nil)
        } catch {
            return failed("Clonewell couldn't read the source or the destination.")
        }

        var result = CopyRunner.run(request, cancel: cancel, progress: progress)
        // Verify against the same frozen source the copy was read from.
        if result.record.outcome.isSuccess, task.options.verifyAfterCopy != .none, !cancel.isCancelled {
            phase.phase = .verifying
            phase.counts = result.record.counts
            progress(phase)
            let only = task.options.verifyAfterCopy == .copiedFiles ? result.copiedFiles : nil
            if !(only?.isEmpty ?? false) {
                let total = task.options.verifyAfterCopy == .everything ? nil : Int64(result.record.counts.bytesCopied)
                let verifyPhase = phase
                var check = Verifier.Request(sourceRoot: resolved.readRoot, destinationRoot: resolved.destinationRoot,
                                             sourceIsVolume: resolved.sourceIsVolume, extraExclusions: task.options.extraExclusions,
                                             only: only, skipChangedSinceCopy: resolved.frozen == nil)
                check.exactExclusions = resolved.selfExclusions
                let verification = Verifier.verify(check, cancel: cancel
                ) { files, bytes in
                    var p = verifyPhase
                    p.itemsExamined = files
                    p.bytesDone = bytes
                    p.bytesTotal = total
                    progress(p)
                }
                result.record.verification = verification
                if !verification.isClean { result.record.outcome = .finishedWithProblems }
            } else {
                var empty = VerificationSummary()
                empty.finishedAt = Date()
                result.record.verification = empty
            }
        }
        result.record.finishedAt = Date()
        return (result.record, result.changes)
    }

    // MARK: Verify runs

    private func startVerify(_ task: BackupTask) -> UUID {
        let runID = UUID()
        let cancel = CancellationFlag()
        var progress = RunProgress(taskID: task.id, runID: runID, kind: .verify, phase: .verifying, startedAt: Date())
        progress.bytesTotal = lastCopy(task.id).map { $0.counts.bytesCopied + $0.counts.bytesUnchanged }
        active[task.id] = ActiveRun(runID: runID, cancel: cancel, progress: progress)
        eventSink(.progress(progress))
        let lastStart = history.records(for: task.id).first { $0.kind == .copy && $0.outcome.isSuccess }?.startedAt
        let initial = progress
        Task { [weak self] in
            guard let self else { return }
            let sink: @Sendable (RunProgress) -> Void = { [weak self] p in Task { await self?.update(p) } }
            let record = await self.blocking {
                Self.verifyJob(task, runID: runID, progress: initial, lastCopyStart: lastStart, cancel: cancel, sink: sink)
            }
            await self.finishSide(record)
        }
        return runID
    }

    private func finishSide(_ record: RunRecord) {
        active[record.taskID] = nil
        history.save(record)
        eventSink(.runFinished(record))
    }

    static func verifyJob(_ task: BackupTask, runID: UUID, progress: RunProgress, lastCopyStart: Date?,
                          cancel: CancellationFlag, sink: @escaping @Sendable (RunProgress) -> Void) -> RunRecord {
        var record = RunRecord(id: runID, taskID: task.id, kind: .verify, trigger: .manual, startedAt: progress.startedAt)
        switch EndpointResolver.forRun(task, runID: runID, freeze: false) {
        case .failure(let failure):
            record.outcome = .failed(reason: failure.plainReason)
        case .success(let resolved):
            defer { resolved.cleanUp() }
            var check = Verifier.Request(sourceRoot: resolved.sourceRoot, destinationRoot: resolved.destinationRoot,
                                         sourceIsVolume: resolved.sourceIsVolume, extraExclusions: task.options.extraExclusions,
                                         skipChangedSinceCopy: true)
            check.exactExclusions = resolved.selfExclusions
            let summary = Verifier.verify(check, cancel: cancel
            ) { files, bytes in
                var p = progress
                p.itemsExamined = files
                p.bytesDone = bytes
                sink(p)
            }
            record.verification = summary
            record.outcome = cancel.isCancelled ? .cancelled : (summary.isClean ? .succeeded : .finishedWithProblems)
        }
        record.finishedAt = Date()
        return record
    }

    // MARK: Startable copy

    private func startStartableCopy(_ request: StartableCopyRequest) -> UUID {
        let runID = UUID()
        let cancel = CancellationFlag()
        startableCancel = cancel
        let sink = eventSink
        Task {
            let result = await blocking {
                SleepGuard.whileRunning("Clonewell is making a startable copy") {
                    StartableCopy.run(request, cancel: cancel) { sink(.startableProgress($0)) }
                }
            }
            var record = RunRecord(id: runID, taskID: Self.startableTaskID, kind: .startableCopy, trigger: .manual)
            record.finishedAt = Date()
            let target = Disks.describe(request.targetMountPoint)?.name ?? request.typedName
            switch result {
            case .success:
                record.outcome = .succeeded
                record.note = "Made a startable copy on \(target). To try it, restart while holding the power button and choose it."
                sink(.startableFinished(nil))
            case .failure(let error):
                record.outcome = error == .cancelled ? .cancelled : .failed(reason: error.plainReason)
                sink(.startableFinished(error.plainReason))
            }
            self.finishStartable(record)
        }
        return runID
    }

    private func finishStartable(_ record: RunRecord) {
        startableCancel = nil
        history.save(record)
        eventSink(.runFinished(record))
    }

    // MARK: Preflight

    static func preflight(_ task: BackupTask) -> Preflight {
        var preflight = Preflight(taskID: task.id, checks: [], plan: nil, source: nil, destination: nil, madeAt: Date())
        switch EndpointResolver.forRun(task, runID: UUID(), freeze: false) {
        case .failure(let failure):
            preflight.checks = [PreflightCheck("connected", "Not connected", failure.plainReason, .blocking)]
            return preflight
        case .success(let resolved):
            defer { resolved.cleanUp() }
            preflight.source = resolved.sourceVolume
            preflight.destination = resolved.destinationVolume
            var plan: CopyPlan?
            if checks(task, resolved: resolved, plan: nil).allSatisfy({ $0.level != .blocking }) {
                var request = CopyRequest(taskID: task.id, trigger: .manual, sourceRoot: resolved.sourceRoot,
                                          destinationRoot: resolved.destinationRoot, sourceIsVolume: resolved.sourceIsVolume,
                                          sourceName: task.source.displayName, options: task.options)
                request.exactExclusions = resolved.selfExclusions
                plan = try? CopyRunner.plan(request)
            }
            preflight.plan = plan
            preflight.checks = checks(task, resolved: resolved, plan: plan)
            return preflight
        }
    }

    /// Every check on a run's endpoints. With a plan, the space check uses its numbers.
    static func checks(_ task: BackupTask, resolved: ResolvedEndpoints, plan: CopyPlan?) -> [PreflightCheck] {
        var checks: [PreflightCheck] = []
        let isRoot = geteuid() == 0
        let src = resolved.sourceRoot
        let dst = resolved.destinationRoot
        let srcFacts = VolumeFacts.of(src)
        let dstFacts = VolumeFacts.of(dst)
        let dstName = resolved.destinationVolume?.name ?? task.destination.displayName

        // Where the copy goes.
        if let volume = resolved.destinationVolume {
            checks.append(PreflightCheck("destination", "Destination", volume.plainDescription, .good))
        }
        let srcReal = (VolumeFacts.realPath(src) ?? (src as NSString).resolvingSymlinksInPath) + "/"
        let dstReal = (VolumeFacts.realPath(dst) ?? (dst as NSString).resolvingSymlinksInPath) + "/"
        if srcReal == dstReal || dstReal.hasPrefix(srcReal) || srcReal.hasPrefix(dstReal) {
            checks.append(PreflightCheck("overlap", "Same place",
                                         "The destination can't be inside the source, or the source inside the destination.", .blocking))
        }
        if let srcFacts, let dstFacts, srcFacts.deviceNode == dstFacts.deviceNode, resolved.sourceIsVolume {
            checks.append(PreflightCheck("samedisk", "Same disk", "A copy on the same volume isn't a backup. Choose another disk.", .blocking))
        }

        // Format.
        if let dstFacts {
            if dstFacts.isReadOnly {
                checks.append(PreflightCheck("readonly", "Read-only", "\(dstName) is read-only.", .blocking))
            }
            if dstFacts.isForeignFormat {
                checks.append(PreflightCheck("format", "Format",
                    "\(dstName) is formatted as \(dstFacts.fileSystem.uppercased()), which can't keep a Mac's permissions, owners, links or extended attributes. Erase it as APFS in Disk Utility first.",
                    .blocking))
            } else if dstFacts.isAPFS {
                checks.append(PreflightCheck("format", "Format", "APFS", .good))
            } else if dstFacts.isHFS {
                checks.append(PreflightCheck("format", "Format", "Mac OS Extended. It works; APFS is faster and keeps clones.", .notice))
            } else if !dstFacts.isLocal {
                checks.append(PreflightCheck("format", "Format", "Network disks aren't supported yet.", .blocking))
            }
            if dstFacts.ignoresOwnership && resolved.sourceIsVolume {
                checks.append(PreflightCheck("ownership", "Owners",
                    "\(dstName) ignores ownership, so file owners won't be kept. In the Finder, choose File > Get Info on the disk and turn off \"Ignore ownership on this volume\".",
                    .warning))
            }
        }

        // Encryption.
        let srcEncrypted = resolved.sourceVolume?.isEncrypted ?? false
        let dstEncrypted = resolved.destinationVolume?.isEncrypted ?? false
        if dstEncrypted {
            checks.append(PreflightCheck("encryption", "Encryption", "Encrypted", .good))
        } else if srcEncrypted {
            checks.append(PreflightCheck("encryption", "Encryption",
                "Your source is encrypted but \(dstName) isn't. Anyone who has the disk can read the copy. Encrypt it in the Finder (right-click > Encrypt) to protect it.",
                .warning))
        } else {
            checks.append(PreflightCheck("encryption", "Encryption", "Not encrypted", .notice))
        }

        // Space.
        if let plan, let dstFacts {
            let need = plan.counts.bytesCopied + CopyRunner.safetyMargin(totalBytes: dstFacts.totalBytes)
            let free = dstFacts.availableBytes
            let archives = SafetyArchive(destinationRoot: dst)
            let archived = archives.list().reduce(Int64(0)) { $0 + archives.size(of: $1) }
            let reclaim = task.options.archive.keepArchives ? plan.counts.bytesArchived : 0
            if need <= free {
                checks.append(PreflightCheck("space", "Space",
                    "\(PlainLanguage.bytes(free)) free, about \(PlainLanguage.bytes(plan.counts.bytesCopied)) to write.", .good))
            } else if need <= free + archived + reclaim {
                checks.append(PreflightCheck("space", "Space",
                    "Clonewell will remove the oldest archives to make room for \(PlainLanguage.bytes(plan.counts.bytesCopied)).", .notice))
            } else {
                checks.append(PreflightCheck("space", "Space",
                    "\(dstName) needs \(PlainLanguage.bytes(need - free - archived - reclaim)) more free space for this copy.", .blocking))
            }
        }

        // Another backup on the disk.
        switch Disks.foreignBackup(at: resolved.destinationVolume?.mountPoint ?? dst, taskID: task.id) {
        case .timeMachine:
            checks.append(PreflightCheck("foreign", "Time Machine",
                "\(dstName) holds Time Machine backups. Clonewell adds its copy beside them and never changes them, but a disk used for one kind of backup is safer.",
                .warning))
        case .otherApp:
            checks.append(PreflightCheck("foreign", "Another backup",
                "\(dstName) looks like another backup app's disk. Clonewell won't touch that backup, but check you chose the right disk.",
                .warning))
        case .otherClonewellTask:
            if task.destination.kind != .folder {
                checks.append(PreflightCheck("foreign", "Another copy",
                    "\(dstName) already holds a copy made by a different Clonewell task. This task would replace it.", .warning))
            }
        case nil:
            break
        }

        // Point in time.
        if resolved.frozen != nil {
            checks.append(PreflightCheck("frozen", "Point in time", "Copied from a frozen snapshot of the source.", .good))
        } else if isRoot {
            checks.append(PreflightCheck("frozen", "Point in time",
                "Clonewell will copy from a frozen snapshot when macOS can make one.", .good))
        } else {
            checks.append(PreflightCheck("frozen", "Point in time",
                "Copied from the live disk. Install the helper so files changing during the copy can't mix versions.", .notice))
        }
        if !isRoot && resolved.sourceIsVolume {
            checks.append(PreflightCheck("access", "Access",
                "Without the helper, Clonewell copies only what your account can read. Install it for a complete copy.", .notice))
        }
        if let plan, plan.counts.problems > 0 {
            checks.append(PreflightCheck("problems", "Unreadable items",
                "\(PlainLanguage.items(plan.counts.problems, "item")) can't be read and will be skipped.", .notice))
        }
        return checks
    }

    // MARK: Browse and restore

    /// The destination root for browsing, attaching a disk image when needed (kept until the next run).
    private func browseRoot(_ task: BackupTask) -> String? {
        if let mounted = browsing[task.id], FileManager.default.fileExists(atPath: mounted) { return mounted }
        switch EndpointResolver.destination(task.destination, attach: true) {
        case .failure: return nil
        case .success(let value):
            if let attached = value.attached { browsing[task.id] = attached }
            return value.root
        }
    }

    static func base(root: String, archive: String?) -> String? {
        guard let archive else { return root }
        guard safeRelative(archive) != nil, !archive.contains("/") else { return nil }
        let path = (SafetyArchive(destinationRoot: root).archiveFolder as NSString).appendingPathComponent(archive)
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    /// A relative path with no way out of its base.
    static func safeRelative(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        if parts.contains("..") || path.hasPrefix("/") && parts.isEmpty == false && path.hasPrefix("//") { return nil }
        if parts.contains(where: { $0 == ".." }) { return nil }
        return parts.filter { $0 != "." }.joined(separator: "/")
    }

    static func isProtected(_ target: String) -> Bool {
        let path = (target as NSString).standardizingPath
        return ["/System", "/usr", "/bin", "/sbin", "/private/var/db"].contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    static func list(base: String, relative: String, hideClonewell: Bool) -> [BrowseItem] {
        let directory = relative.isEmpty ? base : (base as NSString).appendingPathComponent(relative)
        guard let fd = try? DirectoryReader.open(directory), let entries = try? DirectoryReader.list(fd) else { return [] }
        close(fd)
        return entries.compactMap { entry -> BrowseItem? in
            if relative.isEmpty && hideClonewell && entry.name == ClonewellIdentity.destinationFolderName { return nil }
            if entry.name.hasPrefix(TreeSync.temporaryPrefix) { return nil }
            return BrowseItem(name: entry.name, path: join(relative, entry.name), type: entry.type, size: entry.size,
                              modified: Date(timeIntervalSince1970: Double(entry.mtimeSec)))
        }
        .sorted { a, b in
            if (a.type == .directory) != (b.type == .directory) { return a.type == .directory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    // MARK: Scheduling

    /// Starts the timer and listens for disks, waking and idle sleep. Idle until something happens.
    public func startScheduling() {
        let events = SystemEvents()
        events.onVolumeMounted = { [weak self] path in Task { await self?.volumeMounted(path) } }
        events.onWake = { [weak self] in Task { await self?.evaluate(reason: .missedSchedule) } }
        events.onIdleSleep = { [weak self] allow in
            Task {
                let held = await self?.runBeforeSleep() ?? false
                allow(!held)
            }
        }
        events.start()
        self.events = events
        evaluate(reason: .missedSchedule)
    }

    private func scheduleNextWake() {
        guard events != nil else { return }
        let lastRuns = Dictionary(tasks.compactMap { task in lastCopy(task.id).map { (task.id, $0.startedAt) } },
                                  uniquingKeysWith: { first, _ in first })
        guard let next = ScheduleCalculator.nextWake(tasks: tasks, lastRuns: lastRuns) else {
            timer?.cancel()
            timer = nil
            return
        }
        timer?.cancel()
        timer = WakeTimer(at: next) { [weak self] in Task { await self?.evaluate(reason: .schedule) } }
    }

    /// Starts every due task whose destination is here; the rest wait for their disk.
    private func evaluate(reason: RunTrigger) {
        for task in tasks where active[task.id] == nil {
            let last = lastCopy(task.id)?.startedAt
            guard ScheduleCalculator.isDue(task, lastRun: last) else { continue }
            if EndpointResolver.destinationAvailable(task.destination) {
                let trigger: RunTrigger = ScheduleCalculator.isMissed(task, lastRun: last) ? .missedSchedule : .schedule
                _ = startCopy(task, trigger: trigger)
            } else {
                waiting.insert(task.id)
            }
        }
        scheduleNextWake()
    }

    private func volumeMounted(_ path: String) {
        let uuid = Disks.describe(path)?.uuid
        for task in tasks where active[task.id] == nil {
            let matches = task.destination.volumeUUID != nil && task.destination.volumeUUID == uuid
                || task.destination.path.hasPrefix(path + "/") || task.destination.path == path
            guard matches else { continue }
            let last = lastCopy(task.id)?.startedAt
            if ScheduleCalculator.shouldRunOnConnect(task, lastRun: last) {
                _ = startCopy(task, trigger: .destinationConnected)
            } else if ScheduleCalculator.isDue(task, lastRun: last) {
                _ = startCopy(task, trigger: .missedSchedule)
            }
        }
    }

    /// Called when the Mac wants to sleep on its own. Starts "before sleep" runs and returns true
    /// while any run is going, so idle sleep waits for it.
    private func runBeforeSleep() -> Bool {
        let now = Date()
        for task in tasks where task.schedule.beforeSleep && !task.isPaused && active[task.id] == nil {
            if let last = lastCopy(task.id)?.startedAt, now.timeIntervalSince(last) < 3_600 { continue }
            if let last = lastSleepRun[task.id], now.timeIntervalSince(last) < 3_600 { continue }
            guard EndpointResolver.destinationAvailable(task.destination) else { continue }
            lastSleepRun[task.id] = now
            _ = startCopy(task, trigger: .beforeSleep)
        }
        return !active.isEmpty
    }

    // MARK: Helpers

    /// Runs blocking file-system work on a background queue, off the actor.
    private func blocking<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: work()) }
        }
    }

    /// Full Disk Access shows as being able to read the protected TCC database folder.
    public static func hasFullDiskAccess() -> Bool {
        let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { close(fd); return true }
        return false
    }
}
