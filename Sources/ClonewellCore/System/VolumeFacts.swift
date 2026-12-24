import Darwin
import Foundation

/// File-system facts about the volume holding a path, from `statfs`.
public struct VolumeFacts: Sendable, Hashable, Codable {
    public var mountPoint: String
    public var fileSystem: String
    public var deviceNode: String
    public var totalBytes: Int64
    public var availableBytes: Int64
    public var isReadOnly: Bool
    public var ignoresOwnership: Bool
    public var isLocal: Bool

    public static func of(_ path: String) -> VolumeFacts? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        func string<T>(_ tuple: T) -> String {
            withUnsafeBytes(of: tuple) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
        let flags = UInt64(fs.f_flags)
        return VolumeFacts(
            mountPoint: string(fs.f_mntonname),
            fileSystem: string(fs.f_fstypename),
            deviceNode: string(fs.f_mntfromname),
            totalBytes: Int64(fs.f_blocks) * Int64(fs.f_bsize),
            availableBytes: Int64(fs.f_bavail) * Int64(fs.f_bsize),
            isReadOnly: flags & UInt64(MNT_RDONLY) != 0,
            ignoresOwnership: flags & UInt64(MNT_IGNORE_OWNERSHIP) != 0,
            isLocal: flags & UInt64(MNT_LOCAL) != 0
        )
    }

    /// The UUID of the volume holding `path`, read afresh.
    public static func uuid(of path: String) -> String? {
        guard let mountPoint = of(path)?.mountPoint else { return nil }
        return try? URL(fileURLWithPath: mountPoint).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    /// The one true path of an existing item: links followed, capitals as stored, and firmlinks spelled out
    /// ("/Users/me" is really "/System/Volumes/Data/Users/me").
    public static func realPath(_ path: String) -> String? {
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH_NOFIRMLINK, &buffer) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// `path` relative to `root`: "" for the root itself, nil when it is somewhere else.
    public static func relative(_ path: String, to root: String) -> String? {
        if path == root { return "" }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
    }

    /// True when names that differ only by case are the same name on the volume holding `path`.
    static func ignoresCase(_ path: String) -> Bool { pathconf(path, _PC_CASE_SENSITIVE) == 0 }

    public var isAPFS: Bool { fileSystem == "apfs" }
    public var isHFS: Bool { fileSystem == "hfs" }
    /// Formats that cannot hold a Mac's permissions, owners, links and extended attributes.
    public var isForeignFormat: Bool { ["msdos", "exfat", "ntfs", "fusefs", "lifs"].contains(fileSystem) }

    public static func freeBytes(_ path: String) -> Int64 {
        VolumeFacts.of(path)?.availableBytes ?? 0
    }
}
