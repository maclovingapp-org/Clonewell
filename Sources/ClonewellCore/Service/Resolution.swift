import Foundation

/// A task's endpoints turned into paths for one operation, with the clean-up to run afterwards.
struct ResolvedEndpoints: @unchecked Sendable {
    var sourceRoot: String
    var sourceIsVolume: Bool
    var sourceVolume: VolumeDescription?
    var destinationRoot: String
    var destinationVolume: VolumeDescription?
    var frozen: FrozenSource?
    var frozenNote: String?
    var attachedImage: String?
    /// The snapshot's path for `sourceRoot`.
    var frozenRoot: String?
    /// Paths left out of the copy because they are the copy: a disk image kept inside its own source.
    var selfExclusions: [String] = []

    func cleanUp() {
        if let frozen { SnapshotProvider.release(frozen) }
        if let attachedImage { DiskImage.detach(attachedImage) }
    }

    /// The root to read from: the snapshot when there is one.
    var readRoot: String { frozenRoot ?? sourceRoot }
}

enum EndpointResolver {
    enum Failure: Error, Sendable {
        case sourceMissing(String)
        case destinationMissing(String)
        case destinationAmbiguous(String)

        var plainReason: String {
            switch self {
            case .sourceMissing(let name): "\(name) isn't available."
            case .destinationMissing(let name): "\(name) isn't connected."
            case .destinationAmbiguous(let name):
                "Two connected disks identify themselves as \(name). Disconnect the one you don't want to copy to."
            }
        }
    }

    static func source(_ endpoint: Endpoint) -> Result<(root: String, isVolume: Bool, volume: VolumeDescription?), Failure> {
        switch endpoint.kind {
        case .volume:
            if let uuid = endpoint.volumeUUID, let volume = Disks.volume(uuid: uuid) {
                return .success((volume.mountPoint, true, volume))
            }
            if endpoint.path == Disks.startupDataPath || FileManager.default.fileExists(atPath: endpoint.path),
               let volume = Disks.describe(endpoint.path), volume.mountPoint == endpoint.path,
               endpoint.volumeUUID == nil || volume.uuid == endpoint.volumeUUID {
                return .success((volume.mountPoint, true, volume))
            }
            return .failure(.sourceMissing(endpoint.displayName))
        case .folder, .diskImage:
            guard FileManager.default.fileExists(atPath: endpoint.path) else { return .failure(.sourceMissing(endpoint.displayName)) }
            let volume = Disks.describe(endpoint.path)
            // Another disk (or an empty leftover mount folder) at that path is not the source.
            if let uuid = endpoint.volumeUUID, volume?.uuid != uuid { return .failure(.sourceMissing(endpoint.displayName)) }
            return .success((endpoint.path, volume?.mountPoint == endpoint.path, volume))
        }
    }

    /// With `attach`, a disk image destination is attached when it isn't already.
    static func destination(_ endpoint: Endpoint, attach: Bool) -> Result<(root: String, volume: VolumeDescription?, attached: String?), Failure> {
        switch endpoint.kind {
        case .volume:
            if let uuid = endpoint.volumeUUID {
                let matches = Disks.volumes(uuid: uuid)
                if matches.count > 1 { return .failure(.destinationAmbiguous(endpoint.displayName)) }
                if let volume = matches.first { return .success((volume.mountPoint, volume, nil)) }
            }
            if endpoint.volumeUUID == nil, let volume = Disks.describe(endpoint.path), volume.mountPoint == endpoint.path {
                return .success((volume.mountPoint, volume, nil))
            }
            return .failure(.destinationMissing(endpoint.displayName))
        case .folder:
            let parent = (endpoint.path as NSString).deletingLastPathComponent
            guard FileManager.default.fileExists(atPath: endpoint.path) || FileManager.default.fileExists(atPath: parent) else {
                return .failure(.destinationMissing(endpoint.displayName))
            }
            if let uuid = endpoint.volumeUUID, Disks.describe(parent)?.uuid != uuid {
                return .failure(.destinationMissing(endpoint.displayName))
            }
            if attach, !FileManager.default.fileExists(atPath: endpoint.path) {
                try? FileManager.default.createDirectory(atPath: endpoint.path, withIntermediateDirectories: false)
            }
            return .success((endpoint.path, Disks.describe(endpoint.path), nil))
        case .diskImage:
            guard FileManager.default.fileExists(atPath: endpoint.path) else { return .failure(.destinationMissing(endpoint.displayName)) }
            let resolved = (endpoint.path as NSString).resolvingSymlinksInPath
            if let mounted = DiskImage.attachedImages().first(where: {
                ($0.image as NSString).resolvingSymlinksInPath == resolved
            }) {
                return .success((mounted.mountPoint, Disks.describe(mounted.mountPoint), nil))
            }
            guard attach else { return .success((endpoint.path, nil, nil)) }
            guard let mount = try? DiskImage.attach(endpoint.path) else { return .failure(.destinationMissing(endpoint.displayName)) }
            return .success((mount, Disks.describe(mount), mount))
        }
    }

    /// True when the destination could be used now (without attaching anything).
    static func destinationAvailable(_ endpoint: Endpoint) -> Bool {
        switch endpoint.kind {
        case .volume:
            if let uuid = endpoint.volumeUUID { return Disks.volume(uuid: uuid) != nil }
            return Disks.describe(endpoint.path)?.mountPoint == endpoint.path
        case .folder:
            return FileManager.default.fileExists(atPath: (endpoint.path as NSString).deletingLastPathComponent)
        case .diskImage:
            return FileManager.default.fileExists(atPath: endpoint.path)
        }
    }

    /// Resolves both sides for a run, freezing the source when it can.
    static func forRun(_ task: BackupTask, runID: UUID, freeze: Bool) -> Result<ResolvedEndpoints, Failure> {
        let destination: (root: String, volume: VolumeDescription?, attached: String?)
        switch self.destination(task.destination, attach: true) {
        case .failure(let failure): return .failure(failure)
        case .success(let value): destination = value
        }
        let source: (root: String, isVolume: Bool, volume: VolumeDescription?)
        switch self.source(task.source) {
        case .failure(let failure):
            if let attached = destination.attached { DiskImage.detach(attached) }
            return .failure(failure)
        case .success(let value): source = value
        }
        var resolved = ResolvedEndpoints(sourceRoot: source.root, sourceIsVolume: source.isVolume, sourceVolume: source.volume,
                                         destinationRoot: destination.root, destinationVolume: destination.volume,
                                         attachedImage: destination.attached)
        if task.destination.kind == .diskImage, let image = VolumeFacts.realPath(task.destination.path),
           let root = VolumeFacts.realPath(source.root), let inside = VolumeFacts.relative(image, to: root), !inside.isEmpty {
            resolved.selfExclusions = [inside]
        }
        if freeze, task.options.useSnapshot, let volumeMount = source.volume?.mountPoint {
            switch SnapshotProvider.freeze(volumeMountPoint: volumeMount, runID: runID) {
            case .success(let frozen):
                if let root = frozen.map(source.root), DirectoryReader.entry(atPath: root)?.type == .directory {
                    resolved.frozen = frozen
                    resolved.frozenRoot = root
                } else {
                    SnapshotProvider.release(frozen)
                    resolved.frozenNote = SnapshotProvider.SnapshotFailure.sourceNotInSnapshot.plainReason
                }
            case .failure(let failure): resolved.frozenNote = failure.plainReason
            }
        } else if !task.options.useSnapshot {
            resolved.frozenNote = "Copied from the live disk: freezing is turned off for this task."
        }
        return .success(resolved)
    }
}
