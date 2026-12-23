import Darwin
import Foundation

/// What a copy leaves out. Patterns are relative to the source root; `*` matches within one
/// path component. A pattern with no "/" matches that name at any depth.
public struct ExclusionRules: Sendable {
    /// Matched against the full relative path, component by component.
    private var anchored: [[String]] = []
    /// Matched against any item's name.
    private var anywhere: [String] = []

    public init(patterns: [String]) {
        for raw in patterns {
            let pattern = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ ").union(.whitespaces))
            guard !pattern.isEmpty else { continue }
            if pattern.contains("/") {
                anchored.append(pattern.split(separator: "/", omittingEmptySubsequences: true).map(String.init))
            } else {
                anywhere.append(pattern)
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
    public static func forTask(sourceIsVolume: Bool, extra: [String]) -> ExclusionRules {
        var patterns = extra
        if sourceIsVolume {
            patterns += volumeRootPatterns
        }
        var rules = ExclusionRules(patterns: patterns)
        // Volume bookkeeping folders count only at the root of a folder source.
        if !sourceIsVolume {
            rules.anchored += anywherePatterns.map { [$0] }
        }
        rules.anchored.append([ClonewellIdentity.destinationFolderName])
        return rules
    }

    /// True when the item at `relativePath` (components joined by "/") is excluded.
    public func excludes(_ relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        guard let name = components.last else { return false }
        for pattern in anywhere where Self.match(pattern, Substring(name)) { return true }
        for pattern in anchored where pattern.count == components.count {
            var matched = true
            for (p, c) in zip(pattern, components) where !Self.match(p, c) {
                matched = false
                break
            }
            if matched { return true }
        }
        return false
    }

    private static func match(_ pattern: String, _ name: Substring) -> Bool {
        if !pattern.contains("*") && !pattern.contains("?") && !pattern.contains("[") {
            return pattern.utf8.elementsEqual(name.utf8)
        }
        return fnmatch(pattern, String(name), 0) == 0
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
