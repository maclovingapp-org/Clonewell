import ClonewellCore
import SwiftUI

/// A sheet in the ledger look: a heading, a double rule, content, and buttons on the right.
struct LedgerSheet<Content: View, Buttons: View>: View {
    let title: String
    var subtitle: String? = nil
    var width: CGFloat = 620
    @ViewBuilder let content: () -> Content
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).type(.title).accessibilityAddTraits(.isHeader)
                if let subtitle { Text(subtitle).type(.callout).foregroundStyle(Palette.ink2) }
            }
            .padding(.horizontal, Space.xl)
            .padding(.top, Space.xl)
            DoubleRule().padding(.horizontal, Space.xl).padding(.top, Space.m)
            ScrollView {
                content()
                    .padding(.horizontal, Space.xl)
                    .padding(.vertical, Space.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rule()
            HStack(spacing: Space.s) {
                Spacer()
                buttons()
            }
            .padding(.horizontal, Space.xl)
            .padding(.vertical, Space.l)
        }
        .frame(width: width)
        .frame(minHeight: 320, idealHeight: 560, maxHeight: 760)
        .background(Palette.page)
        .foregroundStyle(Palette.ink)
    }
}

// MARK: Before copying

/// What will happen, before anything is written: the checks on both disks, then the plan.
struct PreflightSheet: View {
    let preflight: Preflight
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var acknowledged = false

    private var task: BackupTask? { model.task(preflight.taskID) }

    var body: some View {
        LedgerSheet(title: "Before copying \(task?.name ?? "")",
                    subtitle: "Nothing has been written yet. Check the disk and what will change, then start.") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(preflight.checks) { check in
                    CheckLine(check: check)
                    Rule()
                }
                if let plan = preflight.plan {
                    Text("What will change")
                        .type(.heading)
                        .padding(.top, Space.xl)
                        .accessibilityAddTraits(.isHeader)
                    Text(PlainLanguage.changes(plan.counts, planned: true))
                        .type(.body)
                        .padding(.top, Space.xs)
                        .fixedSize(horizontal: false, vertical: true)
                    if plan.counts.replaced + plan.counts.removed > 0 && task?.options.archive.keepArchives == true {
                        Text("Replaced and removed items move to a dated archive on the destination, so their old versions stay restorable.")
                            .type(.callout)
                            .foregroundStyle(Palette.ink2)
                            .padding(.top, Space.xs)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    PathList(title: "Replaced", total: plan.counts.replaced, paths: plan.changes.replaced)
                    PathList(title: "Removed", total: plan.counts.removed, paths: plan.changes.removed)
                    PathList(title: "New", total: plan.counts.copied, paths: plan.changes.copied)
                }
                if preflight.needsAcknowledgement {
                    Toggle("I checked: this is the disk I want to copy to.", isOn: $acknowledged)
                        .toggleStyle(LedgerToggleStyle())
                        .padding(.top, Space.l)
                }
            }
        } buttons: {
            Button("Cancel") { dismiss() }
                .buttonStyle(LedgerButtonStyle(kind: .secondary))
                .keyboardShortcut(.cancelAction)
            Button("Start Copy") {
                let id = preflight.taskID
                Task { await model.startCopy(id) }
            }
            .buttonStyle(LedgerButtonStyle(kind: .primary))
            .keyboardShortcut(.defaultAction)
            .disabled(!preflight.canStart || (preflight.needsAcknowledgement && !acknowledged))
            .help(preflight.canStart ? "Start the copy" : "Fix the problems listed first")
        }
    }
}

struct CheckLine: View {
    let check: PreflightCheck

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Glyph(glyph, size: 13)
                .foregroundStyle(check.level >= .warning ? Palette.accent : Palette.ink2)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(check.title).type(.bodyStrong).frame(width: 120, alignment: .leading)
            Text(check.detail)
                .type(.body)
                .foregroundStyle(check.level == .blocking ? Palette.accent : Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, Space.s + 2)
        .accessibilityElement(children: .combine)
        .accessibilityValue(levelWord)
    }

    private var glyph: GlyphName {
        switch check.level {
        case .good: .check
        case .notice: .info
        case .warning: .notice
        case .blocking: .cross
        }
    }

    private var levelWord: String {
        switch check.level {
        case .good: "Fine"
        case .notice: "Note"
        case .warning: "Warning"
        case .blocking: "Must be fixed before copying"
        }
    }
}

