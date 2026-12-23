import Foundation

/// The sentences the interface and notifications use. Short, plain, no em dashes.
public enum PlainLanguage {
    public static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    public static func items(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
        let number = count.formatted(.number)
        return "\(number) \(count == 1 ? singular : (plural ?? singular + "s"))"
    }

    /// "Copied 1,204 new items, replaced 37 and removed 5. 2.3 GB written."
    public static func changes(_ counts: ChangeCounts, planned: Bool = false) -> String {
        if counts.isEmpty {
            return planned ? "Nothing has changed since the last copy." : "Nothing had changed. The copy was already up to date."
        }
        var parts: [String] = []
        if counts.copied > 0 { parts.append((planned ? "copy " : "copied ") + items(counts.copied, "new item")) }
        if counts.replaced > 0 { parts.append((planned ? "replace " : "replaced ") + counts.replaced.formatted(.number)) }
        if counts.removed > 0 { parts.append((planned ? "remove " : "removed ") + counts.removed.formatted(.number)) }
        if counts.metadataUpdated > 0 {
            parts.append((planned ? "update the details of " : "updated the details of ") + counts.metadataUpdated.formatted(.number))
        }
        if parts.isEmpty { parts.append(planned ? "create \(items(counts.directoriesCreated, "folder"))" : "created \(items(counts.directoriesCreated, "folder"))") }
        var sentence = (planned ? "Will " : "") + list(parts)
        sentence = sentence.prefix(1).uppercased() + sentence.dropFirst() + "."
        if counts.bytesCopied > 0 {
            sentence += planned ? " About \(bytes(counts.bytesCopied)) to write." : " \(bytes(counts.bytesCopied)) written."
        }
        return sentence
    }

    static func list(_ parts: [String]) -> String {
        switch parts.count {
        case 0: ""
        case 1: parts[0]
        default: parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        }
    }

    /// One line for a history entry.
    public static func summary(_ record: RunRecord) -> String {
        switch record.kind {
        case .copy:
            switch record.outcome {
            case .running: return "Copying now."
            case .succeeded: return changes(record.counts)
            case .finishedWithProblems:
                return changes(record.counts) + " " + items(record.counts.problems, "item") + " could not be copied."
            case .failed(let reason): return reason
            case .cancelled: return "Stopped before it finished. Everything already copied is complete; the next run carries on."
            case .interrupted: return "Stopped part way by a restart or a disconnected disk. The previous copy is intact; the next run finishes it."
            }
        case .verify:
            guard let v = record.verification else { return record.outcome == .running ? "Checking now." : "Checked nothing." }
            if case .cancelled = record.outcome { return "Stopped after checking \(items(v.filesChecked, "file"))." }
            return verification(v)
        case .prune:
            return record.note ?? "Removed \(items(record.prunedArchives.count, "archive"))."
        case .restore, .startableCopy:
            if case .failed(let reason) = record.outcome { return reason }
            return record.note ?? ""
        }
    }

    public static func verification(_ v: VerificationSummary) -> String {
        var sentence: String
        if v.isClean {
            sentence = "Checked \(items(v.filesChecked, "file")) (\(bytes(v.bytesChecked))). Every checksum matches."
        } else {
            var parts: [String] = []
            if !v.mismatches.isEmpty { parts.append("\(items(v.mismatches.count, "file")) did not match") }
            if !v.unreadable.isEmpty { parts.append("\(items(v.unreadable.count, "file")) could not be read or is missing") }
            sentence = "Checked \(items(v.filesChecked, "file")). " + list(parts).prefix(1).uppercased() + list(parts).dropFirst() + "."
        }
        if v.changedSinceCopy > 0 {
            sentence += " \(items(v.changedSinceCopy, "file")) changed after the copy and were skipped."
        }
        return sentence
    }

    /// "Every day at 22:00", "Every hour at :15", "When Archive Disk is connected".
    public static func schedule(_ schedule: Schedule, destinationName: String, calendar: Calendar = .current) -> String {
        let time = timeString(hour: schedule.hour, minute: schedule.minute)
        var text: String
        switch schedule.frequency {
        case .manual: text = "Only when you start it"
        case .hourly: text = String(format: "Every hour at :%02d", schedule.minute)
        case .daily: text = "Every day at \(time)"
        case .weekly:
            let names = calendar.weekdaySymbols
            text = "Every \(names[(schedule.weekday - 1) % 7]) at \(time)"
        case .whenConnected: text = "When \(destinationName) is connected"
        }
        if schedule.beforeSleep { text += ", and before the Mac sleeps" }
        return text
    }

    public static func timeString(hour: Int, minute: Int) -> String {
        var components = DateComponents()
        components.hour = hour
        components.minute = minute
        let date = Calendar.current.date(from: components) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}
