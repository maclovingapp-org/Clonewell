import Darwin
import Foundation

/// What a copy leaves out. Patterns are relative to the source root; `*` matches within one
/// path component. A pattern with no "/" matches that name at any depth.
public struct ExclusionRules: Sendable {
    /// Matched against the full relative path, component by component. Grouped by depth, because this is asked
    /// about every item in both trees and most patterns can't match at an item's depth.
    private var anchored: [Int: [[Part]]] = [:]
    /// Matched against any item's name.
    private var anywhere: [Part] = []

    private enum Part: Sendable {
        case literal([UInt8])
        case glob(String)

        init(_ pattern: String) {
            self = pattern.utf8.contains { "*?[".utf8.contains($0) } ? .glob(pattern) : .literal(Array(pattern.utf8))
        }

        func matches(_ name: UnsafeBufferPointer<UInt8>.SubSequence) -> Bool {
            switch self {
            case .literal(let bytes): bytes.count == name.count && bytes.elementsEqual(name)
            case .glob(let pattern): fnmatch(pattern, String(decoding: name, as: UTF8.self), 0) == 0
            }
        }
    }

    private mutating func addAnchored(_ components: [String]) {
        guard !components.isEmpty else { return }
        anchored[components.count, default: []].append(components.map(Part.init))
    }

    public init(patterns: [String]) {
        for raw in patterns {
            let pattern = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ ").union(.whitespaces))
            guard !pattern.isEmpty else { continue }
            if pattern.contains("/") {
                addAnchored(pattern.split(separator: "/", omittingEmptySubsequences: true).map(String.init))
            } else {
                anywhere.append(Part(pattern))
            }
        }
    }

    /// Apple's backup exclusions for a whole Data volume or startup volume, relative to its root:
    /// swap, caches, temporary files, Spotlight and file-system event stores, Trash, other volumes.
    public static let volumeRootPatterns: [String] = [
        ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100", ".TemporaryItems", ".Trashes",
        ".MobileBackups", ".MobileBackups.trash", ".PKInstallSandboxManager", ".PKInstallSandboxManager-SystemSoftware",
        ".hotfiles.btree", ".vol", ".VolumeIcon.icns.tmp", "Backups.backupdb",
        "Volumes", "Network", "cores", "dev", "afs", "net", "automount",
        "private/var/vm", "private/var/folders", "private/var/run", "private/tmp", "private/var/tmp",
        "private/var/db/Spotlight-V100", "private/var/db/dyld", "private/var/db/systemstats",
        "private/var/db/fseventsd", "private/var/spool/uucp",
        "System/Volumes", "System/Library/Caches",
        "Library/Caches", "Library/Updates", "Library/Logs/DiagnosticReports/Retired",
        "Users/*/Library/Caches", "Users/*/.Trash", "Users/*/Library/Logs/DiagnosticReports/Retired",
        "Users/*/Library/Containers/*/Data/Library/Caches",
        "Users/*/Library/Group Containers/*/Library/Caches",
        "Users/*/Library/Application Support/MobileSync/Backup/*/Snapshot",
        "Users/*/Library/Metadata/CoreSpotlight",
    ]

    /// Names left out of any source (folder or volume): volume bookkeeping that never belongs in a copy.
    public static let anywherePatterns: [String] = [
        ".Trashes", ".fseventsd", ".Spotlight-V100", ".TemporaryItems", ".DocumentRevisions-V100",
    ]

    /// The rules for a task. `sourceIsVolume` adds Apple's volume-level exclusions.
    /// `exact` paths are left out literally, whatever characters they hold.
    public static func forTask(sourceIsVolume: Bool, extra: [String], exact: [String] = []) -> ExclusionRules {
        var rules = ExclusionRules(patterns: extra)
        // Anchored one by one: as ordinary patterns, "dev" or "Network" would leave out every folder of that name,
        // such as the "dev" folder many people keep in their home folder.
        if sourceIsVolume {
            for pattern in volumeRootPatterns { rules.addAnchored(pattern.split(separator: "/").map(String.init)) }
        }
        // Volume bookkeeping folders count only at the root of a folder source.
        if !sourceIsVolume {
            for name in anywherePatterns { rules.addAnchored([name]) }
        }
        rules.addAnchored([ClonewellIdentity.destinationFolderName])
        for path in exact { rules.addAnchored(path.split(separator: "/").map { literal(String($0)) }) }
        return rules
    }

    /// True when the item at `relativePath` (components joined by "/") is excluded.
    public func excludes(_ relativePath: String) -> Bool {
        var path = relativePath
        return path.withUTF8 { bytes in
            let slash = UInt8(ascii: "/")
            var depth = 0
            var previous = slash
            for byte in bytes {
                if byte != slash && previous == slash { depth += 1 }
                previous = byte
            }
            let candidates = anchored[depth] ?? []
            if depth == 0 || (candidates.isEmpty && anywhere.isEmpty) { return false }
            let components = bytes.split(separator: slash, omittingEmptySubsequences: true)
            if anywhere.contains(where: { $0.matches(components[depth - 1]) }) { return true }
            return candidates.contains { pattern in zip(pattern, components).allSatisfy { $0.matches($1) } }
        }
    }

    private static func literal(_ name: String) -> String {
        guard name.contains(where: { "*?[".contains($0) }) else { return name }
        return name.reduce(into: "") { $0 += "\\*?[".contains($1) ? "\\\($1)" : String($1) }
    }

    /// Items marked "exclude from backups" (`CSBackupSetItemExcluded`, `tmutil addexclusion`) carry
    /// this extended attribute.
    static func hasBackupExclusionMark(parentFD: Int32, name: String) -> Bool {
        let fd = openat(parentFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_SYMLINK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return fgetxattr(fd, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, 0) >= 0
    }
}
