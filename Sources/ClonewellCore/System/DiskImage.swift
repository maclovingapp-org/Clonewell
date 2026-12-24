import Foundation
import Synchronization

/// Disk image destinations (and the test fixtures): created, attached and detached with `hdiutil`.
public enum DiskImage {
    public enum ImageError: Error, Sendable, CustomStringConvertible {
        case hdiutil(String)
        public var description: String {
            switch self { case .hdiutil(let message): message }
        }
    }

    /// Where images without a mount point of their own appear; nil is macOS's /Volumes. The tests set it, so
    /// they never mount anything outside their temporary folder.
    static let mountFolder = Mutex<String?>(nil)

    /// Creates an APFS sparse bundle (grows as it fills, up to `size` bytes).
    public static func create(at path: String, size: Int64, volumeName: String, fileSystem: String = "APFS",
                              type: String = "SPARSEBUNDLE") throws {
        let megabytes = max(size / (1 << 20), 64)
        let result = try CommandRunner.run("/usr/bin/hdiutil", [
            "create", "-size", "\(megabytes)m", "-fs", fileSystem, "-volname", volumeName,
            "-type", type, "-quiet", path,
        ])
        guard result.succeeded else { throw ImageError.hdiutil(result.error.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Attaches an image without showing it in the Finder, with owners honoured, and returns its
    /// mount point. With `mountPoint`, mounts it there.
    public static func attach(_ path: String, mountPoint: String? = nil, readOnly: Bool = false) throws -> String {
        var args = ["attach", "-nobrowse", "-owners", "on", "-noautoopen", "-plist"]
        if readOnly { args.append("-readonly") }
        if mountPoint == nil, let folder = mountFolder.withLock({ $0 }) { args += ["-mountroot", folder] }
        if let mountPoint {
            try FileManager.default.createDirectory(atPath: mountPoint, withIntermediateDirectories: true)
            args += ["-mountpoint", mountPoint]
        }
        args.append(path)
        let result = try CommandRunner.run("/usr/bin/hdiutil", args)
        guard result.succeeded,
              let plist = try? PropertyListSerialization.propertyList(from: Data(result.output.utf8), format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mount = entities.compactMap({ $0["mount-point"] as? String }).first
        else {
            throw ImageError.hdiutil(result.error.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return mount
    }

    /// Detaches the image mounted at `mountPoint`. Tries again with force after a short wait.
    public static func detach(_ mountPoint: String) {
        for attempt in 0..<3 {
            var args = ["detach", mountPoint, "-quiet"]
            if attempt == 2 { args.append("-force") }
            if let result = try? CommandRunner.run("/usr/bin/hdiutil", args), result.succeeded { return }
            usleep(500_000)
        }
    }

    /// The image file currently attached at `mountPoint`, if `hdiutil info` knows one.
    public static func attachedImages() -> [(image: String, mountPoint: String)] {
        guard let result = try? CommandRunner.run("/usr/bin/hdiutil", ["info", "-plist"]), result.succeeded,
              let plist = try? PropertyListSerialization.propertyList(from: Data(result.output.utf8), format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return [] }
        var found: [(String, String)] = []
        for image in images {
            guard let path = image["image-path"] as? String,
                  let entities = image["system-entities"] as? [[String: Any]] else { continue }
            for entity in entities {
                if let mount = entity["mount-point"] as? String { found.append((path, mount)) }
            }
        }
        return found
    }
}
