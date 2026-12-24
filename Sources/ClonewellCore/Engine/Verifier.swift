import CryptoKit
import Darwin
import Foundation
import Synchronization

/// Re-reads files on both sides, bypassing the cache, and compares SHA-256 checksums.
public enum Verifier {
    public struct Request: Sendable {
        public var sourceRoot: String
        public var destinationRoot: String
        public var sourceIsVolume: Bool
        public var extraExclusions: [String]
        /// Only these relative paths; `nil` checks every file.
        public var only: [String]?
        /// Skip source files that changed after they were copied. A copy carries its source's size and
        /// modification time (to the nanosecond on APFS), so a source file that no longer matches its
        /// copy's has changed since; set this when the source is live rather than frozen.
        public var skipChangedSinceCopy: Bool
        /// Paths left out literally (`CopyRequest.exactExclusions`).
        public var exactExclusions: [String] = []

        public init(sourceRoot: String, destinationRoot: String, sourceIsVolume: Bool, extraExclusions: [String] = [],
                    only: [String]? = nil, skipChangedSinceCopy: Bool = false) {
            self.sourceRoot = sourceRoot
            self.destinationRoot = destinationRoot
            self.sourceIsVolume = sourceIsVolume
            self.extraExclusions = extraExclusions
            self.only = only
            self.skipChangedSinceCopy = skipChangedSinceCopy
        }
    }

    /// Progress: files checked, bytes checked.
    public static func verify(_ request: Request, cancel: CancellationFlag = CancellationFlag(),
                              progress: @escaping @Sendable (Int, Int64) -> Void = { _, _ in }) -> VerificationSummary {
        let collector = Collector()
        var batch: [String] = []

        func flush() {
            guard !batch.isEmpty, !cancel.isCancelled else { batch.removeAll(); return }
            let items = batch
            batch.removeAll(keepingCapacity: true)
            DispatchQueue.concurrentPerform(iterations: items.count) { index in
                guard !cancel.isCancelled else { return }
                let path = items[index]
                let src = (request.sourceRoot as NSString).appendingPathComponent(path)
                let dst = (request.destinationRoot as NSString).appendingPathComponent(path)
                guard let srcEntry = DirectoryReader.entry(atPath: src), srcEntry.type == .file else { return }
                guard let dstEntry = DirectoryReader.entry(atPath: dst), dstEntry.type == .file else {
                    collector.unreadable(path)
                    return
                }
                if request.skipChangedSinceCopy {
                    let sameTime = srcEntry.mtimeSec == dstEntry.mtimeSec
                        && (srcEntry.mtimeNsec == dstEntry.mtimeNsec || dstEntry.mtimeNsec == 0)
                    if !sameTime || srcEntry.size != dstEntry.size {
                        collector.skipChanged()
                        return
                    }
                }
                if srcEntry.size != dstEntry.size {
                    collector.mismatch(path, bytes: 0)
                    return
                }
                guard let a = checksum(src, cancel: cancel), let b = checksum(dst, cancel: cancel) else {
                    if !cancel.isCancelled { collector.unreadable(path) }
                    return
                }
                if a == b { collector.match(bytes: srcEntry.size) } else { collector.mismatch(path, bytes: srcEntry.size) }
            }
            let (files, bytes) = collector.totals
            progress(files, bytes)
        }

        if let only = request.only {
            for path in only {
                if cancel.isCancelled { break }
                batch.append(path)
                if batch.count >= 64 { flush() }
            }
        } else {
            let rules = ExclusionRules.forTask(sourceIsVolume: request.sourceIsVolume, extra: request.extraExclusions,
                                               exact: request.exactExclusions)
            walk(request.sourceRoot, relative: "", rules: rules, cancel: cancel) { path in
                batch.append(path)
                if batch.count >= 64 { flush() }
            }
        }
        flush()
        var summary = collector.summary
        summary.finishedAt = Date()
        return summary
    }

    /// Visits every regular file under `root` that a copy would include.
    private static func walk(_ root: String, relative: String, rules: ExclusionRules, cancel: CancellationFlag,
                             visit: (String) -> Void) {
        let directory = relative.isEmpty ? root : (root as NSString).appendingPathComponent(relative)
        guard let fd = try? DirectoryReader.open(directory) else { return }
        defer { close(fd) }
        var rootDevice: Int32 = 0
        var st = stat()
        if fstat(fd, &st) == 0 { rootDevice = st.st_dev }
        guard let entries = try? DirectoryReader.list(fd) else { return }
        for entry in entries {
            if cancel.isCancelled { return }
            let path = join(relative, entry.name)
            if rules.excludes(path) { continue }
            switch entry.type {
            case .file:
                visit(path)
            case .directory:
                if entry.device != rootDevice { continue }
                if ExclusionRules.hasBackupExclusionMark(parentFD: fd, name: entry.name) { continue }
                walk(root, relative: path, rules: rules, cancel: cancel, visit: visit)
            default:
                continue
            }
        }
    }

    /// SHA-256 of a file read from the disk, not the cache.
    public static func checksum(_ path: String, cancel: CancellationFlag = CancellationFlag()) -> SHA256.Digest? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var hasher = SHA256()
        let size = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384)
        defer { buffer.deallocate() }
        while true {
            if cancel.isCancelled { return nil }
            let count = read(fd, buffer, size)
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
        }
        return hasher.finalize()
    }

    /// Hex form of a checksum, for display in the typewriter face.
    public static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private final class Collector: Sendable {
        private let state = Mutex(VerificationSummary())
        private let skipped = Atomic<Int>(0)

        func match(bytes: Int64) {
            state.withLock { $0.filesChecked += 1; $0.bytesChecked += bytes }
        }

        func mismatch(_ path: String, bytes: Int64) {
            state.withLock {
                $0.filesChecked += 1
                $0.bytesChecked += bytes
                if $0.mismatches.count < 1_000 { $0.mismatches.append(path) }
            }
        }

        func unreadable(_ path: String) {
            state.withLock { if $0.unreadable.count < 1_000 { $0.unreadable.append(path) } }
        }

        func skipChanged() { skipped.add(1, ordering: .relaxed) }

        var totals: (Int, Int64) { state.withLock { ($0.filesChecked, $0.bytesChecked) } }

        var summary: VerificationSummary {
            var summary = state.withLock { $0 }
            summary.changedSinceCopy = skipped.load(ordering: .relaxed)
            summary.mismatches.sort()
            summary.unreadable.sort()
            return summary
        }
    }
}
