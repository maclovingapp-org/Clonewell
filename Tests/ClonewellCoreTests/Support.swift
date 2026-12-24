import CryptoKit
import Darwin
import Foundation
@testable import ClonewellCore

/// A scratch APFS volume on a sparse bundle, attached with owners honoured and hidden from the Finder.
final class TestVolume {
    let imagePath: String
    let mountPoint: String
    let folder: String

    init(name: String, size: Int64 = 512 << 20, fileSystem: String = "APFS") throws {
        folder = NSTemporaryDirectory() + "clonewell-tests-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        imagePath = folder + "/\(name).sparsebundle"
        try DiskImage.create(at: imagePath, size: size, volumeName: name, fileSystem: fileSystem)
        mountPoint = try DiskImage.attach(imagePath, mountPoint: folder + "/mnt-\(name)")
    }

    var root: String { mountPoint }

    func path(_ relative: String) -> String { (mountPoint as NSString).appendingPathComponent(relative) }

    deinit {
        AwkwardFixture.unlock(root: mountPoint)
        DiskImage.detach(mountPoint)
        try? FileManager.default.removeItem(atPath: folder)
    }
}

/// Makes the engine mount images it attaches itself inside a temporary folder rather than in /Volumes.
func mountImages(in folder: String) throws {
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    DiskImage.mountFolder.withLock { $0 = folder }
}

/// Everything Clonewell promises to keep for one item.
struct ItemFacts: Equatable, CustomStringConvertible {
    var type: EntryType
    var size: Int64
    var mode: UInt16
    var flags: UInt32
    var mtime: String
    var crtime: Int
    var xattrs: [String: String]
    var acl: String
    var linkTarget: String?
    var checksum: String?
    var hardLinkGroup: String?

    var description: String {
        "\(type) size=\(size) mode=\(String(mode, radix: 8)) flags=\(flags) mtime=\(mtime) crtime=\(crtime) xattrs=\(xattrs.keys.sorted()) acl=\(acl.isEmpty ? "-" : "yes") link=\(linkTarget ?? "-") sum=\(checksum?.prefix(12) ?? "-") group=\(hardLinkGroup ?? "-")"
    }
}

enum TreeSnapshot {
    /// Facts for every item under `root`, keyed by relative path, leaving out `.Clonewell`
    /// and anything `skip` names.
    static func capture(_ root: String, skip: Set<String> = []) -> [String: ItemFacts] {
        var result: [String: ItemFacts] = [:]
        var inodes: [UInt64: [String]] = [:]
        guard let fd = try? DirectoryReader.open(root) else { return [:] }
        defer { close(fd) }
        walk(fd, relative: "", skip: skip.union([ClonewellIdentity.destinationFolderName]), into: &result, inodes: &inodes)
        for (_, paths) in inodes where paths.count > 1 {
            let group = paths.sorted().first!
            for path in paths { result[path]?.hardLinkGroup = group }
        }
        return result
    }

    private static func walk(_ fd: Int32, relative: String, skip: Set<String>, into result: inout [String: ItemFacts],
                             inodes: inout [UInt64: [String]]) {
        guard let entries = try? DirectoryReader.list(fd) else { return }
        for entry in entries {
            let path = relative.isEmpty ? entry.name : relative + "/" + entry.name
            if skip.contains(path) { continue }
            let itemFD = Metadata.openForMetadata(parent: fd, name: entry.name, type: entry.type, writable: false)
            var facts = ItemFacts(type: entry.type, size: entry.type == .directory ? 0 : entry.size, mode: entry.mode,
                                  flags: entry.flags & FileEntry.comparableFlags,
                                  mtime: entry.type == .directory ? "-" : "\(entry.mtimeSec).\(entry.mtimeNsec)",
                                  crtime: 0, xattrs: [:], acl: "", linkTarget: nil, checksum: nil)
            if itemFD >= 0 {
                for name in Metadata.listXattrs(itemFD) where !Metadata.protectedXattrs.contains(name) {
                    let size = fgetxattr(itemFD, name, nil, 0, 0, 0)
                    var buffer = [UInt8](repeating: 0, count: max(size, 1))
                    let read = buffer.withUnsafeMutableBytes { fgetxattr(itemFD, name, $0.baseAddress, max(size, 0), 0, 0) }
                    facts.xattrs[name] = SHA256.hash(data: Data(buffer.prefix(max(read, 0)))).description
                }
                if let acl = acl_get_fd_np(itemFD, ACL_TYPE_EXTENDED) {
                    var length = 0
                    if let text = acl_to_text(acl, &length) {
                        facts.acl = String(cString: text)
                        acl_free(UnsafeMutableRawPointer(text))
                    }
                    acl_free(UnsafeMutableRawPointer(acl))
                }
                var list = attrlist()
                list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
                list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
                var buffer = [UInt8](repeating: 0, count: 32)
                if buffer.withUnsafeMutableBytes({ fgetattrlist(itemFD, &list, $0.baseAddress, $0.count, 0) }) == 0 {
                    facts.crtime = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: timespec.self).tv_sec }
                }
            }
            switch entry.type {
            case .file:
                if itemFD >= 0 {
                    facts.checksum = checksum(fd: itemFD)
                }
                if entry.linkCount > 1 { inodes[entry.inode, default: []].append(path) }
            case .symlink:
                var buffer = [CChar](repeating: 0, count: 1_100)
                let count = readlinkat(fd, entry.name, &buffer, 1_024)
                facts.linkTarget = String(decoding: buffer.prefix(max(count, 0)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            case .directory:
                if let child = try? DirectoryReader.openChild(fd, entry.name) {
                    walk(child, relative: path, skip: skip, into: &result, inodes: &inodes)
                    close(child)
                }
            default:
                break
            }
            if itemFD >= 0 { close(itemFD) }
            result[path] = facts
        }
    }

    static func checksum(fd: Int32) -> String {
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        var offset: off_t = 0
        while true {
            let count = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, offset) }
            if count <= 0 { break }
            hasher.update(data: buffer.prefix(count))
            offset += off_t(count)
        }
        return hasher.finalize().description
    }

    /// Lines describing every difference, for readable test failures.
    static func differences(_ a: [String: ItemFacts], _ b: [String: ItemFacts]) -> [String] {
        var lines: [String] = []
        for key in Set(a.keys).union(b.keys).sorted() {
            switch (a[key], b[key]) {
            case let (x?, y?) where x != y: lines.append("DIFF \(key)\n  src: \(x)\n  dst: \(y)")
            case (_?, nil): lines.append("MISSING ON COPY \(key)")
            case (nil, _?): lines.append("EXTRA ON COPY \(key)")
            default: break
            }
        }
        return lines
    }
}

func request(_ source: TestVolume, _ destination: String, trigger: RunTrigger = .manual,
             options: TaskOptions = TaskOptions(), taskID: UUID = UUID(), startedAt: Date = Date()) -> CopyRequest {
    CopyRequest(taskID: taskID, trigger: trigger, sourceRoot: source.root, destinationRoot: destination,
                sourceIsVolume: false, sourceName: "Source", options: options, startedAt: startedAt)
}
