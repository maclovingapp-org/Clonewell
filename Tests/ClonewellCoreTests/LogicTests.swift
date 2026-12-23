import Foundation
import Testing
@testable import ClonewellCore

@Suite("Schedules")
struct ScheduleTests {
    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        return c
    }

    func date(_ text: String) -> Date {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(identifier: "Europe/London")
        f.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
        return f.date(from: text)!
    }

    func task(_ schedule: Schedule, created: String = "2026-11-01T08:00:00") -> BackupTask {
        BackupTask(name: "T", source: .folder("/a"), destination: .folder("/b"), schedule: schedule, createdAt: date(created))
    }

    @Test func dailySlots() {
        let t = task(Schedule(frequency: .daily, minute: 30, hour: 22))
        #expect(ScheduleCalculator.nextSlot(t.schedule, after: date("2026-11-13T21:00:00"), calendar: calendar) == date("2026-11-13T22:30:00"))
        #expect(ScheduleCalculator.nextSlot(t.schedule, after: date("2026-11-13T22:30:00"), calendar: calendar) == date("2026-11-14T22:30:00"))
    }

    @Test func hourlyAndWeekly() {
        let hourly = Schedule(frequency: .hourly, minute: 15)
        #expect(ScheduleCalculator.nextSlot(hourly, after: date("2026-11-13T10:20:00"), calendar: calendar) == date("2026-11-13T11:15:00"))
        // 2026-11-13 is a Friday; weekday 1 is Sunday.
        let weekly = Schedule(frequency: .weekly, minute: 0, hour: 9, weekday: 1)
        #expect(ScheduleCalculator.nextSlot(weekly, after: date("2026-11-13T10:00:00"), calendar: calendar) == date("2026-11-15T09:00:00"))
    }

    @Test func missedRunsHappenAtTheNextChance() {
        let t = task(Schedule(frequency: .daily, minute: 0, hour: 22))
        let lastRun = date("2026-11-10T22:00:05")
        // The Mac was off on the 11th and 12th: the run is due as soon as it wakes.
        let now = date("2026-11-13T08:00:00")
        #expect(ScheduleCalculator.isDue(t, lastRun: lastRun, now: now, calendar: calendar))
        #expect(ScheduleCalculator.isMissed(t, lastRun: lastRun, now: now, calendar: calendar))
        // Not due again until the next slot after that catch-up run.
        #expect(!ScheduleCalculator.isDue(t, lastRun: now, now: date("2026-11-13T21:59:00"), calendar: calendar))
        #expect(ScheduleCalculator.isDue(t, lastRun: now, now: date("2026-11-13T22:00:01"), calendar: calendar))
    }

    @Test func pausedAndManualTasksNeverFallDue() {
        var t = task(Schedule(frequency: .hourly))
        t.isPaused = true
        #expect(!ScheduleCalculator.isDue(t, lastRun: nil, now: date("2026-11-13T08:00:00"), calendar: calendar))
        #expect(!ScheduleCalculator.isDue(task(.manual), lastRun: nil, now: date("2027-01-01T00:00:00"), calendar: calendar))
    }

    @Test func connectedRunsAtMostHourly() {
        let t = task(Schedule(frequency: .whenConnected))
        #expect(ScheduleCalculator.shouldRunOnConnect(t, lastRun: nil))
        #expect(!ScheduleCalculator.shouldRunOnConnect(t, lastRun: Date().addingTimeInterval(-600)))
        #expect(ScheduleCalculator.shouldRunOnConnect(t, lastRun: Date().addingTimeInterval(-4_000)))
    }

    @Test func nextWakeIsTheSoonestDueTask() {
        let a = task(Schedule(frequency: .daily, minute: 0, hour: 22))
        let b = task(Schedule(frequency: .hourly, minute: 5))
        let now = date("2026-11-13T10:30:00")
        let wake = ScheduleCalculator.nextWake(tasks: [a, b], lastRuns: [a.id: now, b.id: now], now: now, calendar: calendar)
        #expect(wake == date("2026-11-13T11:05:00"))
    }
}

