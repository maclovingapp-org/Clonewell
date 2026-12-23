import Darwin
import Foundation

/// Generated test data with every awkward kind of file a Mac disk holds. Used by the tests, the
/// command-line tool and the app's Debug fixture mode. It only ever writes inside `root`.
public enum AwkwardFixture {
    /// What `populate` made, so tests can check special cases.
    public struct Manifest: Sendable {
        public var hardLinks: [String] = []
        public var clones: [String] = []
        public var sparse: String = ""
        public var compressed: String?
        public var immutable: String = ""
        public var acl: String = ""
        public var resourceFork: String = ""
        public var excludedByMark: String = ""
        public var deep: String = ""
        public var unreadable: String = ""
        public var fifo: String = ""
        public var readOnlyFolder: String = ""
    }

    @discardableResult
    public static func populate(root: String, seed: UInt64 = 42, includeUnreadable: Bool = true) throws -> Manifest {
        var manifest = Manifest()
        let fm = FileManager.default
        func path(_ relative: String) -> String { (root as NSString).appendingPathComponent(relative) }
        func write(_ relative: String, _ data: Data) throws {
            try fm.createDirectory(atPath: (path(relative) as NSString).deletingLastPathComponent,
                                   withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: path(relative)))
        }
        var generator = SeededGenerator(seed: seed)
        func random(_ count: Int) -> Data {
            var data = Data(count: count)
            data.withUnsafeMutableBytes { raw in
                for i in 0..<count { raw[i] = UInt8.random(in: 0...255, using: &generator) }
            }
            return data
        }

        // Plain files of several sizes, and an empty one.
        try write("Documents/Notes.txt", Data("Clonewell fixture notes.\n".utf8))
        try write("Documents/Empty", Data())
        try write("Documents/Report 2026.pdf", random(300_000))
        try write("Media/Large.bin", random(8 << 20))
        for i in 0..<40 { try write("Media/Small/item-\(i).dat", random(1_000 + i * 97)) }

        // Names: accents (stored as typed), emoji, CJK, a newline, a leading dash, a 255-byte name.
        try write("Names/Résumé ✓ 日本語.txt", Data("unicode".utf8))
        try write("Names/📦 Box of things", Data("emoji".utf8))
        try write("Names/line\nbreak", Data("newline".utf8))
        try write("Names/-starts-with-dash", Data("dash".utf8))
        try write("Names/" + String(repeating: "n", count: 250) + ".txt", Data("long name".utf8))

        // A path longer than PATH_MAX (1024 bytes).
        var deep = "Deep"
        while deep.utf8.count < 1_150 { deep += "/" + String(repeating: "d", count: 60) }
        try createDeep(root: root, relative: deep, fileName: "bottom.txt", contents: Data("deep".utf8))
        manifest.deep = deep + "/bottom.txt"

        // Extended attributes, a Finder colour label and a resource fork.
        try write("Attributes/tagged.txt", Data("xattr".utf8))
        try setXattr(path("Attributes/tagged.txt"), "com.macloving.test", Data("value-1".utf8))
        var finderInfo = Data(count: 32)
        finderInfo[9] = 0x0C // label colour bits
        try setXattr(path("Attributes/tagged.txt"), "com.apple.FinderInfo", finderInfo)
        try write("Attributes/forked", Data("data fork".utf8))
        try setXattr(path("Attributes/forked"), "com.apple.ResourceFork", random(70_000))
        manifest.resourceFork = "Attributes/forked"

        // An access control list.
        try write("Security/acl.txt", Data("acl".utf8))
        let aclText = "!#acl 1\nuser:FFFFEEEE-DDDD-CCCC-BBBB-AAAAFFFFFFFF:everyone:FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF:deny:delete\n"
        if let acl = acl_from_text(aclText) {
            acl_set_file(path("Security/acl.txt"), ACL_TYPE_EXTENDED, acl)
            acl_free(UnsafeMutableRawPointer(acl))
        }
        manifest.acl = "Security/acl.txt"

        // Permissions and flags.
        try write("Security/owner-read-only", Data("0400".utf8))
        chmod(path("Security/owner-read-only"), 0o400)
        try write("Security/hidden", Data("hidden".utf8))
        chflags(path("Security/hidden"), UInt32(UF_HIDDEN))
        try write("Security/locked", Data("immutable".utf8))
        chflags(path("Security/locked"), UInt32(UF_IMMUTABLE))
        manifest.immutable = "Security/locked"
        try write("Security/Read-only folder/inside.txt", Data("inside".utf8))
        chmod(path("Security/Read-only folder"), 0o555)
        manifest.readOnlyFolder = "Security/Read-only folder"
        if includeUnreadable {
            try write("Security/no-access", Data("000".utf8))
            chmod(path("Security/no-access"), 0o000)
            manifest.unreadable = "Security/no-access"
        }

