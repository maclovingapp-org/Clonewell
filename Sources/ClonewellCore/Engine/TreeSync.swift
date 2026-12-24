import Darwin
import Foundation
import Synchronization

/// A flag a long operation checks so it can stop cleanly.
public final class CancellationFlag: Sendable {
    private let flag = Atomic<Bool>(false)
    public init() {}
    public func cancel() { flag.store(true, ordering: .relaxed) }
    public var isCancelled: Bool { flag.load(ordering: .relaxed) }
}

public enum SyncError: Error, Sendable, Equatable {
    case cancelled
    /// The destination ran out of space and no archive was left to remove.
    case destinationFull
    case sourceUnavailable(String)
    case destinationUnavailable(String)
}

/// How one comparison or copy pass behaves.
struct SyncConfiguration: Sendable {
    var sourceRoot: String
    var destinationRoot: String
    var rules: ExclusionRules
    /// Compare only: nothing on the destination changes.
    var dryRun: Bool
    var isRoot: Bool = geteuid() == 0
    /// Set and compare owners (the destination honours ownership and we may set it).
    var preserveOwnership: Bool
    /// The destination honours owners, so Clonewell tries to set them (it may only when root).
    var destinationHonoursOwnership: Bool = false
    /// Names that differ only by case (or by how accents are stored) are one name on the destination.
    var destinationIgnoresCase: Bool = false
    var sourceIgnoresCase: Bool = false
    /// The destination stores nanosecond times (APFS). HFS+ keeps whole seconds.
    var nanosecondTimes: Bool = true
    /// Source items whose status changed at or after this time (seconds) get their metadata re-applied.
    var metadataRefreshSince: Int?
    /// Move replaced and removed items into the safety archive (otherwise delete them).
    var keepArchives: Bool = true
    /// Recreate clones on the destination (APFS).
    var preserveClones: Bool = true
    /// Remember up to this many copied file paths for the verification pass.
    var verifyListCap: Int = 50_000
    /// Seconds between progress reports.
    var progressInterval: Double = 0.2
}

/// Walks the source and destination trees in step, directory by directory, in name order, and
/// brings the destination in line with the source (or, in a dry run, counts what it would do).
/// Each file is written to a temporary name and swapped into place, so a stopped run leaves every
/// item either at its old or its new version.
final class TreeSync {
    static let temporaryPrefix = ".clonewell-tmp-"
    /// Files at least this big get measured progress and bypass the cache.
    static let largeFile: Int64 = 8 << 20

    let config: SyncConfiguration
    let archive: ArchiveSession?
    let cancel: CancellationFlag
    /// Asked to free at least the given bytes on the destination; returns true if it freed any.
    let makeRoom: (Int64) -> Bool
    /// Progress: counts so far, items examined, bytes of the file being copied, area.
    let progress: (ChangeCounts, Int, Int64, String?) -> Void

    private(set) var counts = ChangeCounts()
    private(set) var changes = RunChanges()
    private(set) var problems: [RunProblem] = []
    /// Regular files this pass wrote, for "verify copied files". `nil` once there were too many.
    private(set) var copiedFiles: [String]? = []

    private var rootDevice: Int32 = 0
    private var hardLinks: [UInt64: (path: String, destInode: UInt64)] = [:]
    private var clones: [UInt64: String] = [:]
    private var itemsExamined = 0
    private var lastReport = DispatchTime.now()
    private var area: String?
    private var currentFileBytes: Int64 = 0
    /// Both roots with the file system each was on at the start, to notice a disk that was pulled out.
    private var roots: [(fd: Int32, id: fsid_t, lost: SyncError)] = []
    private var sawProblem = false

    init(config: SyncConfiguration, archive: ArchiveSession?, cancel: CancellationFlag,
         makeRoom: @escaping (Int64) -> Bool = { _ in false },
         progress: @escaping (ChangeCounts, Int, Int64, String?) -> Void = { _, _, _, _ in }) {
        self.config = config
        self.archive = archive
        self.cancel = cancel
        self.makeRoom = makeRoom
        self.progress = progress
    }

    // MARK: Entry point

