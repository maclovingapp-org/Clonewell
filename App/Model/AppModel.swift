import ClonewellCore
import Foundation
import Observation
import SwiftUI
import UserNotifications

/// What the index column has selected.
enum IndexSelection: Hashable {
    case task(UUID)
    case wholeMac
    case startable
}

/// The app's state, shared by the main window, the menu bar item and Settings.
@Observable
final class AppModel {
    private(set) var host: any EngineHost
    private(set) var tasks: [BackupTask] = []
    private(set) var statuses: [UUID: TaskStatus] = [:]
    private(set) var history: [UUID: [RunRecord]] = [:]
    private(set) var environment: EnvironmentInfo?
    private(set) var helperState: HelperInstaller.State = .notInstalled
    private(set) var loaded = false

    var selection: IndexSelection?
    var preflight: Preflight?
    var preflightLoading: UUID?
    var editor: TaskDraft?
    var restoreTask: UUID?
    var runDetail: RunRecord?
    var confirmDelete: UUID?
    var message: String?

    var startableProgress: Int?
    var startableResult: String?
    var startableRunning = false

    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init(host: (any EngineHost)? = nil) {
        if let host {
            self.host = host
        } else if !AppInfo.isFixtureMode && HelperInstaller.state == .installed {
            self.host = HelperHost()
        } else {
            self.host = InProcessHost(folder: InProcessHost.defaultFolder)
        }
        attach()
        Task { await self.start() }
    }

    private func attach() {
        host.onEvent = { [weak self] event in self?.handle(event) }
    }

    var hostKind: HostKind { host.kind }

    func start() async {
        helperState = HelperInstaller.state
        if case .environment(let info) = await host.send(.environment) {
            environment = info
        } else if host.kind == .helper {
            // The helper didn't answer: carry on in the app until it does.
            (host as? InProcessHost)?.stop()
            host = InProcessHost(folder: InProcessHost.defaultFolder)
            attach()
            if case .environment(let info) = await host.send(.environment) { environment = info }
        }
        await refresh()
        loaded = true
        if selection == nil, let first = tasks.first { selection = .task(first.id) }
        #if DEBUG
        // Debug only: start every task as Copy Now's Start Copy does, for unattended checks.
        if CommandLine.arguments.contains("-ClonewellCopyAllNow") {
            for task in tasks { await startCopy(task.id) }
        }
        #endif
    }

    // MARK: Data

    func refresh() async {
        if case .tasks(let list) = await host.send(.tasks) { tasks = list }
        if case .statuses(let list) = await host.send(.statuses) {
            statuses = Dictionary(uniqueKeysWithValues: list.map { ($0.taskID, $0) })
        }
        if case .task(let id) = selection { await loadHistory(id) }
    }

    func loadHistory(_ id: UUID) async {
        if case .history(let records) = await host.send(.history(id)) { history[id] = records }
    }

    func task(_ id: UUID) -> BackupTask? { tasks.first { $0.id == id } }

    /// Disks to offer in the task editor.
    func volumes() async -> [VolumeDescription] {
        #if DEBUG
        if host.kind == .sample { return SampleHost.volumes }
        #endif
        return await Task.detached { Disks.volumes() }.value
    }

    var selectedTask: BackupTask? {
        if case .task(let id) = selection { return task(id) }
        return nil
    }

