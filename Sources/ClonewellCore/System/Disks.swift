import DiskArbitration
import Foundation

/// A mounted volume as the interface shows it: name, size, connection.
public struct VolumeDescription: Codable, Sendable, Hashable, Identifiable {
    public var mountPoint: String
    public var name: String
    public var uuid: String?
    public var fileSystem: String
    public var totalBytes: Int64
    public var availableBytes: Int64
    /// "USB", "Thunderbolt", "Disk image", "Internal"...
    public var connection: String
    public var isInternal: Bool
    public var isEncrypted: Bool
    public var isReadOnly: Bool
    public var isRemovable: Bool
    /// The BSD name ("disk5s1").
    public var device: String
    /// True for the Mac's startup Data volume.
    public var isStartupData: Bool

    public var id: String { uuid ?? mountPoint }

    public init(mountPoint: String, name: String, uuid: String?, fileSystem: String, totalBytes: Int64, availableBytes: Int64,
                connection: String, isInternal: Bool, isEncrypted: Bool, isReadOnly: Bool, isRemovable: Bool, device: String,
                isStartupData: Bool) {
        self.mountPoint = mountPoint
        self.name = name
        self.uuid = uuid
        self.fileSystem = fileSystem
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.connection = connection
        self.isInternal = isInternal
        self.isEncrypted = isEncrypted
        self.isReadOnly = isReadOnly
        self.isRemovable = isRemovable
        self.device = device
        self.isStartupData = isStartupData
    }

    /// "Archive Disk, 1 TB, USB"
    public var plainDescription: String {
        "\(name), \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)), \(connection)"
    }
}

public enum Disks {
    public static let startupDataPath = "/System/Volumes/Data"

    /// Every mounted local volume worth offering, the startup Data volume first.
    public static func volumes() -> [VolumeDescription] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeUUIDStringKey, .volumeIsBrowsableKey, .volumeIsLocalKey]
        var result: [VolumeDescription] = []
        if let data = describe(startupDataPath) { result.append(data) }
        for url in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: []) ?? [] {
            let path = url.path
            if path == "/" || path.hasPrefix("/System/Volumes") || path.hasPrefix("/Library/Developer") { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsLocal == true else { continue }
            if values.volumeIsBrowsable == false && !path.hasPrefix("/Volumes/") { continue }
            // System helper volumes are never a source or a destination.
            if ["Recovery", "Preboot", "VM", "Update", "xarts", "iSCPreboot", "Hardware"].contains(values.volumeName ?? "") { continue }
            if let description = describe(path), !description.isSimulatorRuntime { result.append(description) }
        }
        return result
    }

    /// Facts about the volume mounted at (or holding) `path`.
    public static func describe(_ path: String) -> VolumeDescription? {
        guard let facts = VolumeFacts.of(path) else { return nil }
        let url = URL(fileURLWithPath: facts.mountPoint)
        let values = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeUUIDStringKey, .volumeIsEncryptedKey,
                                                       .volumeIsInternalKey, .volumeIsRemovableKey])
        var connection = "Internal"
        var isInternal = values?.volumeIsInternal ?? false
        var isRemovable = values?.volumeIsRemovable ?? false
        if let session = DASessionCreate(kCFAllocatorDefault),
           let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
           let info = DADiskCopyDescription(disk) as? [String: Any] {
            let proto = info[kDADiskDescriptionDeviceProtocolKey as String] as? String
            let model = info[kDADiskDescriptionDeviceModelKey as String] as? String
            isInternal = info[kDADiskDescriptionDeviceInternalKey as String] as? Bool ?? isInternal
            isRemovable = info[kDADiskDescriptionMediaRemovableKey as String] as? Bool ?? isRemovable
            connection = connectionName(protocol: proto, model: model, isInternal: isInternal)
        }
        var name = values?.volumeName ?? (facts.mountPoint as NSString).lastPathComponent
        let isStartupData = facts.mountPoint == startupDataPath
        if isStartupData { name = "This Mac (\(Host.current().localizedName ?? "Macintosh HD"))" }
        return VolumeDescription(
            mountPoint: facts.mountPoint,
            name: name,
            uuid: values?.volumeUUIDString,
            fileSystem: facts.fileSystem,
            totalBytes: facts.totalBytes,
            availableBytes: facts.availableBytes,
            connection: connection,
            isInternal: isInternal,
            isEncrypted: values?.volumeIsEncrypted ?? false,
            isReadOnly: facts.isReadOnly,
            isRemovable: isRemovable,
            device: (facts.deviceNode as NSString).lastPathComponent,
            isStartupData: isStartupData
        )
    }

    static func connectionName(protocol proto: String?, model: String?, isInternal internalFlag: Bool) -> String {
        if model?.contains("Disk Image") == true || proto == "Virtual Interface" { return "Disk image" }
        switch proto {
        case "USB": return "USB"
        case "Thunderbolt": return "Thunderbolt"
        case "PCI-Express", "PCI", "Apple Fabric": return internalFlag ? "Internal" : "PCIe"
        case "SATA": return internalFlag ? "Internal" : "SATA"
        case "Secure Digital": return "SD card"
        case .some(let other) where !other.isEmpty: return internalFlag ? "Internal" : other
        default: return internalFlag ? "Internal" : "External"
        }
    }

    /// The mounted volume with this UUID, if it is connected.
    public static func volume(uuid: String) -> VolumeDescription? {
        volumes().first { $0.uuid == uuid }
    }

    /// Every connected, writable volume with this UUID. A block-level clone of a disk has the same one, and
    /// then nothing here can tell which of the two was meant. Mounted snapshots are read-only and don't count.
    static func volumes(uuid: String) -> [VolumeDescription] {
        let matches = volumes().filter { $0.uuid == uuid }
        let writable = matches.filter { !$0.isReadOnly }
        return writable.isEmpty ? Array(matches.prefix(1)) : writable
    }

    /// "disk5" for "disk5s1s1".
    static func wholeDisk(_ device: String) -> String? {
        device.range(of: #"^disk[0-9]+"#, options: .regularExpression).map { String(device[$0]) }
    }

    /// Signs that a destination already holds another backup.
    public enum ForeignBackup: String, Codable, Sendable {
        case timeMachine
        case otherApp
        case otherClonewellTask
    }

    public static func foreignBackup(at root: String, taskID: UUID?) -> ForeignBackup? {
        let fm = FileManager.default
        func exists(_ name: String) -> Bool { fm.fileExists(atPath: (root as NSString).appendingPathComponent(name)) }
        if exists("Backups.backupdb") || exists(".com.apple.TimeMachine.supported") || exists(".timemachine")
            || ((try? fm.contentsOfDirectory(atPath: root)) ?? []).contains(where: { $0.hasSuffix(".previous") || $0.hasSuffix(".inprogress") }) {
            return .timeMachine
        }
        let otherMarkers = [".com.bombich.ccc", "_CCC SafetyNet", ".SuperDuper", "SuperDuper! Safety", ".backupmarker"]
        if otherMarkers.contains(where: exists) { return .otherApp }
        if let state = try? DestinationState.load(destinationRoot: root), let other = state.taskID, other != taskID {
            return .otherClonewellTask
        }
        return nil
    }
}

private extension VolumeDescription {
    var isSimulatorRuntime: Bool { name.contains("Simulator") || mountPoint.hasPrefix("/Library/Developer/CoreSimulator") }
}