    func run() throws {
        Self.raiseOpenFileLimit()
        let srcFD: Int32
        do { srcFD = try DirectoryReader.open(config.sourceRoot) } catch {
            throw SyncError.sourceUnavailable(config.sourceRoot)
        }
        defer { close(srcFD) }
        var st = stat()
        fstat(srcFD, &st)
        rootDevice = st.st_dev
        watch(srcFD, lost: .sourceUnavailable(config.sourceRoot))

        var dstFD: Int32? = nil
        if FileManager.default.fileExists(atPath: config.destinationRoot) {
            do { dstFD = try DirectoryReader.open(config.destinationRoot) } catch {
                throw SyncError.destinationUnavailable(config.destinationRoot)
            }
        } else if !config.dryRun {
            throw SyncError.destinationUnavailable(config.destinationRoot)
        }
        defer { if let dstFD { close(dstFD) } }
        if let dstFD { watch(dstFD, lost: .destinationUnavailable(config.destinationRoot)) }
        if let dstFD, !config.dryRun { makeWritableIfNeeded(dstFD) }
        _ = try syncDirectory(srcFD: srcFD, dstFD: dstFD, relative: "")
        try checkRoots()
        report(force: true)
    }

    private func watch(_ fd: Int32, lost: SyncError) {
        var fs = statfs()
        if fstatfs(fd, &fs) == 0 { roots.append((fd, fs.f_fsid, lost)) }
    }

    /// Throws when either disk is gone. Without this, a run would record one problem per remaining item and
    /// then count as finished.
    private func checkRoots() throws {
        for root in roots {
            var fs = statfs()
            var st = stat()
            if fstat(root.fd, &st) != 0 || fstatfs(root.fd, &fs) != 0
                || fs.f_fsid.val.0 != root.id.val.0 || fs.f_fsid.val.1 != root.id.val.1 { throw root.lost }
        }
    }

    // MARK: Directories

    /// Returns true when anything inside changed.
    private func syncDirectory(srcFD: Int32, dstFD: Int32?, relative: String) throws -> Bool {
        if cancel.isCancelled { throw SyncError.cancelled }
        let sources: [FileEntry]
        do { sources = try DirectoryReader.list(srcFD) } catch {
            // Never treat an unreadable source folder as empty: that would archive its copy.
            problem(relative.isEmpty ? "/" : relative, error)
            return false
        }
        var destinations: [FileEntry] = []
        if let dstFD {
            do { destinations = try DirectoryReader.list(dstFD) } catch {
                problem(relative.isEmpty ? "/" : relative, error)
                return false
            }
        }

        var changed = false
        var i = 0
        var j = 0
        var names = CaseNames(sources: sources, destinations: destinations, rules: config.rules, relative: relative)
        // A new folder can only hold a clash when the source tells apart what the destination doesn't.
        let foldsCase = config.destinationIgnoresCase && dstFD != nil && !(destinations.isEmpty && config.sourceIgnoresCase)
        while i < sources.count || j < destinations.count {
            if cancel.isCancelled { throw SyncError.cancelled }
            let s = i < sources.count ? sources[i] : nil
            let d = j < destinations.count ? destinations[j] : nil
            if let s, let d, nameEqual(s.name, d.name) {
                i += 1; j += 1
                if try handleBoth(s, d, srcFD: srcFD, dstFD: dstFD!, relative: relative) { changed = true }
            } else if let s, d.map({ nameLess(s.name, $0.name) }) ?? true {
                i += 1
                if foldsCase, !config.rules.excludes(join(relative, s.name)) {
                    switch names.twin(of: s) {
                    case .clash:
                        problem(join(relative, s.name), SameNameError())
                    case .renamed(let old):
                        // Only the capitals changed. The destination sees one item, so rename it and compare:
                        // copying the "new" item and then removing the "old" one would remove the copy.
                        if try adopt(old, as: s, srcFD: srcFD, dstFD: dstFD!, relative: relative) { changed = true }
                    case .none:
                        if try handleSourceOnly(s, srcFD: srcFD, dstFD: dstFD, relative: relative, replacing: false) { changed = true }
                    }
                } else if try handleSourceOnly(s, srcFD: srcFD, dstFD: dstFD, relative: relative, replacing: false) {
                    changed = true
                }
            } else if let d {
                j += 1
                if foldsCase, names.sourceHasTwin(of: d) {
                    // Handled with the source item of that name.
                } else if try handleDestinationOnly(d, dstFD: dstFD!, relative: relative) { changed = true }
            }
            if sawProblem {
                sawProblem = false
                try checkRoots()
            }
            itemsExamined += 1
            if itemsExamined & 0x3FF == 0 || config.progressInterval == 0 { report() }
        }
        return changed
    }

