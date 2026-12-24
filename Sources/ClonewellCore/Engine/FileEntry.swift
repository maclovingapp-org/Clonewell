import Darwin
import Foundation

/// The kind of a file system object.
public enum EntryType: UInt8, Sendable, Codable {
    case file, directory, symlink, fifo, other
}

/// One directory entry with the `lstat` facts the comparison needs.
public struct FileEntry: Sendable, Hashable {
    public var name: String
    public var type: EntryType
    public var size: Int64
    public var mtimeSec: Int
    public var mtimeNsec: Int
    public var ctimeSec: Int
    public var mode: UInt16
    public var uid: UInt32
    public var gid: UInt32
    public var flags: UInt32
    public var inode: UInt64
    public var device: Int32
    public var linkCount: UInt16
    public var blocks: Int64

    init(name: String, stat st: stat) {
        self.name = name
        switch st.st_mode & S_IFMT {
        case S_IFREG: type = .file
        case S_IFDIR: type = .directory
        case S_IFLNK: type = .symlink
        case S_IFIFO: type = .fifo
        default: type = .other
        }
        size = Int64(st.st_size)
        mtimeSec = st.st_mtimespec.tv_sec
        mtimeNsec = st.st_mtimespec.tv_nsec
        ctimeSec = st.st_ctimespec.tv_sec
        mode = st.st_mode & 0o7777
        uid = st.st_uid
        gid = st.st_gid
        flags = st.st_flags
        inode = st.st_ino
        device = st.st_dev
        linkCount = st.st_nlink
        blocks = Int64(st.st_blocks)
    }

    /// Content may differ: the type, size or modification time changed.
    func contentDiffers(from other: FileEntry) -> Bool {
        if type != other.type { return true }
        switch type {
        case .directory, .fifo, .other:
            return false
        case .file, .symlink:
            return size != other.size || mtimeSec != other.mtimeSec || mtimeNsec != other.mtimeNsec
        }
    }

    /// Permissions, owner or flags differ.
    func metadataDiffers(from other: FileEntry, compareOwnership: Bool) -> Bool {
        if mode != other.mode { return true }
        if (flags & Self.comparableFlags) != (other.flags & Self.comparableFlags) { return true }
        if compareOwnership && (uid != other.uid || gid != other.gid) { return true }
        return false
    }

    /// Flags worth keeping in step. `UF_TRACKED`, `SF_RESTRICTED`, `SF_FIRMLINK` and similar
    /// system-managed flags are left alone.
    static let comparableFlags: UInt32 = UInt32(UF_NODUMP | UF_IMMUTABLE | UF_APPEND | UF_OPAQUE | UF_HIDDEN
        | SF_ARCHIVED | SF_IMMUTABLE | SF_APPEND)

    static let immutableFlags: UInt32 = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)
}

/// Names compare by their bytes, so both trees merge in the same order whatever the normalisation.
@inline(__always)
func nameLess(_ a: String, _ b: String) -> Bool {
    a.utf8.lexicographicallyPrecedes(b.utf8)
}

@inline(__always)
func nameEqual(_ a: String, _ b: String) -> Bool {
    a.utf8.elementsEqual(b.utf8)
}

/// Errors from POSIX calls, with the call's name and errno.
public struct PosixError: Error, Sendable, CustomStringConvertible {
    public let call: String
    public let code: Int32

    public init(_ call: String, _ code: Int32 = errno) {
        self.call = call
        self.code = code
    }

    public var description: String { "\(call): \(String(cString: strerror(code)))" }

    /// A plain sentence for the history.
    public var plainMessage: String {
        switch code {
        case EACCES, EPERM: "Clonewell isn't allowed to read or change this item."
        case ENOSPC: "The destination is full."
        case ENAMETOOLONG: "The path is too long for this disk."
        case ENOENT: "The item disappeared while Clonewell was copying it."
        case EIO: "The disk reported a read or write error."
        case EROFS: "The disk is read-only."
        default: String(cString: strerror(code))
        }
    }
}

enum DirectoryReader {
    /// Opens a directory for reading without following a final symbolic link.
    static func open(_ path: String) throws -> Int32 {
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { throw PosixError("open") }
        return fd
    }

    static func openChild(_ parent: Int32, _ name: String) throws -> Int32 {
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { throw PosixError("openat") }
        return fd
    }

    /// The entries of the directory `fd`, sorted by name bytes. `fd` stays open.
    static func list(_ fd: Int32) throws -> [FileEntry] {
        let dupFD = dup(fd)
        if dupFD < 0 { throw PosixError("dup") }
        guard let dir = fdopendir(dupFD) else {
            let code = errno
            close(dupFD)
            throw PosixError("fdopendir", code)
        }
        defer { closedir(dir) }
        rewinddir(dir)
        var entries: [FileEntry] = []
        while true {
            // readdir returns nil at the end and also when the disk fails. Taking a failure for the end would
            // make the missing items look deleted, and a run would then remove them from the copy.
            errno = 0
            guard let ent = readdir(dir) else {
                if errno != 0 { throw PosixError("readdir") }
                break
            }
            let name = withUnsafeBytes(of: ent.pointee.d_name) { raw -> String in
                let count = Int(ent.pointee.d_namlen)
                return String(decoding: raw.prefix(count), as: UTF8.self)
            }
            if name == "." || name == ".." { continue }
            var st = stat()
            if fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
                if errno == ENOENT { continue } // removed while listing
                throw PosixError("fstatat")
            }
            entries.append(FileEntry(name: name, stat: st))
        }
        entries.sort { nameLess($0.name, $1.name) }
        return entries
    }

    static func entry(atPath path: String) -> FileEntry? {
        var st = Darwin.stat()
        guard lstat(path, &st) == 0 else { return nil }
        return FileEntry(name: (path as NSString).lastPathComponent, stat: st)
    }
}

/// Clone facts for a regular file, from `fgetattrlist` with extended common attributes.
struct CloneInfo {
    var cloneID: UInt64
    var mayShareBlocks: Bool

    static func read(fd: Int32) -> CloneInfo? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_EXT_FLAGS)
        var buffer = [UInt8](repeating: 0, count: 64)
        let result = buffer.withUnsafeMutableBytes { raw in
            fgetattrlist(fd, &list, raw.baseAddress, raw.count, UInt32(FSOPT_ATTR_CMN_EXTENDED))
        }
        guard result == 0 else { return nil }
        return buffer.withUnsafeBytes { raw in
            let length = raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
            guard length >= 20 else { return nil }
            let cloneID = raw.loadUnaligned(fromByteOffset: 4, as: UInt64.self)
            let extFlags = raw.loadUnaligned(fromByteOffset: 12, as: UInt64.self)
            return CloneInfo(cloneID: cloneID, mayShareBlocks: extFlags & UInt64(EF_MAY_SHARE_BLOCKS) != 0)
        }
    }
}

/// Relative paths are built from components joined by "/".
@inline(__always)
func join(_ base: String, _ name: String) -> String {
    base.isEmpty ? name : base + "/" + name
}

/// Sets BSD flags on `name` in `parentFD` without following a symbolic link.
func setFlags(_ parentFD: Int32, _ name: String, _ flags: UInt32) {
    let fd = openat(parentFD, name, O_RDONLY | O_SYMLINK | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { return }
    _ = fchflags(fd, flags)
    close(fd)
}
