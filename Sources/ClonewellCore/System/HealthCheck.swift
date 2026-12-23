import CryptoKit
import Darwin
import Foundation

/// A destination disk's health: what the disk reports, a file-system check, and a timed write and read.
public struct HealthReport: Codable, Sendable, Hashable {
    public struct Line: Codable, Sendable, Hashable, Identifiable {
        public enum Level: String, Codable, Sendable { case good, notice, problem }
        public var id: String
        public var title: String
        public var value: String
        public var level: Level

        public init(id: String, title: String, value: String, level: Level) {
            self.id = id
            self.title = title
            self.value = value
            self.level = level
        }
    }

    public var checkedAt: Date
    public var volume: VolumeDescription?
    public var lines: [Line]

    public init(checkedAt: Date, volume: VolumeDescription?, lines: [Line]) {
        self.checkedAt = checkedAt
        self.volume = volume
        self.lines = lines
    }

    public var hasProblems: Bool { lines.contains { $0.level == .problem } }
}

public enum HealthCheck {
    /// Runs every check on the volume holding `root`. Writes and removes one test file inside
    /// `.Clonewell`; nothing else on the disk changes.
    public static func run(root: String, cancel: CancellationFlag = CancellationFlag()) -> HealthReport {
        var lines: [HealthReport.Line] = []
        let volume = Disks.describe(root)
        guard let volume else {
            return HealthReport(checkedAt: Date(), volume: nil,
                                lines: [.init(id: "connected", title: "Connected", value: "The disk isn't connected.", level: .problem)])
        }

        // What the disk itself reports.
        if let info = try? CommandRunner.run("/usr/sbin/diskutil", ["info", "-plist", volume.mountPoint]),
           let plist = try? PropertyListSerialization.propertyList(from: Data(info.output.utf8), format: nil) as? [String: Any] {
            let smart = plist["SMARTStatus"] as? String ?? "Not Supported"
            switch smart {
            case "Verified": lines.append(.init(id: "smart", title: "Disk self-test", value: "The disk reports no faults.", level: .good))
            case "Not Supported":
                lines.append(.init(id: "smart", title: "Disk self-test",
                                   value: "This disk doesn't report its health over this connection.", level: .notice))
            default:
                lines.append(.init(id: "smart", title: "Disk self-test",
                                   value: "The disk reports a fault (\(smart)). Replace it soon.", level: .problem))
            }
        }

        // A read-only file-system check.
        if !cancel.isCancelled, let check = try? CommandRunner.run("/usr/sbin/diskutil", ["verifyVolume", volume.mountPoint], cancel: cancel) {
            let text = (check.output + check.error).lowercased()
            if check.succeeded && !text.contains("error") {
                lines.append(.init(id: "fsck", title: "File system", value: "No problems found.", level: .good))
            } else if text.contains("permission") || text.contains("must be run as root") || text.contains("not permitted") {
                lines.append(.init(id: "fsck", title: "File system",
                                   value: "Install the helper to check the file system.", level: .notice))
            } else {
                lines.append(.init(id: "fsck", title: "File system",
                                   value: "macOS found problems. Repair the disk in Disk Utility, then copy again.", level: .problem))
            }
        }

        // Free space.
        let percentFree = volume.totalBytes > 0 ? Double(volume.availableBytes) / Double(volume.totalBytes) : 0
        lines.append(.init(id: "space", title: "Free space",
                           value: "\(PlainLanguage.bytes(volume.availableBytes)) of \(PlainLanguage.bytes(volume.totalBytes))",
                           level: percentFree < 0.05 ? .notice : .good))

        // A timed write and read of a test file, bypassing the cache.
        if !cancel.isCancelled, let speed = measureSpeed(root: root, cancel: cancel) {
            let write = String(format: "%.0f MB/s", speed.write)
            let read = String(format: "%.0f MB/s", speed.read)
            lines.append(.init(id: "speed", title: "Speed", value: "Writes at \(write), reads at \(read).",
                               level: speed.matched ? .good : .problem))
            if !speed.matched {
                lines.append(.init(id: "readback", title: "Read back",
                                   value: "The test file read back differently. The disk or its cable may be failing.", level: .problem))
            }
        }
        return HealthReport(checkedAt: Date(), volume: volume, lines: lines)
    }

    static func measureSpeed(root: String, cancel: CancellationFlag) -> (write: Double, read: Double, matched: Bool)? {
        let folder = SafetyArchive(destinationRoot: root).clonewellFolder
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let path = folder + "/health-check.tmp"
        defer { unlink(path) }
        let size = min(256 << 20, max(16 << 20, Int(VolumeFacts.freeBytes(root) / 20)))
        let chunk = 4 << 20
        var generator = SeededGenerator(seed: UInt64(Date().timeIntervalSince1970))
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: chunk, alignment: 16_384)
        defer { buffer.deallocate() }
        for i in 0..<(chunk / 8) { buffer.storeBytes(of: generator.next(), toByteOffset: i * 8, as: UInt64.self) }

        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_NOCACHE, 1)
        let writeStart = Date()
        var written = 0
        var expected = SHA256()
        while written < size {
            if cancel.isCancelled { close(fd); return nil }
            let count = write(fd, buffer.baseAddress, chunk)
            if count <= 0 { close(fd); return nil }
            expected.update(bufferPointer: UnsafeRawBufferPointer(start: buffer.baseAddress, count: count))
            written += count
        }
        fsync(fd)
        close(fd)
        let writeSeconds = max(Date().timeIntervalSince(writeStart), 0.001)
        let readStart = Date()
        guard let digest = Verifier.checksum(path, cancel: cancel) else { return nil }
        let readSeconds = max(Date().timeIntervalSince(readStart), 0.001)
        let megabytes = Double(written) / 1_000_000
        return (megabytes / writeSeconds, megabytes / readSeconds, digest == expected.finalize())
    }
}
