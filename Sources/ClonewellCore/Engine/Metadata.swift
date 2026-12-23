import Darwin
import Foundation

/// Copies the metadata Clonewell keeps in step: extended attributes, ACL, permissions, owner,
/// creation and modification dates, and BSD flags. File data is copied by `fcopyfile`.
enum Metadata {
    /// Extended attributes that the file system manages itself and that cannot be set directly.
    static let protectedXattrs: Set<String> = [
        "com.apple.decmpfs", "com.apple.system.Security", "com.apple.rootless",
        "com.apple.system.fp", "com.apple.system.namedfork", "com.apple.system.cprotect",
    ]

    /// Applies everything except the data. `isRoot` controls whether ownership is set.
    /// `copyXattrs` is false for files whose attributes were already copied with their data.
    static func apply(from src: Int32, to dst: Int32, entry: FileEntry, copyXattrs: Bool, isRoot: Bool,
                      preserveOwnership: Bool, includeFlags: Bool = true) throws {
        // An existing item may be locked or read-only: unlock it while its metadata changes.
        var current = stat()
        if fstat(dst, &current) == 0 {
            if current.st_flags & FileEntry.immutableFlags != 0 {
                _ = fchflags(dst, current.st_flags & ~FileEntry.immutableFlags)
            }
            if !isRoot && entry.type != .symlink {
                let owner: mode_t = entry.type == .directory ? 0o700 : 0o600
                if current.st_mode & owner != owner { _ = fchmod(dst, (current.st_mode & 0o7777) | owner) }
            }
        }
        if copyXattrs { try copyXattributes(from: src, to: dst) }
        copyACL(from: src, to: dst)
        if preserveOwnership {
            if fchown(dst, entry.uid, entry.gid) != 0 && isRoot {
                throw PosixError("fchown")
            }
        }
        if entry.type != .symlink {
            if fchmod(dst, mode_t(entry.mode)) != 0 { throw PosixError("fchmod") }
        }
        setTimes(on: dst, entry: entry)
        copyCreationDate(from: src, to: dst)
        if includeFlags { setFlags(on: dst, flags: entry.flags) }
    }

    static func setTimes(on fd: Int32, entry: FileEntry) {
        var times = [
            timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
            timespec(tv_sec: entry.mtimeSec, tv_nsec: entry.mtimeNsec),
        ]
        _ = futimens(fd, &times)
    }

    /// Sets the flags Clonewell keeps in step, leaving system-managed ones as they are. Run last:
    /// an immutable flag would block every later change.
    static func setFlags(on fd: Int32, flags: UInt32) {
        var st = stat()
        guard fstat(fd, &st) == 0 else { return }
        let wanted = (st.st_flags & ~FileEntry.comparableFlags) | (flags & FileEntry.comparableFlags)
        if wanted != st.st_flags { _ = fchflags(fd, wanted) }
    }

    static func copyXattributes(from src: Int32, to dst: Int32) throws {
        let srcNames = listXattrs(src)
        let dstNames = listXattrs(dst)
        for name in dstNames where !srcNames.contains(name) && !protectedXattrs.contains(name) {
            _ = fremovexattr(dst, name, 0)
        }
        for name in srcNames where !protectedXattrs.contains(name) {
            let size = fgetxattr(src, name, nil, 0, 0, 0)
            guard size >= 0 else { continue }
            var buffer = [UInt8](repeating: 0, count: max(size, 1))
            let read = buffer.withUnsafeMutableBytes { fgetxattr(src, name, $0.baseAddress, size, 0, 0) }
            guard read >= 0 else { continue }
            let result = buffer.withUnsafeBytes { fsetxattr(dst, name, $0.baseAddress, read, 0, 0) }
            if result != 0 && errno != EPERM && errno != ENOTSUP {
                throw PosixError("fsetxattr")
            }
        }
    }

    static func listXattrs(_ fd: Int32) -> [String] {
        let size = flistxattr(fd, nil, 0, 0)
        guard size > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: size)
        let read = flistxattr(fd, &buffer, size, 0)
        guard read > 0 else { return [] }
        return buffer[0..<read].split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
    }

    static func copyACL(from src: Int32, to dst: Int32) {
        if let acl = acl_get_fd_np(src, ACL_TYPE_EXTENDED) {
            _ = acl_set_fd_np(dst, acl, ACL_TYPE_EXTENDED)
            acl_free(UnsafeMutableRawPointer(acl))
        } else if let existing = acl_get_fd_np(dst, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(existing))
            if let empty = acl_init(0) {
                _ = acl_set_fd_np(dst, empty, ACL_TYPE_EXTENDED)
                acl_free(UnsafeMutableRawPointer(empty))
            }
        }
    }

    /// The creation date ("Created" in Finder), which `futimens` cannot set.
    static func copyCreationDate(from src: Int32, to dst: Int32) {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var buffer = [UInt8](repeating: 0, count: 32)
        let got = buffer.withUnsafeMutableBytes { fgetattrlist(src, &list, $0.baseAddress, $0.count, 0) }
        guard got == 0 else { return }
        var crtime = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: timespec.self) }
        _ = withUnsafeMutableBytes(of: &crtime) { fsetattrlist(dst, &list, $0.baseAddress, MemoryLayout<timespec>.size, 0) }
    }

    /// Opens an item for metadata work without following a symbolic link.
    static func openForMetadata(parent: Int32, name: String, type: EntryType, writable: Bool) -> Int32 {
        var flags = O_CLOEXEC | O_NOFOLLOW
        switch type {
        case .directory: flags |= O_RDONLY | O_DIRECTORY
        case .symlink: flags |= O_SYMLINK | O_RDONLY
        case .fifo: flags |= O_RDONLY | O_NONBLOCK
        default: flags |= writable ? O_RDWR : O_RDONLY
        }
        if type == .symlink { flags &= ~O_NOFOLLOW }
        return openat(parent, name, flags)
    }
}