    /// Gives the destination's `old` the source's capitals, then brings it in line like any other item.
    private func adopt(_ old: FileEntry, as s: FileEntry, srcFD: Int32, dstFD: Int32, relative: String) throws -> Bool {
        if !config.dryRun, renameat(dstFD, old.name, dstFD, s.name) != 0 {
            // A locked item can't be renamed.
            setFlags(dstFD, old.name, old.flags & ~FileEntry.immutableFlags)
            let renamed = renameat(dstFD, old.name, dstFD, s.name) == 0
            let code = errno
            setFlags(dstFD, renamed ? s.name : old.name, old.flags)
            if !renamed {
                problem(join(relative, s.name), PosixError("renameat", code))
                return false
            }
        }
        var current = old
        current.name = s.name
        _ = try handleBoth(s, current, srcFD: srcFD, dstFD: dstFD, relative: relative)
        return true
    }

    private func isExcluded(_ entry: FileEntry, parentFD: Int32, relative: String) -> Bool {
        let path = join(relative, entry.name)
        if config.rules.excludes(path) { return true }
        if entry.type == .directory {
            // Another file system mounted inside the source is not part of it.
            if entry.device != rootDevice { return true }
            if ExclusionRules.hasBackupExclusionMark(parentFD: parentFD, name: entry.name) { return true }
        }
        if entry.type == .other { return true } // sockets and device nodes
        return false
    }

    // MARK: Cases

    private func handleSourceOnly(_ s: FileEntry, srcFD: Int32, dstFD: Int32?, relative: String, replacing: Bool) throws -> Bool {
        let path = join(relative, s.name)
        if isExcluded(s, parentFD: srcFD, relative: relative) {
            counts.excluded += 1
            return false
        }
        if relative.isEmpty { area = s.name }
        switch s.type {
        case .directory:
            if config.dryRun {
                let childSrc: Int32
                do { childSrc = try DirectoryReader.openChild(srcFD, s.name) } catch { problem(path, error); return false }
                defer { close(childSrc) }
                countNew(s, path: path, replacing: replacing)
                _ = try syncDirectory(srcFD: childSrc, dstFD: nil, relative: path)
                return true
            }
            guard let dstFD else { return false }
            if mkdirat(dstFD, s.name, 0o700) != 0 {
                var code = errno
                if code == ENOSPC && makeRoom(1 << 20) {
                    code = mkdirat(dstFD, s.name, 0o700) == 0 ? 0 : errno
                }
                if code != 0 && code != EEXIST {
                    if code == ENOSPC { throw SyncError.destinationFull }
                    problem(path, PosixError("mkdirat", code))
                    return false
                }
            }
            let childSrc: Int32
            let childDst: Int32
            do {
                childSrc = try DirectoryReader.openChild(srcFD, s.name)
            } catch { problem(path, error); return true }
            defer { close(childSrc) }
            do { childDst = try DirectoryReader.openChild(dstFD, s.name) } catch { problem(path, error); return true }
            defer { close(childDst) }
            countNew(s, path: path, replacing: replacing)
            _ = try syncDirectory(srcFD: childSrc, dstFD: childDst, relative: path)
            applyMetadata(s, srcParent: srcFD, srcFD: childSrc, dstFD: childDst, path: path)
            return true

        case .file:
            if s.linkCount > 1, let anchor = hardLinks[s.inode] {
                if !config.dryRun, let dstFD {
                    let anchorPath = (config.destinationRoot as NSString).appendingPathComponent(anchor.path)
                    if linkat(AT_FDCWD, anchorPath, dstFD, s.name, 0) != 0 {
                        // Fall back to a separate copy.
                        guard try copyFile(s, srcFD: srcFD, dstFD: dstFD, path: path, existing: nil) else { return false }
                        countNew(s, path: path, replacing: replacing)
                        return true
                    }
                }
                countNew(s, path: path, replacing: replacing, bytes: 0)
                return true
            }
            if config.dryRun {
                countNew(s, path: path, replacing: replacing)
                if s.linkCount > 1 { hardLinks[s.inode] = (path, 0) }
                return true
            }
            guard let dstFD else { return false }
            guard try copyFile(s, srcFD: srcFD, dstFD: dstFD, path: path, existing: nil) else { return false }
            countNew(s, path: path, replacing: replacing)
            return true

        case .symlink, .fifo:
            if !config.dryRun, let dstFD {
                guard try copySpecial(s, srcFD: srcFD, dstFD: dstFD, path: path, existing: nil) else { return false }
            }
            countNew(s, path: path, replacing: replacing)
            return true

        case .other:
            counts.excluded += 1
            return false
        }
    }

