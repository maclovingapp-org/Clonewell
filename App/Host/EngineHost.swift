import ClonewellCore
import Foundation
import ServiceManagement

/// Where the engine runs: the privileged helper, or (until it is installed) inside the app with the
/// person's own rights.
protocol EngineHost: AnyObject {
    var kind: HostKind { get }
    var onEvent: ((ServiceEvent) -> Void)? { get set }
    func send(_ request: ServiceRequest) async -> ServiceResponse
}

enum HostKind: Equatable {
    case helper
    case inProcess
    case sample
}

/// The engine inside the app. Used until the helper is approved, and in the Debug fixture mode.
final class InProcessHost: EngineHost {
    let kind = HostKind.inProcess
    var onEvent: ((ServiceEvent) -> Void)?
    private let service: BackupService

    init(folder: URL) {
        let relay = EventRelay()
        service = BackupService(folder: folder, version: AppInfo.version) { event in relay.forward(event) }
        relay.host = self
        let service = service
        Task { await service.startScheduling() }
    }

    func send(_ request: ServiceRequest) async -> ServiceResponse {
        await service.handle(request)
    }

    /// Hands scheduling over: used when the helper takes over.
    func stop() {
        let service = service
        Task {
            await service.stopScheduling()
            await service.shutdown()
        }
    }

    static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppInfo.dataFolderName, isDirectory: true)
    }
}

/// Carries events from the engine's threads to the main actor.
nonisolated private final class EventRelay: @unchecked Sendable {
    nonisolated(unsafe) weak var host: InProcessHost?
    nonisolated func forward(_ event: ServiceEvent) {
        Task { @MainActor [weak self] in self?.host?.onEvent?(event) }
    }
}

/// The privileged helper over XPC. Each side checks the other's code signature.
final class HelperHost: NSObject, EngineHost, ClonewellClientXPC {
    let kind = HostKind.helper
    var onEvent: ((ServiceEvent) -> Void)?
    private var connection: NSXPCConnection?

    private func makeConnection() -> NSXPCConnection {
        if let connection { return connection }
        let connection = NSXPCConnection(machServiceName: ClonewellIdentity.helperMachService, options: .privileged)
        connection.setCodeSigningRequirement(ClonewellIdentity.helperCodeRequirement)
        connection.remoteObjectInterface = NSXPCInterface(with: NSProtocolFromString("ClonewellHelperXPC")!)
        connection.exportedInterface = NSXPCInterface(with: NSProtocolFromString("ClonewellClientXPC")!)
        connection.exportedObject = self
        connection.invalidationHandler = { [weak self] in
            Task { @MainActor in self?.connection = nil }
        }
        connection.interruptionHandler = { [weak self] in
            Task { @MainActor in self?.connection = nil }
        }
        connection.resume()
        self.connection = connection
        return connection
    }

    func send(_ request: ServiceRequest) async -> ServiceResponse {
        let data = ServiceCoding.encode(request)
        let connection = makeConnection()
        return await withCheckedContinuation { continuation in
            let once = Once()
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                if once.claim() {
                    continuation.resume(returning: .failure("Clonewell can't reach its helper."))
                }
            } as? any ClonewellHelperXPC
            guard let proxy else {
                if once.claim() { continuation.resume(returning: .failure("Clonewell can't reach its helper.")) }
                return
            }
            proxy.perform(data) { reply in
                guard once.claim() else { return }
                continuation.resume(returning: ServiceCoding.decode(ServiceResponse.self, from: reply)
                    ?? .failure("The helper sent an answer Clonewell didn't understand."))
            }
        }
    }

    nonisolated func receive(_ event: Data) {
        guard let decoded = ServiceCoding.decode(ServiceEvent.self, from: event) else { return }
        Task { @MainActor [weak self] in self?.onEvent?(decoded) }
    }
}

nonisolated private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Installs and removes the helper with `SMAppService` (macOS asks an administrator to approve it).
enum HelperInstaller {
    static var service: SMAppService { SMAppService.daemon(plistName: ClonewellIdentity.helperPlistName) }

    enum State: Equatable {
        case notInstalled, needsApproval, installed, unavailable
    }

    static var state: State {
        switch service.status {
        case .enabled: .installed
        case .requiresApproval: .needsApproval
        case .notRegistered: .notInstalled
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    /// Registers the helper. macOS then asks for approval in System Settings > General > Login Items.
    static func install() throws {
        try service.register()
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    static func uninstall() async throws {
        try await service.unregister()
    }

    static func openApproval() { SMAppService.openSystemSettingsLoginItems() }
}

/// Launch at login, off by default.
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

enum AppInfo {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0" }
    static var isFixtureMode: Bool {
        #if DEBUG
        return CommandLine.arguments.contains("-ClonewellFixtures")
        #else
        return false
        #endif
    }
    static var isSampleMode: Bool {
        #if DEBUG
        return CommandLine.arguments.contains("-ClonewellSample")
        #else
        return false
        #endif
    }
    static var dataFolderName: String { isFixtureMode ? "Clonewell-Fixtures" : "Clonewell" }
}
