import Foundation
import os

/// A frozen, read-only view of a source volume: a local snapshot made with `tmutil localsnapshot`
/// and mounted with `mount_apfs -s`. Needs root, so only the helper can make one.
public struct FrozenSource: Sendable {
    public var mountPoint: String
    public var snapshotName: String
    public var snapshotDate: String
    public var volumeMountPoint: String

    /// Maps a path on the live volume to the same path in the snapshot, or nil when it isn't on that volume.
    /// The path is resolved first: "/Users/me" doesn't look like it is on "/System/Volumes/Data", but is.
    public func map(_ livePath: String) -> String? {
        guard let relative = VolumeFacts.relative(livePath, to: volumeMountPoint)
            ?? VolumeFacts.realPath(livePath).flatMap({ VolumeFacts.relative($0, to: volumeMountPoint) }) else { return nil }
        return relative.isEmpty ? mountPoint : (mountPoint as NSString).appendingPathComponent(relative)
    }
}

public enum SnapshotProvider {
    private static let log = Logger(subsystem: ClonewellIdentity.logSubsystem, category: "snapshot")
    static let mountRoot = "/private/var/run/com.macloving.clonewell"

    /// Freezes the volume mounted at `volumeMountPoint`, or explains in plain words why it can't.
    public static func freeze(volumeMountPoint: String, runID: UUID) -> Result<FrozenSource, SnapshotFailure> {
        guard geteuid() == 0 else { return .failure(.needsHelper) }
        guard let facts = VolumeFacts.of(volumeMountPoint), facts.isAPFS else { return .failure(.notAPFS) }
        guard let created = try? CommandRunner.run("/usr/bin/tmutil", ["localsnapshot"]), created.succeeded,
              let date = created.output.split(whereSeparator: \.isWhitespace).last.map(String.init),
              date.count >= 17 else {
            return .failure(.couldNotCreate)
        }
        let listed = (try? CommandRunner.run("/usr/bin/tmutil", ["listlocalsnapshots", volumeMountPoint]))?.output ?? ""
        guard let name = listed.split(separator: "\n").map(String.init).first(where: { $0.contains(date) }) else {
            // Time Machine only snapshots the volumes it backs up.
            return .failure(.volumeNotCovered)
        }
        let mountPoint = mountRoot + "/" + runID.uuidString
        do {
            try FileManager.default.createDirectory(atPath: mountPoint, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return .failure(.couldNotMount) }
        let mounted = try? CommandRunner.run("/sbin/mount_apfs", ["-s", name, "-o", "rdonly,nobrowse", facts.deviceNode, mountPoint])
        guard mounted?.succeeded == true else {
            try? FileManager.default.removeItem(atPath: mountPoint)
            _ = try? CommandRunner.run("/usr/bin/tmutil", ["deletelocalsnapshots", date])
            return .failure(.couldNotMount)
        }
        log.info("Froze a source volume for a run")
        return .success(FrozenSource(mountPoint: mountPoint, snapshotName: name, snapshotDate: date,
                                     volumeMountPoint: facts.mountPoint))
    }

    /// Unmounts the snapshot and deletes it.
    public static func release(_ frozen: FrozenSource) {
        if (try? CommandRunner.run("/sbin/umount", [frozen.mountPoint]))?.succeeded != true {
            _ = try? CommandRunner.run("/sbin/umount", ["-f", frozen.mountPoint])
        }
        try? FileManager.default.removeItem(atPath: frozen.mountPoint)
        _ = try? CommandRunner.run("/usr/bin/tmutil", ["deletelocalsnapshots", frozen.snapshotDate])
    }

    /// Snapshots left mounted by a helper that stopped.
    public static func cleanUpLeftovers() {
        guard geteuid() == 0, let names = try? FileManager.default.contentsOfDirectory(atPath: mountRoot) else { return }
        for name in names {
            let path = mountRoot + "/" + name
            _ = try? CommandRunner.run("/sbin/umount", ["-f", path])
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    public enum SnapshotFailure: Error, Sendable {
        case needsHelper, notAPFS, couldNotCreate, volumeNotCovered, couldNotMount, sourceNotInSnapshot

        public var plainReason: String {
            switch self {
            case .needsHelper: "Copied from the live disk. Install the helper so Clonewell can copy from a frozen snapshot."
            case .notAPFS: "Copied from the live disk: only APFS volumes can be frozen."
            case .couldNotCreate: "Copied from the live disk: macOS didn't make a snapshot."
            case .volumeNotCovered: "Copied from the live disk: macOS snapshots only the volumes Time Machine includes."
            case .couldNotMount: "Copied from the live disk: the snapshot couldn't be opened."
            case .sourceNotInSnapshot: "Copied from the live disk: the snapshot doesn't hold this folder."
            }
        }
    }
}
