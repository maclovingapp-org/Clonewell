import Foundation

/// When scheduled runs fall due. Missed runs (the Mac was asleep or off, the disk was away) are
/// due at the next chance: a task is due whenever its next slot after the last run has passed.
public enum ScheduleCalculator {
    /// The first scheduled time strictly after `date`, or nil for manual and connection-driven tasks.
    public static func nextSlot(_ schedule: Schedule, after date: Date, calendar: Calendar = .current) -> Date? {
        switch schedule.frequency {
        case .manual, .whenConnected:
            return nil
        case .hourly:
            return calendar.nextDate(after: date, matching: DateComponents(minute: schedule.minute, second: 0),
                                     matchingPolicy: .nextTime)
        case .daily:
            return calendar.nextDate(after: date, matching: DateComponents(hour: schedule.hour, minute: schedule.minute, second: 0),
                                     matchingPolicy: .nextTime)
        case .weekly:
            return calendar.nextDate(after: date,
                                     matching: DateComponents(hour: schedule.hour, minute: schedule.minute, second: 0,
                                                              weekday: schedule.weekday),
                                     matchingPolicy: .nextTime)
        }
    }

    /// The slot a task is waiting for: the first after its last run (or after it was created).
    public static func dueDate(_ task: BackupTask, lastRun: Date?, calendar: Calendar = .current) -> Date? {
        nextSlot(task.schedule, after: lastRun ?? task.createdAt, calendar: calendar)
    }

    /// True when a scheduled run is due now. A slot that passed while the Mac was off counts.
    public static func isDue(_ task: BackupTask, lastRun: Date?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard !task.isPaused, let due = dueDate(task, lastRun: lastRun, calendar: calendar) else { return false }
        return due <= now
    }

    /// True when the due slot is more than a few minutes old, so the run is a catch-up.
    public static func isMissed(_ task: BackupTask, lastRun: Date?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let due = dueDate(task, lastRun: lastRun, calendar: calendar) else { return false }
        return now.timeIntervalSince(due) > 5 * 60
    }

    /// For "when the destination is connected": run when it appears, at most once an hour.
    public static func shouldRunOnConnect(_ task: BackupTask, lastRun: Date?, now: Date = Date()) -> Bool {
        guard !task.isPaused, task.schedule.frequency == .whenConnected else { return false }
        guard let lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= 3_600
    }

    /// The soonest time any task needs the scheduler to wake.
    public static func nextWake(tasks: [BackupTask], lastRuns: [UUID: Date], now: Date = Date(),
                                calendar: Calendar = .current) -> Date? {
        tasks.filter { !$0.isPaused }
            .compactMap { dueDate($0, lastRun: lastRuns[$0.id], calendar: calendar) }
            .map { max($0, now) }
            .min()
    }
}