    private func handleDestinationOnly(_ d: FileEntry, dstFD: Int32, relative: String) throws -> Bool {
        let path = join(relative, d.name)
        if d.name.hasPrefix(Self.temporaryPrefix) {
            // Left by a run that stopped part way: never part of the copy.
            if !config.dryRun { removeItem(dstFD, d.name) }
            return false
        }
        // Items the source excludes are left as they are on the destination.
        if config.rules.excludes(path) { return false }
        if !config.dryRun {
            do { try retire(dstFD, name: d.name, as: d.name, relative: relative) } catch {
                problem(path, error)
                return false
            }
        }
        counts.removed += 1
        if d.type == .file { counts.bytesArchived += d.size }
        changes.add(path, to: \.removed)
        return true
    }

    private func handleBoth(_ s: FileEntry, _ d: FileEntry, srcFD: Int32, dstFD: Int32, relative: String) throws -> Bool {
        let path = join(relative, s.name)
        if isExcluded(s, parentFD: srcFD, relative: relative) {
            counts.excluded += 1
            return false
        }
        if relative.isEmpty { area = s.name }

        if s.type != d.type {
            if !config.dryRun {
                do { try retire(dstFD, name: d.name, as: d.name, relative: relative) } catch { problem(path, error); return false }
            }
            if d.type == .file { counts.bytesArchived += d.size }
            counts.replaced += 1
            changes.add(path, to: \.replaced)
            _ = try handleSourceOnly(s, srcFD: srcFD, dstFD: dstFD, relative: relative, replacing: true)
            return true
        }

        switch s.type {
        case .directory:
            let childSrc: Int32
            do { childSrc = try DirectoryReader.openChild(srcFD, s.name) } catch { problem(path, error); return false }
            defer { close(childSrc) }
            let childDst: Int32
            do { childDst = try DirectoryReader.openChild(dstFD, s.name) } catch { problem(path, error); return false }
            defer { close(childDst) }
            let unlocked = !config.dryRun && makeWritableIfNeeded(childDst)
            let inner = try syncDirectory(srcFD: childSrc, dstFD: childDst, relative: path)
            let metadataChanged = s.metadataDiffers(from: d, compareOwnership: config.preserveOwnership)
            // A folder's status time changes whenever its contents do, so a refresh is applied
            // quietly rather than reported.
            let timesChanged = !sameTime(s, d) || refreshDue(s)
            if metadataChanged {
                counts.metadataUpdated += 1
                changes.add(path, to: \.metadataUpdated)
            }
            if !config.dryRun && (inner || metadataChanged || timesChanged || unlocked) {
                applyMetadata(s, srcParent: srcFD, srcFD: childSrc, dstFD: childDst, path: path)
            }
            return inner || metadataChanged

        case .file:
            if s.linkCount > 1, let anchor = hardLinks[s.inode] {
                if config.dryRun || d.inode == anchor.destInode {
                    counts.unchanged += 1
                    return false
                }
                do { try retire(dstFD, name: d.name, as: d.name, relative: relative) } catch { problem(path, error); return false }
                let anchorPath = (config.destinationRoot as NSString).appendingPathComponent(anchor.path)
                if linkat(AT_FDCWD, anchorPath, dstFD, s.name, 0) != 0 {
                    guard try copyFile(s, srcFD: srcFD, dstFD: dstFD, path: path, existing: nil) else { return false }
                }
                counts.replaced += 1
                changes.add(path, to: \.replaced)
                return true
            }
            if contentDiffers(s, d) {
                if !config.dryRun {
                    guard try copyFile(s, srcFD: srcFD, dstFD: dstFD, path: path, existing: d) else { return false }
                } else if s.linkCount > 1 {
                    hardLinks[s.inode] = (path, 0)
                }
                counts.replaced += 1
                counts.bytesCopied += s.size
                counts.bytesArchived += d.size
                changes.add(path, to: \.replaced)
                return true
            }
            if s.linkCount > 1 { hardLinks[s.inode] = (path, d.inode) }
            if s.metadataDiffers(from: d, compareOwnership: config.preserveOwnership) || refreshDue(s) {
                if !config.dryRun { updateMetadata(s, srcFD: srcFD, dstFD: dstFD, path: path) }
                counts.metadataUpdated += 1
                changes.add(path, to: \.metadataUpdated)
                return true
            }
            counts.unchanged += 1
            counts.bytesUnchanged += s.size
            return false

        case .symlink, .fifo:
            var differs = s.type == .symlink && contentDiffers(s, d)
            if s.type == .symlink && !differs {
                differs = readLink(srcFD, s.name) != readLink(dstFD, d.name)
            }
            if differs {
                if !config.dryRun {
                    guard try copySpecial(s, srcFD: srcFD, dstFD: dstFD, path: path, existing: d) else { return false }
                }
                counts.replaced += 1
                changes.add(path, to: \.replaced)
                return true
            }
            if s.metadataDiffers(from: d, compareOwnership: config.preserveOwnership) || refreshDue(s) {
                if !config.dryRun { updateMetadata(s, srcFD: srcFD, dstFD: dstFD, path: path) }
                counts.metadataUpdated += 1
                changes.add(path, to: \.metadataUpdated)
                return true
            }
            counts.unchanged += 1
            return false

        case .other:
            counts.excluded += 1
            return false
        }
    }

