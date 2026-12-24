import Darwin
import Foundation

/// Puts files and folders back from a copy or one of its archives.
public enum Restorer {
    public struct Request: Sendable, Codable {
        /// Absolute paths of items inside a copy or an archive folder.
        public var items: [String]
        /// The folder to put them in.
        public var to: String
        /// When an item with the same name is already there: false keeps both (the restored one gets
        /// a new name); true moves the existing one aside as "<name> (before restore <date>)".
        public var replaceExisting: Bool

        public init(items: [String], to: String, replaceExisting: Bool = false) {
            self.items = items
            self.to = to
            self.replaceExisting = replaceExisting
        }
    }

    public struct Result: Sendable, Codable {
        public var restored: [String] = []
        public var problems: [RunProblem] = []
        public var bytes: Int64 = 0
    }

    public static func restore(_ request: Request, cancel: CancellationFlag = CancellationFlag()) -> Result {
        var result = Result()
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: request.to, withIntermediateDirectories: true)
        } catch {
            result.problems.append(RunProblem(path: request.to, message: "Clonewell can't create the folder to restore into."))
            return result
        }
        for item in request.items {
            if cancel.isCancelled { break }
            let name = (item as NSString).lastPathComponent
            var target = (request.to as NSString).appendingPathComponent(name)
            var movedAside: String?
            // Check before touching what is there now.
            guard DirectoryReader.entry(atPath: item) != nil else {
                result.problems.append(RunProblem(path: name, message: "This item is no longer in the copy."))
                continue
            }
            if fm.fileExists(atPath: target) || DirectoryReader.entry(atPath: target) != nil {
                if request.replaceExisting {
                    let stamp = SafetyArchive.folderName(for: Date())
                    let aside = uniquePath((request.to as NSString).appendingPathComponent("\(name) (before restore \(stamp))"))
                    if rename(target, aside) != 0 {
                        result.problems.append(RunProblem(path: name, message: PosixError("rename").plainMessage))
                        continue
                    }
                    movedAside = aside
                } else {
                    target = uniquePath((request.to as NSString).appendingPathComponent(restoredName(name)))
                }
            }
            let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW_SRC | COPYFILE_DATA_SPARSE)
            if copyfile(item, target, nil, flags) != 0 {
                result.problems.append(RunProblem(path: name, message: PosixError("copyfile").plainMessage))
                // Clear the half-restored item and give the original its name back.
                if DirectoryReader.entry(atPath: target) != nil { try? SafetyArchive.removeTree(target) }
                if let movedAside { _ = renamex_np(movedAside, target, UInt32(RENAME_EXCL)) }
                continue
            }
            result.restored.append(target)
            result.bytes += allocatedSize(target)
        }
        return result
    }

    static func restoredName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        return ext.isEmpty ? "\(name) (restored)" : "\(base) (restored).\(ext)"
    }

    static func uniquePath(_ path: String) -> String {
        guard DirectoryReader.entry(atPath: path) != nil else { return path }
        let ext = (path as NSString).pathExtension
        let base = ext.isEmpty ? path : (path as NSString).deletingPathExtension
        var counter = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            if DirectoryReader.entry(atPath: candidate) == nil { return candidate }
            counter += 1
        }
    }

    static func allocatedSize(_ path: String) -> Int64 {
        guard let entry = DirectoryReader.entry(atPath: path) else { return 0 }
        if entry.type != .directory { return entry.size }
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(atPath: path) {
            while let relative = enumerator.nextObject() as? String {
                total += DirectoryReader.entry(atPath: (path as NSString).appendingPathComponent(relative))?.size ?? 0
            }
        }
        return total
    }
}