        // Dates: the far past, the far future, and nanoseconds.
        try write("Dates/1970.txt", Data("epoch".utf8))
        setTimes(path("Dates/1970.txt"), seconds: 1, nanoseconds: 0)
        try write("Dates/2100.txt", Data("future".utf8))
        setTimes(path("Dates/2100.txt"), seconds: 4_102_444_800, nanoseconds: 0)
        try write("Dates/precise.txt", Data("ns".utf8))
        setTimes(path("Dates/precise.txt"), seconds: 1_700_000_000, nanoseconds: 123_456_789)

        // Hard links.
        try write("Links/original", random(50_000))
        link(path("Links/original"), path("Links/hard-1"))
        link(path("Links/original"), path("Links/hard-2"))
        manifest.hardLinks = ["Links/original", "Links/hard-1", "Links/hard-2"]

        // Symbolic links: relative, absolute, dangling, to a folder.
        symlink("original", path("Links/relative-link"))
        symlink("/System/Library", path("Links/absolute-link"))
        symlink("does-not-exist", path("Links/dangling-link"))
        symlink("../Documents", path("Links/folder-link"))

        // Clones (APFS copy-on-write copies).
        try write("Clones/source.bin", random(2 << 20))
        clonefile(path("Clones/source.bin"), path("Clones/clone-a.bin"), 0)
        clonefile(path("Clones/source.bin"), path("Clones/clone-b.bin"), 0)
        manifest.clones = ["Clones/source.bin", "Clones/clone-a.bin", "Clones/clone-b.bin"]

        // A sparse file: 256 MB long with 8 KB of data.
        let sparsePath = path("Sparse/disk.img")
        try fm.createDirectory(atPath: (sparsePath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let fd = open(sparsePath, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        if fd >= 0 {
            let chunk = [UInt8](repeating: 0xAB, count: 4_096)
            _ = chunk.withUnsafeBytes { pwrite(fd, $0.baseAddress, 4_096, 0) }
            _ = chunk.withUnsafeBytes { pwrite(fd, $0.baseAddress, 4_096, (256 << 20) - 4_096) }
            close(fd)
        }
        manifest.sparse = "Sparse/disk.img"

        // A transparently compressed file, when ditto can make one.
        try write("Compressed/plain.txt", Data(String(repeating: "compress me ", count: 20_000).utf8))
        let compressed = path("Compressed/compressed.txt")
        if let result = try? CommandRunner.run("/usr/bin/ditto", ["--hfsCompression", path("Compressed/plain.txt"), compressed]),
           result.succeeded {
            manifest.compressed = "Compressed/compressed.txt"
        }

        // A named pipe.
        try fm.createDirectory(atPath: path("Special"), withIntermediateDirectories: true)
        mkfifo(path("Special/pipe"), 0o644)
        manifest.fifo = "Special/pipe"

        // Empty folders, and a folder marked "exclude from backups".
        try fm.createDirectory(atPath: path("Empty Folder/Nested Empty"), withIntermediateDirectories: true)
        try write("Excluded by mark/cache.dat", random(10_000))
        try setXattr(path("Excluded by mark"), "com.apple.metadata:com_apple_backup_excludeItem",
                     Data("com.apple.backupd".utf8))
        manifest.excludedByMark = "Excluded by mark"

        // Volume bookkeeping that never belongs in a copy.
        try write(".fseventsd/0000000000000001", Data("events".utf8))
        return manifest
    }

    /// Creates a folder chain longer than PATH_MAX by walking down with relative calls.
    static func createDeep(root: String, relative: String, fileName: String, contents: Data) throws {
        var fd = open(root, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw PosixError("open") }
        for component in relative.split(separator: "/") {
            let name = String(component)
            mkdirat(fd, name, 0o755)
            let next = openat(fd, name, O_RDONLY | O_DIRECTORY)
            close(fd)
            guard next >= 0 else { throw PosixError("openat") }
            fd = next
        }
        let file = openat(fd, fileName, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        close(fd)
        guard file >= 0 else { throw PosixError("openat") }
        _ = contents.withUnsafeBytes { write(file, $0.baseAddress, contents.count) }
        close(file)
    }

    static func setXattr(_ path: String, _ name: String, _ value: Data) throws {
        let result = value.withUnsafeBytes { setxattr(path, name, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
        if result != 0 { throw PosixError("setxattr") }
    }

    static func setTimes(_ path: String, seconds: Int, nanoseconds: Int) {
        var times = [timespec(tv_sec: seconds, tv_nsec: nanoseconds), timespec(tv_sec: seconds, tv_nsec: nanoseconds)]
        utimensat(AT_FDCWD, path, &times, AT_SYMLINK_NOFOLLOW)
    }

    /// Restores permissions the fixture took away, so the folder can be deleted.
    public static func unlock(root: String) {
        SafetyArchive.clearFlags(root)
        if let enumerator = FileManager.default.enumerator(atPath: root) {
            while let relative = enumerator.nextObject() as? String {
                let full = (root as NSString).appendingPathComponent(relative)
                var st = stat()
                if lstat(full, &st) == 0 && st.st_mode & S_IFMT == S_IFREG { chmod(full, 0o644) }
            }
        }
    }
}

/// A small deterministic generator for repeatable fixtures.
public struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    public init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    public mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