    // MARK: Comparison helpers

    private func sameTime(_ s: FileEntry, _ d: FileEntry) -> Bool {
        s.mtimeSec == d.mtimeSec && (!config.nanosecondTimes || s.mtimeNsec == d.mtimeNsec)
    }

    private func contentDiffers(_ s: FileEntry, _ d: FileEntry) -> Bool {
        s.type != d.type || s.size != d.size || !sameTime(s, d)
    }

    private func refreshDue(_ s: FileEntry) -> Bool {
        guard let since = config.metadataRefreshSince else { return false }
        return s.ctimeSec >= since
    }

    private func countNew(_ s: FileEntry, path: String, replacing: Bool, bytes: Int64? = nil) {
        if s.type == .directory {
            counts.directoriesCreated += 1
            if !replacing { changes.add(path, to: \.copied) }
            return
        }
        if !replacing {
            counts.copied += 1
            changes.add(path, to: \.copied)
        }
        if s.type == .file { counts.bytesCopied += bytes ?? s.size }
    }

    // MARK: Writing

    private func temporaryName() -> String {
        Self.temporaryPrefix + String(UInt64.random(in: 0...UInt64.max), radix: 36)
    }

    /// Copies a regular file to a temporary name, then swaps it into place. The old version, if any,
    /// goes to the archive.
    @discardableResult
    private func copyFile(_ s: FileEntry, srcFD: Int32, dstFD: Int32, path: String, existing: FileEntry?) throws -> Bool {
        let source = openat(srcFD, s.name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard source >= 0 else { problem(path, PosixError("open")); return false }
        defer { close(source) }
        // Large files get measured progress, and their copies bypass the cache so a backup doesn't
        // push everything else out of memory. Reads use the cache: that is as fast as the Finder.
        let large = s.size >= Self.largeFile

        let temp = temporaryName()
        var cloneSource: String? = nil
        var cloneKey: UInt64? = nil
        if config.preserveClones, let info = CloneInfo.read(fd: source), info.mayShareBlocks {
            cloneKey = info.cloneID
            cloneSource = clones[info.cloneID]
        }

        var target: Int32 = -1
        while true {
            if cancel.isCancelled { throw SyncError.cancelled }
            if let cloneSource, clonefileat(AT_FDCWD, cloneSource, dstFD, temp, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)) == 0 {
                target = openat(dstFD, temp, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
                if target >= 0 {
                    _ = Metadata.listXattrs(target).map { fremovexattr(target, $0, 0) }
                    do {
                        try copyXattrsOnly(from: source, to: target)
                        break
                    } catch { close(target); target = -1; unlinkat(dstFD, temp, 0) }
                } else {
                    unlinkat(dstFD, temp, 0)
                }
            }
            target = openat(dstFD, temp, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            if target < 0 {
                let code = errno
                if code == ENOSPC { if makeRoom(s.size + (64 << 20)) { continue }; throw SyncError.destinationFull }
                problem(path, PosixError("open", code))
                return false
            }
            if large { _ = fcntl(target, F_NOCACHE, 1) }
            // Check the room first: a full disk is far quicker to catch before writing than after.
            let needed = min(s.size, s.blocks * 512) + (1 << 20)
            if needed > (4 << 20), VolumeFacts.freeBytes(config.destinationRoot) < needed {
                close(target)
                target = -1
                unlinkat(dstFD, temp, 0)
                if makeRoom(needed) { continue }
                throw SyncError.destinationFull
            }
            let result = large ? copyData(from: source, to: target)
                : fcopyfile(source, target, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_XATTR | COPYFILE_DATA_SPARSE))
            if result == 0 { break }
            let code = errno
            close(target)
            target = -1
            unlinkat(dstFD, temp, 0)
            if cancel.isCancelled { throw SyncError.cancelled }
            if code == ENOSPC {
                if makeRoom(s.size + (64 << 20)) { continue }
                throw SyncError.destinationFull
            }
            problem(path, PosixError("fcopyfile", code))
            return false
        }
        defer { close(target) }
        currentFileBytes = 0

        // Owner, permissions, ACL and creation date while the file still has its temporary name.
        do {
            try Metadata.apply(from: source, to: target, entry: s, copyXattrs: false, isRoot: config.isRoot,
                               preserveOwnership: config.destinationHonoursOwnership, includeFlags: false)
        } catch {
            problem(path, error)
        }
        // Times and flags are set after the rename: a locked file could not be renamed.
        do {
            try place(temp, as: s.name, dstFD: dstFD, existing: existing, relativeParent: (path as NSString).deletingLastPathComponent)
        } catch {
            unlinkat(dstFD, temp, 0)
            if (error as? PosixError)?.code == ENOSPC { throw SyncError.destinationFull }
            problem(path, error)
            return false
        }
        Metadata.setTimes(on: target, entry: s)
        Metadata.setFlags(on: target, flags: s.flags)

        var placed = stat()
        fstat(target, &placed)
        if s.linkCount > 1 { hardLinks[s.inode] = (path, placed.st_ino) }
        if let cloneKey, cloneSource == nil {
            clones[cloneKey] = (config.destinationRoot as NSString).appendingPathComponent(path)
        }
        if copiedFiles != nil {
            copiedFiles!.append(path)
            if copiedFiles!.count > config.verifyListCap { copiedFiles = nil }
        }
        return true
    }

    /// Copies data and extended attributes (including resource forks and compression) with `fcopyfile`,
    /// reporting progress and stopping when cancelled.
    private func copyData(from source: Int32, to target: Int32) -> Int32 {
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let box = CopyProgressBox(cancel: cancel) { [weak self] bytes in
            guard let self else { return }
            self.currentFileBytes = bytes
            self.report()
        }
        let context = Unmanaged.passRetained(box)
        defer { context.release() }
        let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
            guard let ctx else { return COPYFILE_CONTINUE }
            let box = Unmanaged<CopyProgressBox>.fromOpaque(ctx).takeUnretainedValue()
            if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                box.update(Int64(copied))
            }
            // A write error (a full disk) must end the copy: the sparse path would otherwise retry forever.
            if stage == COPYFILE_ERR {
                box.failure = errno == 0 ? EIO : errno
                return COPYFILE_QUIT
            }
            return box.cancel.isCancelled ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), context.toOpaque())
        let flags = copyfile_flags_t(COPYFILE_DATA | COPYFILE_XATTR | COPYFILE_DATA_SPARSE)
        let result = fcopyfile(source, target, state, flags)
        if result != 0, box.failure != 0 { errno = box.failure }
        return result
    }

    private func copyXattrsOnly(from source: Int32, to target: Int32) throws {
        if fcopyfile(source, target, nil, copyfile_flags_t(COPYFILE_XATTR)) != 0 {
            throw PosixError("fcopyfile")
        }
    }

    /// Symbolic links and named pipes.
    private func copySpecial(_ s: FileEntry, srcFD: Int32, dstFD: Int32, path: String, existing: FileEntry?) throws -> Bool {
        let temp = temporaryName()
        if s.type == .symlink {
            guard let target = readLink(srcFD, s.name) else { problem(path, PosixError("readlinkat")); return false }
            if symlinkat(target, dstFD, temp) != 0 {
                if errno == ENOSPC { throw SyncError.destinationFull }
                problem(path, PosixError("symlinkat"))
                return false
            }
        } else if mkfifoat(dstFD, temp, mode_t(s.mode)) != 0 {
            problem(path, PosixError("mkfifoat"))
            return false
        }
        let srcItem = Metadata.openForMetadata(parent: srcFD, name: s.name, type: s.type, writable: false)
        let dstItem = Metadata.openForMetadata(parent: dstFD, name: temp, type: s.type, writable: false)
        defer {
            if srcItem >= 0 { close(srcItem) }
            if dstItem >= 0 { close(dstItem) }
        }
        if srcItem >= 0 && dstItem >= 0 {
            try? Metadata.apply(from: srcItem, to: dstItem, entry: s, copyXattrs: true, isRoot: config.isRoot,
                                preserveOwnership: config.destinationHonoursOwnership, includeFlags: false)
        }
        do {
            try place(temp, as: s.name, dstFD: dstFD, existing: existing, relativeParent: (path as NSString).deletingLastPathComponent)
        } catch {
            unlinkat(dstFD, temp, 0)
            if (error as? PosixError)?.code == ENOSPC { throw SyncError.destinationFull }
            problem(path, error)
            return false
        }
        if dstItem >= 0 {
            Metadata.setTimes(on: dstItem, entry: s)
            Metadata.setFlags(on: dstItem, flags: s.flags)
        }
        return true
    }

    /// Moves a finished temporary item to its real name. With an existing item, the two are swapped
    /// in one step and the old one is archived.
    private func place(_ temp: String, as name: String, dstFD: Int32, existing: FileEntry?, relativeParent: String) throws {
        if existing != nil {
            if renameatx_np(dstFD, temp, dstFD, name, UInt32(RENAME_SWAP)) == 0 {
                try retire(dstFD, name: temp, as: name, relative: relativeParent)
                return
            }
            // A locked old version cannot be swapped: archive it first.
            try retire(dstFD, name: name, as: name, relative: relativeParent)
        }
        if renameatx_np(dstFD, temp, dstFD, name, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            if code == EEXIST {
                try retire(dstFD, name: name, as: name, relative: relativeParent)
                if renameat(dstFD, temp, dstFD, name) == 0 { return }
            }
            throw PosixError("renameat", code)
        }
    }

    /// Moves a destination item into the archive (or deletes it when archives are off).
    private func retire(_ dstFD: Int32, name: String, as realName: String, relative: String) throws {
        if config.keepArchives, let archive {
            try archive.move(parentFD: dstFD, name: name, archivedName: realName, relativeParent: relative)
        } else {
            removeItem(dstFD, name)
        }
    }

    private func removeItem(_ dstFD: Int32, _ name: String) {
        var st = stat()
        guard fstatat(dstFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return }
        if st.st_flags & FileEntry.immutableFlags != 0 { setFlags(dstFD, name, st.st_flags & ~FileEntry.immutableFlags) }
        if st.st_mode & S_IFMT == S_IFDIR {
            guard let parent = directoryPath(of: dstFD) else { return }
            try? SafetyArchive.removeTree((parent as NSString).appendingPathComponent(name))
        } else {
            unlinkat(dstFD, name, 0)
        }
    }

    private func directoryPath(of fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private func updateMetadata(_ s: FileEntry, srcFD: Int32, dstFD: Int32, path: String) {
        let srcItem = Metadata.openForMetadata(parent: srcFD, name: s.name, type: s.type, writable: false)
        let dstItem = Metadata.openForMetadata(parent: dstFD, name: s.name, type: s.type, writable: false)
        defer {
            if srcItem >= 0 { close(srcItem) }
            if dstItem >= 0 { close(dstItem) }
        }
        guard srcItem >= 0, dstItem >= 0 else { problem(path, PosixError("open")); return }
        do {
            try Metadata.apply(from: srcItem, to: dstItem, entry: s, copyXattrs: true, isRoot: config.isRoot,
                               preserveOwnership: config.destinationHonoursOwnership)
        } catch { problem(path, error) }
    }

    private func applyMetadata(_ s: FileEntry, srcParent: Int32, srcFD: Int32, dstFD: Int32, path: String) {
        do {
            try Metadata.apply(from: srcFD, to: dstFD, entry: s, copyXattrs: true, isRoot: config.isRoot,
                               preserveOwnership: config.destinationHonoursOwnership)
        } catch { problem(path, error) }
    }

    /// Without root, a read-only destination folder must be opened up before items inside it change.
    /// Its own permissions are put back by `applyMetadata` afterwards. Returns true when it changed.
    @discardableResult
    private func makeWritableIfNeeded(_ fd: Int32) -> Bool {
        guard !config.isRoot else { return false }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return false }
        var changed = false
        if st.st_flags & FileEntry.immutableFlags != 0 {
            _ = fchflags(fd, st.st_flags & ~FileEntry.immutableFlags)
            changed = true
        }
        if st.st_mode & 0o700 != 0o700 {
            _ = fchmod(fd, (st.st_mode & 0o7777) | 0o700)
            changed = true
        }
        return changed
    }

    private func readLink(_ parent: Int32, _ name: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
        let count = readlinkat(parent, name, &buffer, Int(MAXPATHLEN))
        guard count >= 0 else { return nil }
        return String(decoding: buffer[0..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    // MARK: Reporting

    private func problem(_ path: String, _ error: any Error) {
        counts.problems += 1
        sawProblem = true
        let message = (error as? PosixError)?.plainMessage ?? String(describing: error)
        if problems.count < 500 { problems.append(RunProblem(path: path, message: message)) }
    }

    private func report(force: Bool = false) {
        let now = DispatchTime.now()
        guard force || Double(now.uptimeNanoseconds - lastReport.uptimeNanoseconds) >= config.progressInterval * 1e9 else { return }
        lastReport = now
        progress(counts, itemsExamined, currentFileBytes, area)
    }

    static func raiseOpenFileLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        let wanted = min(rlim_t(10_240), limit.rlim_max)
        if limit.rlim_cur < wanted {
            limit.rlim_cur = wanted
            setrlimit(RLIMIT_NOFILE, &limit)
        }
    }
}

/// Two source items whose names are the same to the destination.
struct SameNameError: Error, CustomStringConvertible {
    var description: String {
        "Another item here has the same name except for capitals, and the destination can't hold both. This one was not copied."
    }
}

/// Matches names in one folder the way a disk that ignores case does. The tables are built only when a folder
/// holds an item that isn't on both sides under exactly the same name.
struct CaseNames {
    enum Twin { case none, renamed(FileEntry), clash }

    private let sources: [FileEntry]
    private let destinations: [FileEntry]
    private let rules: ExclusionRules
    private let relative: String
    private var sourceIndex: [String: [String]]?
    private var destinationIndex: [String: FileEntry]?

    init(sources: [FileEntry], destinations: [FileEntry], rules: ExclusionRules, relative: String) {
        self.sources = sources
        self.destinations = destinations
        self.rules = rules
        self.relative = relative
    }

    static func key(_ name: String) -> String {
        name.utf8.allSatisfy { $0 < 0x80 } ? name.lowercased()
            : name.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil)
    }

    private mutating func build() {
        guard sourceIndex == nil else { return }
        var index: [String: [String]] = [:]
        for s in sources where s.type != .other && !rules.excludes(join(relative, s.name)) { index[Self.key(s.name), default: []].append(s.name) }
        sourceIndex = index
        destinationIndex = Dictionary(
            destinations.filter { !$0.name.hasPrefix(TreeSync.temporaryPrefix) }.map { (Self.key($0.name), $0) },
            uniquingKeysWith: { first, _ in first })
    }

    /// For a source item with no destination item of exactly its name.
    mutating func twin(of s: FileEntry) -> Twin {
        build()
        let key = Self.key(s.name)
        let sameName = sourceIndex![key] ?? []
        let existing = destinationIndex![key]
        // Of several source items sharing a name, the one already on the destination is kept, or else the first.
        if sameName.count > 1 {
            let keeper = existing.flatMap { e in sameName.first { nameEqual($0, e.name) } } ?? sameName[0]
            if !nameEqual(keeper, s.name) { return .clash }
        }
        return existing.map { .renamed($0) } ?? .none
    }

    /// For a destination item with no source item of exactly its name.
    mutating func sourceHasTwin(of d: FileEntry) -> Bool {
        if d.name.hasPrefix(TreeSync.temporaryPrefix) { return false }
        build()
        return sourceIndex![Self.key(d.name)] != nil
    }
}

/// Carries progress out of the `copyfile` callback.
private final class CopyProgressBox {
    let cancel: CancellationFlag
    var failure: Int32 = 0
    let onProgress: (Int64) -> Void

    init(cancel: CancellationFlag, onProgress: @escaping (Int64) -> Void) {
        self.cancel = cancel
        self.onProgress = onProgress
    }

    func update(_ bytes: Int64) { onProgress(bytes) }
}
