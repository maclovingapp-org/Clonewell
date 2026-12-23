import Foundation

/// Tasks, saved as one versioned JSON file, written atomically.
public final class TaskStore: @unchecked Sendable {
    public static let currentFormat = 1

    private struct File: Codable {
        var format: Int
        var tasks: [BackupTask]
    }

    public let url: URL
    private let lock = NSLock()
    /// Set when the file could not be read and was moved aside.
    public private(set) var damagedFileName: String?
    /// Set when the file is from a newer Clonewell: nothing is written over it.
    public private(set) var isReadOnly = false

    public init(folder: URL) {
        url = folder.appendingPathComponent("tasks.json")
    }

    public func load() -> [BackupTask] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            let file = try JSONDecoder.clonewell.decode(File.self, from: data)
            if file.format > Self.currentFormat {
                isReadOnly = true
                return []
            }
            return file.tasks
        } catch {
            if let format = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["format"] as? Int,
               format > Self.currentFormat {
                isReadOnly = true
                return []
            }
            damagedFileName = AtomicFile.setAside(url)
            return []
        }
    }

    public func save(_ tasks: [BackupTask]) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isReadOnly else { throw StoreError.newerFormat }
        try AtomicFile.write(JSONEncoder.clonewell.encode(File(format: Self.currentFormat, tasks: tasks)), to: url)
    }
}

/// Run records per task: `History/<task>/<run>.json`, with the changed paths beside each record.
public final class HistoryStore: @unchecked Sendable {
    public static let keepPerTask = 400

    public let folder: URL
    private let lock = NSLock()

    public init(folder: URL) {
        self.folder = folder.appendingPathComponent("History")
    }

    private func taskFolder(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString) }

    public func save(_ record: RunRecord, changes: RunChanges? = nil) {
        lock.lock()
        defer { lock.unlock() }
        let dir = taskFolder(record.taskID)
        try? AtomicFile.write(JSONEncoder.clonewell.encode(record), to: dir.appendingPathComponent("\(record.id.uuidString).json"))
        if let changes {
            try? AtomicFile.write(JSONEncoder.clonewell.encode(changes),
                                  to: dir.appendingPathComponent("\(record.id.uuidString).changes.json"))
        }
    }

    /// Newest first.
    public func records(for taskID: UUID) -> [RunRecord] {
        lock.lock()
        defer { lock.unlock() }
        let dir = taskFolder(taskID)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var records: [RunRecord] = []
        for name in names where name.hasSuffix(".json") && !name.hasSuffix(".changes.json") {
            let url = dir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url) else { continue }
            if let record = try? JSONDecoder.clonewell.decode(RunRecord.self, from: data) {
                records.append(record)
            } else {
                _ = AtomicFile.setAside(url)
            }
        }
        return records.sorted { $0.startedAt > $1.startedAt }
    }

    public func changes(for record: RunRecord) -> RunChanges? {
        let url = taskFolder(record.taskID).appendingPathComponent("\(record.id.uuidString).changes.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder.clonewell.decode(RunChanges.self, from: data)
    }

    /// Runs still marked as running belong to a process that stopped: mark them interrupted.
    public func markUnfinishedAsInterrupted(taskIDs: [UUID]) {
        for id in taskIDs {
            for var record in records(for: id) where record.outcome == .running {
                record.outcome = .interrupted
                record.finishedAt = record.finishedAt ?? record.startedAt
                save(record)
            }
        }
    }

    /// Keeps the newest `keepPerTask` records.
    public func trim(taskID: UUID) {
        let all = records(for: taskID)
        guard all.count > Self.keepPerTask else { return }
        lock.lock()
        defer { lock.unlock() }
        for record in all.dropFirst(Self.keepPerTask) {
            let dir = taskFolder(taskID)
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(record.id.uuidString).json"))
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(record.id.uuidString).changes.json"))
        }
    }

    public func removeAll(taskID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: taskFolder(taskID))
    }
}
