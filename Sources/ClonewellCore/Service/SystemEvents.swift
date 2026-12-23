import DiskArbitration
import Foundation
import IOKit
import IOKit.pwr_mgt

/// A one-shot timer on the wall clock (so it fires correctly after sleep). Nothing runs until then.
final class WakeTimer: @unchecked Sendable {
    private let source: any DispatchSourceTimer

    init(at date: Date, action: @escaping @Sendable () -> Void) {
        source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        let seconds = max(1, date.timeIntervalSinceNow)
        source.schedule(wallDeadline: .now() + seconds, leeway: .seconds(30))
        source.setEventHandler(handler: action)
        source.resume()
    }

    func cancel() { source.cancel() }
    deinit { source.cancel() }
}

/// Keeps the Mac from idle sleep while a run is going.
enum SleepGuard {
    static func whileRunning<T>(_ reason: String, _ work: () -> T) -> T {
        var assertion: IOPMAssertionID = 0
        let created = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                  IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &assertion)
        defer { if created == kIOReturnSuccess { IOPMAssertionRelease(assertion) } }
        return work()
    }
}

/// Disk mounts (DiskArbitration) and sleep and wake (IOKit), delivered as callbacks. Event-driven:
/// no polling.
final class SystemEvents: @unchecked Sendable {
    var onVolumeMounted: (@Sendable (String) -> Void)?
    var onWake: (@Sendable () -> Void)?
    /// Asked before idle sleep; call the handler with true to allow it now, false to hold it.
    var onIdleSleep: (@Sendable (@escaping @Sendable (Bool) -> Void) -> Void)?

    private let queue = DispatchQueue(label: "com.macloving.clonewell.events")
    private var session: DASession?
    private var rootPort: io_connect_t = 0
    private var notifier: io_object_t = 0
    private var notifyPort: IONotificationPortRef?

    // IOKit's message constants are macros Swift doesn't import.
    static let canSystemSleep: UInt32 = 0xE000_0270
    static let systemWillSleep: UInt32 = 0xE000_0280
    static let systemHasPoweredOn: UInt32 = 0xE000_0300

    private var retainedSelf: Unmanaged<SystemEvents>?
    private let lock = NSLock()
    private var stopped = false

    private static let descriptionChanged: DADiskDescriptionChangedCallback = { disk, _, context in
        guard let context else { return }
        Unmanaged<SystemEvents>.fromOpaque(context).takeUnretainedValue().diskChanged(disk)
    }

    private static let diskAppeared: DADiskAppearedCallback = { disk, context in
        guard let context else { return }
        Unmanaged<SystemEvents>.fromOpaque(context).takeUnretainedValue().diskChanged(disk)
    }

    private func diskChanged(_ disk: DADisk) {
        lock.lock()
        let handler = stopped ? nil : onVolumeMounted
        lock.unlock()
        guard let handler, let info = DADiskCopyDescription(disk) as? [String: Any],
              let url = info[kDADiskDescriptionVolumePathKey as String] as? URL else { return }
        handler(url.path)
    }

    func start() {
        // The registrations hold this object until stop(), so a callback never reaches freed memory.
        let retained = Unmanaged.passRetained(self)
        retainedSelf = retained
        let context = retained.toOpaque()
        if let session = DASessionCreate(kCFAllocatorDefault) {
            self.session = session
            DASessionSetDispatchQueue(session, queue)
            let keys = [kDADiskDescriptionVolumePathKey] as CFArray
            DARegisterDiskDescriptionChangedCallback(session, nil, keys, Self.descriptionChanged, context)
            DARegisterDiskAppearedCallback(session, nil, Self.diskAppeared, context)
        }

        rootPort = IORegisterForSystemPower(context, &notifyPort, { refcon, _, messageType, argument in
            guard let refcon else { return }
            let events = Unmanaged<SystemEvents>.fromOpaque(refcon).takeUnretainedValue()
            events.power(messageType, argument: argument)
        }, &notifier)
        if rootPort != 0, let notifyPort {
            IONotificationPortSetDispatchQueue(notifyPort, queue)
        }
    }

    /// Stops listening. No callback arrives once this returns.
    func stop() {
        lock.lock()
        stopped = true
        onVolumeMounted = nil
        onWake = nil
        onIdleSleep = nil
        lock.unlock()
        queue.sync {
            if let session, let context = retainedSelf?.toOpaque() {
                let changed = unsafeBitCast(Self.descriptionChanged, to: UnsafeMutableRawPointer.self)
                let appeared = unsafeBitCast(Self.diskAppeared, to: UnsafeMutableRawPointer.self)
                DAUnregisterCallback(session, changed, context)
                DAUnregisterCallback(session, appeared, context)
                DASessionSetDispatchQueue(session, nil)
            }
            session = nil
            if notifier != 0 { IODeregisterForSystemPower(&notifier) }
            if let notifyPort { IONotificationPortDestroy(notifyPort) }
            notifyPort = nil
            if rootPort != 0 { IOServiceClose(rootPort) }
            rootPort = 0
        }
        retainedSelf?.release()
        retainedSelf = nil
    }

    private func power(_ message: UInt32, argument: UnsafeMutableRawPointer?) {
        let token = Int(bitPattern: argument)
        switch message {
        case Self.canSystemSleep:
            guard let onIdleSleep else {
                IOAllowPowerChange(rootPort, token)
                return
            }
            let port = rootPort
            onIdleSleep { allow in
                if allow { IOAllowPowerChange(port, token) } else { IOCancelPowerChange(port, token) }
            }
        case Self.systemWillSleep:
            // A forced sleep (lid, menu) can't wait. Runs stop and finish at the next chance.
            IOAllowPowerChange(rootPort, token)
        case Self.systemHasPoweredOn:
            lock.lock()
            let wake = stopped ? nil : onWake
            lock.unlock()
            wake?()
        default:
            break
        }
    }
}