@Suite("Exclusions")
struct ExclusionTests {
    @Test func volumeRules() {
        let rules = ExclusionRules.forTask(sourceIsVolume: true, extra: ["*.tmp", "Users/me/Movies"])
        #expect(rules.excludes("private/var/vm"))
        #expect(rules.excludes("Users/alex/Library/Caches"))
        #expect(rules.excludes("Users/alex/.Trash"))
        #expect(rules.excludes("Users/alex/Library/Containers/com.example/Data/Library/Caches"))
        #expect(rules.excludes("Volumes"))
        #expect(rules.excludes(".Clonewell"))
        #expect(rules.excludes("Users/alex/Desktop/draft.tmp"))
        #expect(rules.excludes("Users/me/Movies"))
        #expect(!rules.excludes("Users/alex/Library/Preferences"))
        #expect(!rules.excludes("Users/alex/Documents/Caches"))
        #expect(!rules.excludes("Applications"))
    }

    @Test func folderRulesOnlyApplyAtTheRoot() {
        let rules = ExclusionRules.forTask(sourceIsVolume: false, extra: [])
        #expect(rules.excludes(".fseventsd"))
        #expect(!rules.excludes("Projects/.fseventsd"))
        #expect(!rules.excludes("Library/Caches"))
    }
}

@Suite("Stores")
struct StoreTests {
    func folder() -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("clonewell-store-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func tasksRoundTrip() throws {
        let store = TaskStore(folder: folder())
        let task = BackupTask(name: "Mac", source: .folder("/System/Volumes/Data"), destination: .diskImage("/tmp/x.sparsebundle"),
                              schedule: Schedule(frequency: .weekly, minute: 5, hour: 3, weekday: 2, beforeSleep: true))
        try store.save([task])
        #expect(store.load() == [task])
    }

    @Test func damagedFileIsSetAsideNotLost() throws {
        let dir = folder()
        try Data("{ not json".utf8).write(to: dir.appendingPathComponent("tasks.json"))
        let store = TaskStore(folder: dir)
        #expect(store.load().isEmpty)
        let name = try #require(store.damagedFileName)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
    }

    @Test func newerFormatIsRefusedAndKept() throws {
        let dir = folder()
        let original = Data(#"{"format": 99, "tasks": [], "future": true}"#.utf8)
        try original.write(to: dir.appendingPathComponent("tasks.json"))
        let store = TaskStore(folder: dir)
        _ = store.load()
        #expect(store.isReadOnly)
        #expect(throws: StoreError.newerFormat) { try store.save([]) }
        #expect(try Data(contentsOf: dir.appendingPathComponent("tasks.json")) == original)
    }

    @Test func historyMarksCrashedRunsInterrupted() {
        let store = HistoryStore(folder: folder())
        let taskID = UUID()
        store.save(RunRecord(taskID: taskID, kind: .copy, trigger: .schedule, startedAt: Date().addingTimeInterval(-100)))
        var done = RunRecord(taskID: taskID, kind: .copy, trigger: .manual)
        done.outcome = .succeeded
        store.save(done, changes: RunChanges())
        store.markUnfinishedAsInterrupted(taskIDs: [taskID])
        let records = store.records(for: taskID)
        #expect(records.count == 2)
        #expect(records.first?.outcome == .succeeded)
        #expect(records.last?.outcome == .interrupted)
    }
}

@Suite("Plain language")
struct PlainLanguageTests {
    @Test func changeSentences() {
        var counts = ChangeCounts()
        #expect(PlainLanguage.changes(counts) == "Nothing had changed. The copy was already up to date.")
        counts.copied = 1_204
        counts.replaced = 37
        counts.removed = 5
        counts.bytesCopied = 2_300_000_000
        let text = PlainLanguage.changes(counts)
        #expect(text.hasPrefix("Copied 1,204 new items, replaced 37 and removed 5."))
        #expect(text.hasSuffix("written."))
        #expect(!text.contains("—"))
        #expect(PlainLanguage.changes(counts, planned: true).hasPrefix("Will copy 1,204 new items"))
    }

    @Test func verificationSentences() {
        var v = VerificationSummary()
        v.filesChecked = 10
        v.bytesChecked = 1_000
        #expect(PlainLanguage.verification(v).hasSuffix("Every checksum matches."))
        v.mismatches = ["a"]
        #expect(PlainLanguage.verification(v).contains("1 file did not match"))
    }

    @Test func scheduleSentences() {
        #expect(PlainLanguage.schedule(.manual, destinationName: "Disk") == "Only when you start it")
        #expect(PlainLanguage.schedule(Schedule(frequency: .hourly, minute: 5), destinationName: "Disk") == "Every hour at :05")
        #expect(PlainLanguage.schedule(Schedule(frequency: .whenConnected, beforeSleep: true), destinationName: "Archive")
            == "When Archive is connected, and before the Mac sleeps")
    }
}
