import ClonewellCore
import Foundation

/// Short phrases for the interface, built on the core's plain-language sentences.
enum Phrases {
    static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// "Tonight at 22:00", "Tomorrow at 09:00", "Sun 15 Nov at 09:00".
    static func upcoming(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if date <= now { return "as soon as possible" }
        if calendar.isDateInToday(date) {
            return calendar.component(.hour, from: date) >= 18 ? "tonight at \(time)" : "today at \(time)"
        }
        if calendar.isDateInTomorrow(date) { return "tomorrow at \(time)" }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + " at \(time)"
    }

    /// The margin date: "13 Nov".
    static func marginDay(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// The margin time: "22:00".
    static func marginTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return "under a second" }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.allowedUnits = seconds >= 3_600 ? [.hour, .minute] : (seconds >= 60 ? [.minute, .second] : [.second])
        formatter.maximumUnitCount = 2
        return formatter.string(from: seconds) ?? ""
    }

    static func phase(_ phase: RunProgress.Phase) -> String {
        switch phase {
        case .preparing: "Getting ready"
        case .freezingSource: "Freezing the source"
        case .comparing: "Comparing"
        case .copying: "Copying"
        case .finishing: "Finishing"
        case .verifying: "Checking checksums"
        case .pruning: "Making room"
        case .restoring: "Restoring"
        case .erasing: "Erasing"
        case .done: "Done"
        }
    }

    /// "Copying, 42%" for the index.
    static func runningShort(_ progress: RunProgress) -> String {
        let phase = phase(progress.phase)
        if let fraction = progress.fraction { return "\(phase), \(Int(fraction * 100))%" }
        return phase
    }

    /// One line under the progress bar.
    static func runningDetail(_ progress: RunProgress) -> String {
        switch progress.phase {
        case .comparing:
            return "\(progress.itemsExamined.formatted()) items looked at" + (progress.area.map { ", now in \($0)" } ?? "")
        case .copying:
            var parts: [String] = []
            let c = progress.counts
            if c.copied > 0 { parts.append("\(c.copied.formatted()) new") }
            if c.replaced > 0 { parts.append("\(c.replaced.formatted()) replaced") }
            if c.removed > 0 { parts.append("\(c.removed.formatted()) removed") }
            var text = parts.isEmpty ? "Looking for changes" : parts.joined(separator: ", ")
            if let total = progress.bytesTotal, total > 0 {
                text += ". \(PlainLanguage.bytes(progress.bytesDone)) of \(PlainLanguage.bytes(total))"
            }
            return text
        case .verifying:
            return "\(progress.itemsExamined.formatted()) files checked, \(PlainLanguage.bytes(progress.bytesDone))"
        default:
            return phase(progress.phase)
        }
    }

    static func kind(_ record: RunRecord) -> String {
        switch record.kind {
        case .copy:
            switch record.trigger {
            case .manual: "Copy"
            case .schedule: "Scheduled copy"
            case .missedSchedule: "Catch-up copy"
            case .destinationConnected: "Copy on connecting"
            case .beforeSleep: "Copy before sleep"
            }
        case .verify: "Verification"
        case .prune: "Archives pruned"
        case .restore: "Restore"
        case .startableCopy: "Startable copy"
        }
    }

    /// The outcome word shown for anything other than a plain success.
    static func outcomeWord(_ outcome: RunOutcome) -> String? {
        switch outcome {
        case .succeeded: nil
        case .running: "Running"
        case .finishedWithProblems: "Finished with problems"
        case .failed: "Didn't finish"
        case .cancelled: "Stopped"
        case .interrupted: "Interrupted"
        }
    }

    /// Facts under an entry: "Frozen snapshot · Checksums match · 3 old versions archived".
    static func facts(_ record: RunRecord) -> String {
        var parts: [String] = []
        if let duration = record.duration, record.outcome != .running { parts.append(Phrases.duration(duration)) }
        if record.kind == .copy && (record.outcome.isSuccess || !record.counts.isEmpty) {
            parts.append(record.frozenSource ? "From a frozen snapshot" : "From the live disk")
            if let v = record.verification {
                if !v.isClean {
                    parts.append("Checksums differ")
                } else if v.filesChecked > 0 {
                    parts.append("Checksums match (\(v.filesChecked.formatted()) files)")
                } else if v.changedSinceCopy > 0 {
                    parts.append("Not checked: the files changed again during the copy")
                }
            }
            if record.counts.replaced + record.counts.removed > 0, record.archiveName != nil {
                parts.append("Old versions archived")
            }
            if !record.prunedArchives.isEmpty {
                parts.append("\(PlainLanguage.items(record.prunedArchives.count, "old archive")) removed for space")
            }
        }
        return parts.joined(separator: " · ")
    }
}
