import Darwin
import Foundation

/// The dated archive at `<destination>/.Clonewell/Archive/<yyyy-MM-dd HH.mm.ss>/<relative path>`.
/// Files a run replaces or removes on the destination are moved there instead of being deleted.
public struct SafetyArchive: Sendable {
    public let destinationRoot: String

    public init(destinationRoot: String) {
        self.destinationRoot = destinationRoot
    }

    public var clonewellFolder: String { (destinationRoot as NSString).appendingPathComponent(ClonewellIdentity.destinationFolderName) }
    public var archiveFolder: String { (clonewellFolder as NSString).appendingPathComponent("Archive") }

    /// True while the `.Clonewell` folder is on the device it was on when the run started.
    func isOnDevice(_ device: Int32) -> Bool {
        var st = stat()
        return lstat(clonewellFolder, &st) == 0 && st.st_dev == device
    }

    public static func folderName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: date)
    }

    public static func date(fromFolderName name: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.date(from: String(name.prefix(19)))
    }

    /// One archive folder.
    public struct Entry: Sendable, Hashable, Identifiable, Codable {
        public var name: String
        public var date: Date
        public var path: String
        public var id: String { name }
    }

    /// Archive folders, oldest first.
    public func list() -> [Entry] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: archiveFolder) else { return [] }
        return names.compactMap { name in
            guard let date = Self.date(fromFolderName: name) else { return nil }
            return Entry(name: name, date: date, path: (archiveFolder as NSString).appendingPathComponent(name))
        }
        .sorted { $0.name < $1.name }
    }

    /// Bytes used by one archive folder (allocated blocks, so clones and sparse files count once).
    public func size(of entry: Entry) -> Int64 {
        var total: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(at: URL(fileURLWithPath: entry.path),
                                                              includingPropertiesForKeys: [.totalFileAllocatedSizeKey],
                                                              options: [], errorHandler: { _, _ in true }) else { return 0 }
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    /// Removes one archive folder, unlocking locked files first.
    public func remove(_ entry: Entry) throws {
        guard entry.path.hasPrefix(archiveFolder + "/") else { return }
        try Self.removeTree(entry.path)
    }

    /// Removes archives oldest first, never one named in `keeping`, until `freeBytes() >= target`
    /// or nothing is left to remove. Returns the names removed.
    @discardableResult
    public func prune(until target: Int64, keeping: Set<String>, freeBytes: () -> Int64) -> [String] {
        var removed: [String] = []
        for entry in list() where !keeping.contains(entry.name) {
            if freeBytes() >= target { break }
            if (try? remove(entry)) != nil { removed.append(entry.name) }
        }
        return removed
    }

    /// Removes archives older than `days`, never one named in `keeping`.
    @discardableResult
    public func prune(olderThanDays days: Int, now: Date = Date(), keeping: Set<String>) -> [String] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        var removed: [String] = []
        for entry in list() where entry.date < cutoff && !keeping.contains(entry.name) {
            if (try? remove(entry)) != nil { removed.append(entry.name) }
        }
        return removed
    }

    /// Deletes a file tree, clearing immutable flags that would block it.
    static func removeTree(_ path: String) throws {
        let state = removefile_state_alloc()
        defer { removefile_state_free(state) }
        if removefile(path, state, removefile_flags_t(REMOVEFILE_RECURSIVE | REMOVEFILE_ALLOW_LONG_PATHS)) == 0 { return }
        // Clear flags everywhere, then try again.
        clearFlags(path)
        if removefile(path, state, removefile_flags_t(REMOVEFILE_RECURSIVE | REMOVEFILE_ALLOW_LONG_PATHS)) != 0 {
            throw PosixError("removefile")
        }
    }

    static func clearFlags(_ path: String) {
        _ = lchflags(path, 0)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return }
        _ = chmod(path, 0o700)
        guard let enumerator = FileManager.default.enumerator(atPath: path) else { return }
        while let relative = enumerator.nextObject() as? String {
            let full = (path as NSString).appendingPathComponent(relative)
            _ = lchflags(full, 0)
            var st = stat()
            if lstat(full, &st) == 0, st.st_mode & S_IFMT == S_IFDIR { _ = chmod(full, 0o700) }
        }
    }
}