/// A folded list of paths, set in the typewriter face.
struct PathList: View {
    let title: String
    let total: Int
    let paths: [String]
    @State private var open = false

    var body: some View {
        if total > 0 {
            VStack(alignment: .leading, spacing: Space.xs) {
                Button {
                    open.toggle()
                } label: {
                    HStack(spacing: Space.xs) {
                        Glyph(open ? .chevronDown : .chevronRight, size: 10)
                        Text("\(title) (\(total.formatted()))").type(.bodyStrong)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(open ? "Shown" : "Hidden")
                if open {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(paths.prefix(300), id: \.self) { path in
                            Text(path.replacingOccurrences(of: "\n", with: "↵"))
                                .type(.log)
                                .foregroundStyle(Palette.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        if total > min(paths.count, 300) {
                            Text("and \((total - min(paths.count, 300)).formatted()) more")
                                .type(.caption).foregroundStyle(Palette.ink3)
                        }
                    }
                    .padding(Space.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: Radius.control).fill(Palette.field))
                    .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.rule))
                }
            }
            .padding(.top, Space.m)
        }
    }
}

// MARK: Run details

/// A run's full record: the sentence, the facts, and the log of what changed.
struct RunDetailSheet: View {
    let record: RunRecord
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var changes: RunChanges?

    var body: some View {
        LedgerSheet(title: Phrases.kind(record),
                    subtitle: record.startedAt.formatted(date: .complete, time: .shortened)) {
            VStack(alignment: .leading, spacing: Space.m) {
                if let word = Phrases.outcomeWord(record.outcome) {
                    Text(word).type(.bodyStrong).foregroundStyle(record.outcome.isFailure ? Palette.accent : Palette.ink2)
                }
                Text(PlainLanguage.summary(record)).type(.body).fixedSize(horizontal: false, vertical: true)
                if let note = record.note, record.kind == .copy {
                    Text(note).type(.callout).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                }
                if let note = record.frozenSourceNote {
                    Text(note).type(.callout).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                }
                let facts = Phrases.facts(record)
                if !facts.isEmpty { Text(facts).type(.caption).foregroundStyle(Palette.ink3) }

                LogBlock(lines: logLines)
            }
        } buttons: {
            Button("Done") { dismiss() }
                .buttonStyle(LedgerButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
        }
        .task { changes = await model.changes(record) }
    }

    /// The typewriter log: counts, then every path the run touched.
    private var logLines: [String] {
        var lines: [String] = []
        let c = record.counts
        lines.append("started   \(record.startedAt.formatted(date: .numeric, time: .standard))")
        if let end = record.finishedAt { lines.append("finished  \(end.formatted(date: .numeric, time: .standard))") }
        if record.kind == .copy {
            lines.append("new       \(c.copied)")
            lines.append("replaced  \(c.replaced)")
            lines.append("removed   \(c.removed)")
            lines.append("details   \(c.metadataUpdated)")
            lines.append("unchanged \(c.unchanged)")
            lines.append("written   \(PlainLanguage.bytes(c.bytesCopied))")
            if let archive = record.archiveName { lines.append("archive   \(archive)") }
            for name in record.prunedArchives { lines.append("pruned    \(name)") }
        }
        if let v = record.verification {
            lines.append("verified  \(v.filesChecked) files, \(PlainLanguage.bytes(v.bytesChecked))")
            for path in v.mismatches { lines.append("MISMATCH  \(path)") }
            for path in v.unreadable { lines.append("UNREAD    \(path)") }
        }
        for problem in record.problems { lines.append("PROBLEM   \(problem.path): \(problem.message)") }
        if let changes {
            for path in changes.replaced { lines.append("replace   \(path)") }
            for path in changes.removed { lines.append("remove    \(path)") }
            for path in changes.copied.prefix(500) { lines.append("new       \(path)") }
            for path in changes.metadataUpdated.prefix(200) { lines.append("details   \(path)") }
        }
        return lines.map { $0.replacingOccurrences(of: "\n", with: "↵") }
    }
}

struct LogBlock: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .type(line.hasPrefix("MISMATCH") || line.hasPrefix("PROBLEM") || line.hasPrefix("UNREAD") ? .logStrong : .log)
                    .foregroundStyle(line.hasPrefix("MISMATCH") || line.hasPrefix("PROBLEM") ? Palette.accent : Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .textSelection(.enabled)
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.control).fill(Palette.field))
        .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.rule))
        .accessibilityLabel("Run log")
    }
}
