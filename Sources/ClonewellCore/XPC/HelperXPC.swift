import Foundation

/// The helper's whole XPC surface: one call that carries a JSON-encoded `ServiceRequest` and
/// answers with a JSON-encoded `ServiceResponse`. The helper accepts only connections from the
/// Clonewell app signed by Clonewell's team (`ClonewellIdentity.appCodeRequirement`).
@objc(ClonewellHelperXPC)
public protocol ClonewellHelperXPC {
    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}

/// Events the helper pushes to the app: progress and finished runs.
@objc(ClonewellClientXPC)
public protocol ClonewellClientXPC {
    func receive(_ event: Data)
}

public enum ServiceCoding {
    public static func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder.clonewell.encode(value)) ?? Data()
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? JSONDecoder.clonewell.decode(type, from: data)
    }
}

/// Serves a `BackupService` over XPC. Used by the helper daemon.
public final class HelperListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let listener: NSXPCListener
    private let lock = NSLock()
    private var connections: [NSXPCConnection] = []
    public private(set) var service: BackupService!

    public init(machServiceName: String, dataFolder: URL, version: String) {
        listener = NSXPCListener(machServiceName: machServiceName)
        super.init()
        service = BackupService(folder: dataFolder, version: version) { [weak self] event in
            self?.broadcast(event)
        }
        listener.delegate = self
    }

    public func resume() { listener.resume() }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // Only the Clonewell app, signed by this team, may talk to the helper.
        connection.setCodeSigningRequirement(ClonewellIdentity.appCodeRequirement)
        connection.exportedInterface = NSXPCInterface(with: NSProtocolFromString("ClonewellHelperXPC")!)
        // The requirement is checked on each message that arrives, not on connecting. Until a first request has
        // passed it, the peer gets no events: they name the person's files.
        connection.exportedObject = HelperEndpoint(
            service: service, isAdministrator: Administrators.include(connection.effectiveUserIdentifier)
        ) { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.lock.lock()
            if !self.connections.contains(where: { $0 === connection }) { self.connections.append(connection) }
            self.lock.unlock()
        }
        connection.remoteObjectInterface = NSXPCInterface(with: NSProtocolFromString("ClonewellClientXPC")!)
        connection.invalidationHandler = { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.lock.lock()
            self.connections.removeAll { $0 === connection }
            self.lock.unlock()
        }
        connection.resume()
        return true
    }

    private func broadcast(_ event: ServiceEvent) {
        let data = ServiceCoding.encode(event)
        lock.lock()
        let current = connections
        lock.unlock()
        for connection in current {
            (connection.remoteObjectProxyWithErrorHandler { _ in } as? any ClonewellClientXPC)?.receive(data)
        }
    }
}

final class HelperEndpoint: NSObject, ClonewellHelperXPC, @unchecked Sendable {
    let service: BackupService
    let isAdministrator: Bool
    /// Called for every request, once the peer's signature has been checked.
    let onRequest: () -> Void

    init(service: BackupService, isAdministrator: Bool, onRequest: @escaping () -> Void = {}) {
        self.service = service
        self.isAdministrator = isAdministrator
        self.onRequest = onRequest
    }

    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let decoded = ServiceCoding.decode(ServiceRequest.self, from: request) else {
            reply(ServiceCoding.encode(ServiceResponse.failure("The helper didn't understand the request.")))
            return
        }
        onRequest()
        guard isAdministrator || !decoded.needsAdministrator else {
            reply(ServiceCoding.encode(ServiceResponse.failure("Only an administrator of this Mac can do this.")))
            return
        }
        let service = service
        Task {
            let response = await service.handle(decoded)
            reply(ServiceCoding.encode(response))
        }
    }
}

enum Administrators {
    /// Whether this user is root or in the "admin" group.
    static func include(_ user: uid_t) -> Bool {
        if user == 0 { return true }
        guard let entry = getpwuid(user) else { return false }
        var count: Int32 = 256
        var groups = [Int32](repeating: 0, count: Int(count))
        while getgrouplist(entry.pointee.pw_name, Int32(bitPattern: entry.pointee.pw_gid), &groups, &count) == -1 {
            guard groups.count < 65_536 else { return false }
            count = Int32(groups.count * 2)
            groups = [Int32](repeating: 0, count: Int(count))
        }
        return groups.prefix(Int(count)).contains(80)
    }
}