/// An archive folder being filled by one run. Created on first use.
final class ArchiveSession: @unchecked Sendable {
    let archive: SafetyArchive
    let name: String
    private(set) var used = false
    private var createdDirectories: Set<String> = []
    private let device: Int32?

    init(archive: SafetyArchive, startedAt: Date, device: Int32? = nil) {
        self.archive = archive
        self.device = device
        var name = SafetyArchive.folderName(for: startedAt)
        let existing = Set(archive.list().map(\.name))
        var suffix = 2
        while existing.contains(name) {
            name = SafetyArchive.folderName(for: startedAt) + " \(suffix)"
            suffix += 1
        }
        self.name = name
    }

    var root: String { (archive.archiveFolder as NSString).appendingPathComponent(name) }

    /// Moves `name` from the destination directory `parentFD` (at `relativeParent`) into the archive,
    /// where it is stored as `archivedName` (its real name when `name` is a temporary one).
    func move(parentFD: Int32, name: String, archivedName: String? = nil, relativeParent: String) throws {
        let targetDirectory = relativeParent.isEmpty ? root : (root as NSString).appendingPathComponent(relativeParent)
        try ensureDirectory(targetDirectory)
        let targetFD = try DirectoryReader.open(targetDirectory)
        defer { close(targetFD) }
        let finalName = archivedName ?? name
        // Two versions of one item in a single run (rare): keep both.
        var storedName = finalName
        var counter = 2
        var probe = stat()
        while fstatat(targetFD, storedName, &probe, AT_SYMLINK_NOFOLLOW) == 0 {
            storedName = "\(finalName) (\(counter))"
            counter += 1
        }
        if renameat(parentFD, name, targetFD, storedName) == 0 {
            used = true
            return
        }
        let code = errno
        guard code == EPERM || code == EACCES else { throw PosixError("renameat", code) }
        // A locked item cannot move: unlock it, move it, lock it again.
        var st = stat()
        guard fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { throw PosixError("renameat", code) }
        setFlags(parentFD, name, st.st_flags & ~FileEntry.immutableFlags)
        if renameat(parentFD, name, targetFD, storedName) != 0 {
            let retry = errno
            setFlags(parentFD, name, st.st_flags)
            throw PosixError("renameat", retry)
        }
        setFlags(targetFD, storedName, st.st_flags)
        used = true
    }

    /// Deletes what this run archived so far, to free space. Returns true if anything was removed.
    func discardContents() -> Bool {
        guard FileManager.default.fileExists(atPath: root) else { return false }
        let hadContents = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).isEmpty == false
        try? SafetyArchive.removeTree(root)
        createdDirectories.removeAll()
        return hadContents
    }

    private func ensureDirectory(_ path: String) throws {
        if createdDirectories.contains(path) { return }
        // Never recreate the archive's path where the destination used to be mounted.
        if let device, !archive.isOnDevice(device) { throw PosixError("mkdir", ENXIO) }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw PosixError("mkdir", (error as NSError).code == NSFileWriteOutOfSpaceError ? ENOSPC : EIO)
        }
        createdDirectories.insert(path)
    }
}

/// What Clonewell remembers on the destination itself, in `.Clonewell/state.json`.
public struct DestinationState: Codable, Sendable, Equatable {
    public static let currentFormat = 1

    public var format: Int = DestinationState.currentFormat
    public var taskID: UUID?
    public var sourceName: String?
    /// Start of the last run that finished. Items whose metadata changed after this are refreshed.
    public var lastCompleteRunStart: Date?
    public var lastCompleteRunEnd: Date?
    /// Set while a run is copying; still set after a crash.
    public var runInProgress: UUID?
    public var runInProgressStart: Date?

    public init() {}

    public static func load(destinationRoot: String) throws -> DestinationState? {
        let url = URL(fileURLWithPath: SafetyArchive(destinationRoot: destinationRoot).clonewellFolder)
            .appendingPathComponent("state.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        let state = try JSONDecoder.clonewell.decode(DestinationState.self, from: data)
        guard state.format <= currentFormat else { throw StoreError.newerFormat }
        return state
    }

    public func save(destinationRoot: String) throws {
        let folder = SafetyArchive(destinationRoot: destinationRoot).clonewellFolder
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        try AtomicFile.write(JSONEncoder.clonewell.encode(self),
                             to: URL(fileURLWithPath: folder).appendingPathComponent("state.json"))
    }
}
