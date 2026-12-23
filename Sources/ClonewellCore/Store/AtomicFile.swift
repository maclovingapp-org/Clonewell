import Foundation

public enum StoreError: Error, Sendable, Equatable {
    /// The file was written by a newer Clonewell. It is left untouched.
    case newerFormat
    /// The file could not be read. It was moved aside as `<name>.damaged-<date>`.
    case damaged(setAsideAs: String)
}

enum AtomicFile {
    /// Writes through a temporary file in the same folder and renames it into place, so a crash
    /// leaves either the old or the new file, never half of one.
    static func write(_ data: Data, to url: URL, permissions: Int = 0o644) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    /// Moves a damaged file aside and returns the new name.
    static func setAside(_ url: URL, now: Date = Date()) -> String {
        let stamp = SafetyArchive.folderName(for: now).replacingOccurrences(of: " ", with: "-")
        let name = url.lastPathComponent + ".damaged-" + stamp
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        try? FileManager.default.moveItem(at: url, to: target)
        return name
    }
}

extension JSONEncoder {
    static var clonewell: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var clonewell: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        return decoder
    }
}
