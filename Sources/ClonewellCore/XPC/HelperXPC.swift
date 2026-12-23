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
        connection.exportedObject = HelperEndpoint(service: service)
        connection.remoteObjectInterface = NSXPCInterface(with: NSProtocolFromString("ClonewellClientXPC")!)
        connection.invalidationHandler = { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.lock.lock()
            self.connections.removeAll { $0 === connection }
            self.lock.unlock()
        }
        lock.lock()
        connections.append(connection)
        lock.unlock()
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

    init(service: BackupService) { self.service = service }

    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let decoded = ServiceCoding.decode(ServiceRequest.self, from: request) else {
            reply(ServiceCoding.encode(ServiceResponse.failure("The helper didn't understand the request.")))
            return
        }
        let service = service
        Task {
            let response = await service.handle(decoded)
            reply(ServiceCoding.encode(response))
        }
    }
}