    private func handle(_ event: ServiceEvent) {
        switch event {
        case .progress(let progress):
            var status = statuses[progress.taskID] ?? TaskStatus(taskID: progress.taskID, running: nil, lastRun: nil,
                                                                 lastSuccess: nil, nextRun: nil, destinationConnected: true,
                                                                 waitingForDestination: false)
            status.running = progress
            statuses[progress.taskID] = status
        case .runFinished(let record):
            statuses[record.taskID]?.running = nil
            if record.outcome.isFailure, record.kind == .copy || record.kind == .verify { Notifier.failure(record, task: task(record.taskID)) }
            if record.kind == .verify, record.outcome == .finishedWithProblems { Notifier.failure(record, task: task(record.taskID)) }
            scheduleRefresh()
        case .tasksChanged:
            scheduleRefresh()
        case .startableProgress(let value):
            startableProgress = value
        case .startableFinished(let error):
            startableRunning = false
            startableResult = error ?? "done"
        }
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    // MARK: Actions

    func show(_ response: ServiceResponse) {
        if let failure = response.failureMessage { message = failure }
    }

    /// "Copy Now": the preview first, then the run.
    func copyNow(_ id: UUID) async {
        guard statuses[id]?.running == nil else { return }
        preflightLoading = id
        let response = await host.send(.preflight(id))
        preflightLoading = nil
        if case .preflight(let result) = response { preflight = result } else { show(response) }
    }

    func startCopy(_ id: UUID, trigger: RunTrigger = .manual) async {
        preflight = nil
        let response = await host.send(.startCopy(id, trigger: trigger))
        show(response)
        await refresh()
    }

    func cancel(_ id: UUID) async {
        show(await host.send(.cancel(id)))
    }

    func verify(_ id: UUID) async {
        show(await host.send(.startVerify(id)))
        await refresh()
    }

    func save(_ task: BackupTask) async {
        let response = await host.send(.saveTask(task))
        show(response)
        await refresh()
        if response.failureMessage == nil { selection = .task(task.id) }
    }

    func delete(_ id: UUID) async {
        show(await host.send(.deleteTask(id)))
        history[id] = nil
        selection = tasks.first { $0.id != id }.map { .task($0.id) }
        await refresh()
    }

    func setPaused(_ id: UUID, _ paused: Bool) async {
        guard var task = task(id) else { return }
        task.isPaused = paused
        await save(task)
    }

    func prune(_ id: UUID, olderThanDays days: Int?) async {
        show(await host.send(.prune(id, olderThanDays: days)))
        await refresh()
    }

    func archives(_ id: UUID) async -> [ArchiveInfo]? {
        let response = await host.send(.archives(id))
        if case .archives(let list) = response { return list }
        return nil
    }

    func health(_ id: UUID) async -> Result<HealthReport, PlainError> {
        let response = await host.send(.health(id))
        if case .health(let report) = response { return .success(report) }
        return .failure(PlainError(message: response.failureMessage ?? "The health check didn't finish."))
    }

    func changes(_ record: RunRecord) async -> RunChanges? {
        if case .changes(let changes) = await host.send(.changes(taskID: record.taskID, runID: record.id)) { return changes }
        return nil
    }

    func startStartableCopy(_ request: StartableCopyRequest) async {
        startableResult = nil
        startableProgress = 0
        let response = await host.send(.startableCopy(request))
        if let failure = response.failureMessage {
            startableResult = failure
            startableProgress = nil
        } else {
            startableRunning = true
        }
    }

    func cancelStartableCopy() async { _ = await host.send(.cancelStartableCopy) }

    // MARK: Helper

    func installHelper() {
        do {
            try HelperInstaller.install()
        } catch {
            message = "macOS didn't install the helper: \(error.localizedDescription)"
        }
        helperState = HelperInstaller.state
    }

    /// Switches to the helper once macOS has approved it, moving tasks made in the app over to it.
    func connectToHelperIfReady() async {
        helperState = HelperInstaller.state
        guard helperState == .installed, host.kind == .inProcess, !AppInfo.isFixtureMode else { return }
        let helper = HelperHost()
        guard case .environment(let info) = await helper.send(.environment) else { return }
        let local = tasks
        // Without an administrator the helper won't take tasks. They keep running in the app.
        if !local.isEmpty, await helper.send(.importTasks(local)).failureMessage != nil { return }
        (host as? InProcessHost)?.stop()
        host = helper
        attach()
        environment = info
        await refresh()
    }

    var isLimited: Bool { environment.map { !$0.isRoot } ?? false }
}

/// A sentence to show the person.
struct PlainError: Error {
    let message: String
}

/// Notifications, only for failures, and only once the person turned them on.
enum Notifier {
    static let settingKey = "notifyOnFailure"

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func failure(_ record: RunRecord, task: BackupTask?) {
        guard UserDefaults.standard.bool(forKey: settingKey) else { return }
        let content = UNMutableNotificationContent()
        content.title = record.kind == .verify ? "\(task?.name ?? "A copy") didn't verify" : "\(task?.name ?? "A copy") didn't finish"
        content.body = PlainLanguage.summary(record)
        let request = UNNotificationRequest(identifier: record.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
