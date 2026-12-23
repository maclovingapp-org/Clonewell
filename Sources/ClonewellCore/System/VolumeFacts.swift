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

    public var isAPFS: Bool { fileSystem == "apfs" }
    public var isHFS: Bool { fileSystem == "hfs" }
    /// Formats that cannot hold a Mac's permissions, owners, links and extended attributes.
    public var isForeignFormat: Bool { ["msdos", "exfat", "ntfs", "fusefs", "lifs"].contains(fileSystem) }

    public static func freeBytes(_ path: String) -> Int64 {
        VolumeFacts.of(path)?.availableBytes ?? 0
    }
}
