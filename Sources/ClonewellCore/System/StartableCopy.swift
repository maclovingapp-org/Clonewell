import Foundation

/// "Startable copy (advanced)": Apple's `asr` replicates the whole startup volume group onto an
/// erased, dedicated volume. Root only. It erases the target, so every guard runs before it.
public struct StartableCopyRequest: Codable, Sendable, Hashable {
    /// Mount point of the target volume, as the person picked it.
    public var targetMountPoint: String
    /// The target's UUID when it was picked, so a different disk mounted there is refused.
    public var targetUUID: String?
    /// The name the person typed to confirm the erase. Must equal the volume's name exactly.
    public var typedName: String
    public var sourceMountPoint: String

    public init(targetMountPoint: String, targetUUID: String?, typedName: String, sourceMountPoint: String = "/") {
        self.targetMountPoint = targetMountPoint
        self.targetUUID = targetUUID
        self.typedName = typedName
        self.sourceMountPoint = sourceMountPoint
    }
}

public enum StartableCopy {
    /// Why a target must not be erased, or nil when it may be.
    public static func refusal(for request: StartableCopyRequest, target: VolumeDescription?) -> String? {
        guard let target else { return "The target disk isn't connected." }
        if let uuid = request.targetUUID, target.uuid != uuid { return "A different disk is mounted there now." }
        if target.isInternal || target.isStartupData || target.mountPoint == "/" {
            return "Clonewell never erases the Mac's internal disk."
        }
        if target.connection == "Disk image" { return "A startable copy needs a real external disk, not a disk image." }
        if request.typedName != target.name { return "The name you typed doesn't match the disk's name." }
        if Disks.foreignBackup(at: target.mountPoint, taskID: nil) == .timeMachine {
            return "This disk holds Time Machine backups. Choose a disk used only for the startable copy."
        }
        return nil
    }

    /// The `asr` arguments, kept separate so tests can check them without running anything.
    public static func arguments(for request: StartableCopyRequest) -> [String] {
        ["restore", "--source", request.sourceMountPoint, "--target", request.targetMountPoint, "--erase", "--noprompt"]
    }

    /// Reads a percentage from `asr`'s progress output ("....10....20").
    public static func percent(fromLine line: String) -> Int? {
        let numbers = line.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter { $0 <= 100 }
        return numbers.last
    }

    public static func run(_ request: StartableCopyRequest, cancel: CancellationFlag,
                           progress: @escaping @Sendable (Int) -> Void) -> Result<Void, StartableCopyError> {
        guard geteuid() == 0 else { return .failure(.needsHelper) }
        if let reason = refusal(for: request, target: Disks.describe(request.targetMountPoint)) {
            return .failure(.refused(reason))
        }
        do {
            let result = try CommandRunner.run("/usr/sbin/asr", arguments(for: request), cancel: cancel) { line in
                if let value = percent(fromLine: line) { progress(value) }
            }
            if cancel.isCancelled { return .failure(.cancelled) }
            guard result.succeeded else {
                let message = result.error.split(separator: "\n").last.map(String.init) ?? "asr stopped with an error."
                return .failure(.asr(message))
            }
            return .success(())
        } catch {
            return .failure(.asr(String(describing: error)))
        }
    }

    public enum StartableCopyError: Error, Sendable, Equatable {
        case needsHelper, cancelled
        case refused(String)
        case asr(String)

        public var plainReason: String {
            switch self {
            case .needsHelper: "A startable copy needs the Clonewell helper."
            case .cancelled: "Stopped. The target disk was erased and is not startable; run it again or erase it in Disk Utility."
            case .refused(let reason): reason
            case .asr(let message): "macOS couldn't make the copy: \(message)"
            }
        }
    }
}
