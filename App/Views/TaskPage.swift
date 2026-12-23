import ClonewellCore
import SwiftUI

/// One backup's page: its heading, facts, and its history, archives and disk.
struct TaskPage: View {
    let task: BackupTask
    @Environment(AppModel.self) private var model
    @Environment(\.initialTaskSection) private var initialSection
    @State private var section: Section = .history

    enum Section: Hashable { case history, archives, disk }

    private var status: TaskStatus? { model.statuses[task.id] }
    private var running: RunProgress? { status?.running }

    var body: some View {
        LedgerPage {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: Space.page)
                if model.isLimited { limitedNotice.padding(.bottom, Space.l) }
                header
                DoubleRule().padding(.top, Space.l)
                facts
                Rule()
                LedgerTabs(options: [(Section.history, "History"), (.archives, "Archives"), (.disk, "Disk")], selection: $section)
                    .padding(.top, Space.l)
                    .padding(.bottom, Space.s)
                switch section {
                case .history: HistoryLedger(task: task)
                case .archives: ArchivesLedger(task: task)
                case .disk: DiskLedger(task: task)
                }
            }
        } margin: {
            VStack(alignment: .trailing, spacing: 2) {
                Color.clear.frame(height: Space.page + (model.isLimited ? 58 : 0))
                Text("Since")
                    .type(.caption)
                    .foregroundStyle(Palette.ink3)
                Text(Phrases.marginDay(task.createdAt))
                    .type(.margin)
                    .foregroundStyle(Palette.ink3)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Task made \(task.createdAt.formatted(date: .long, time: .omitted))")
        }
        .task(id: task.id) { await model.loadHistory(task.id) }
        .onAppear { if let initialSection { section = initialSection } }
        .onDisappear {
            let id = task.id
            Task { _ = await model.host.send(.endBrowse(id)) }
        }
    }

    private var limitedNotice: some View {
        NoticeLine(glyph: .helper,
                   text: "Clonewell is copying with your own access. Install the helper so it can read every file, freeze the source and copy while Clonewell is closed.",
                   actionTitle: model.helperState == .needsApproval ? "Approve…" : "Install Helper…") {
            if model.helperState == .needsApproval { HelperInstaller.openApproval() } else { model.installHelper() }
        }
        .padding(Space.m)
        .background(RoundedRectangle(cornerRadius: Radius.panel).fill(Palette.paper))
        .overlay(RoundedRectangle(cornerRadius: Radius.panel).strokeBorder(Palette.rule))
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Space.l) {
                headerText.frame(minWidth: 280, alignment: .leading)
                Spacer(minLength: Space.l)
                actions
            }
            VStack(alignment: .leading, spacing: Space.l) {
                headerText
                actions
            }
        }
    }

    private var headerText: some View {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(task.name)
                    .type(.display)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: Space.s) {
                    Glyph(task.source.kind == .folder ? .folder : .disk, size: 14).foregroundStyle(Palette.ink2)
                    Text(task.source.displayName).type(.body)
                    Text("to").type(.body).foregroundStyle(Palette.ink3)
                    Glyph(task.destination.kind == .diskImage ? .image : (task.destination.kind == .folder ? .folder : .disk), size: 14)
                        .foregroundStyle(Palette.ink2)
                    Text(task.destination.displayName).type(.body)
                }
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Palette.ink)
                .accessibilityElement(children: .combine)
                Text(statusSentence)
                    .type(.body)
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
    }

    private var statusSentence: String {
        if let running { return Phrases.phase(running.phase) + " now." }
        var parts: [String] = []
        if status?.waitingForDestination == true, !task.isPaused {
            if let success = status?.lastSuccess { parts.append("Last copied \(Phrases.relative(success)).") }
            parts.append("A copy is due. It starts when \(task.destination.displayName) is connected.")
            return parts.joined(separator: " ")
        }
        if let last = status?.lastRun, last.outcome.isFailure {
            parts.append("The last copy didn't finish: \(PlainLanguage.summary(last))")
        } else if let success = status?.lastSuccess {
            parts.append("Last copied \(Phrases.relative(success)).")
        } else {
            parts.append("Not copied yet.")
        }
        if task.isPaused {
            parts.append("The schedule is paused.")
        } else if let next = status?.nextRun {
            parts.append("Next copy \(Phrases.upcoming(next)).")
        }
        return parts.joined(separator: " ")
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: Space.s) {
            if running != nil {
                Button {
                    Task { await model.cancel(task.id) }
                } label: { GlyphLabel(title: "Stop", glyph: .stop) }
                .buttonStyle(LedgerButtonStyle(kind: .secondary))
                .keyboardShortcut(".", modifiers: .command)
            } else {
                Button {
                    model.restoreTask = task.id
                } label: { GlyphLabel(title: "Restore…", glyph: .restore) }
                .buttonStyle(LedgerButtonStyle(kind: .secondary))
                LedgerMenu(title: "More", glyph: .more) {
                    Button("Verify Copy") { Task { await model.verify(task.id) } }
                    Button("Edit Task…") { model.editor = TaskDraft(task) }
                    if task.schedule.frequency != .manual {
                        Button(task.isPaused ? "Resume Schedule" : "Pause Schedule") {
                            Task { await model.setPaused(task.id, !task.isPaused) }
                        }
                    }
                    Divider()
                    Button("Delete Task…") { model.confirmDelete = task.id }
                }
                Button {
                    Task { await model.copyNow(task.id) }
                } label: {
                    GlyphLabel(title: model.preflightLoading == task.id ? "Checking…" : "Copy Now", glyph: .copy)
                }
                .buttonStyle(LedgerButtonStyle(kind: .primary))
                .disabled(model.preflightLoading != nil)
                .help("Show what will change, then copy")
            }
        }
        .fixedSize()
    }

    private var facts: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Space.xl) { factCells }
            VStack(alignment: .leading, spacing: Space.s) { factCells }
        }
        .padding(.vertical, Space.m)
    }

    @ViewBuilder private var factCells: some View {
        Fact(label: "Schedule", value: PlainLanguage.schedule(task.schedule, destinationName: task.destination.displayName))
        Fact(label: "Checks", value: verifyText)
        Fact(label: "Old versions", value: archiveText)
        Fact(label: "Destination", value: status?.destinationConnected == true ? "Connected" : "Not connected")
    }

    private var verifyText: String {
        switch task.options.verifyAfterCopy {
        case .none: "Not verified after copying"
        case .copiedFiles: "Copied files verified"
        case .everything: "Every file verified"
        }
    }

    private var archiveText: String {
        guard task.options.archive.keepArchives else { return "Not kept" }
        if let days = task.options.archive.maximumAgeDays { return "Kept up to \(days) days" }
        return "Kept until space is needed"
    }
}

struct Fact: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).type(.caption).foregroundStyle(Palette.ink3)
            Text(value).type(.callout).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: History

struct HistoryLedger: View {
    let task: BackupTask
    @Environment(AppModel.self) private var model

    private var records: [RunRecord] { model.history[task.id] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let running = model.statuses[task.id]?.running {
                RunningEntry(progress: running, task: task)
                Rule()
            }
            let finished = records.filter { $0.outcome != .running }
            if finished.isEmpty && model.statuses[task.id]?.running == nil {
                Text("Nothing in the history yet. Copy Now shows what the first copy will do before it starts.")
                    .type(.body)
                    .foregroundStyle(Palette.ink2)
                    .padding(.vertical, Space.l)
            }
            ForEach(finished.prefix(200)) { record in
                HistoryEntry(record: record) { model.runDetail = record }
                Rule()
            }
        }
    }
}

/// The run in progress: phase, measured progress and a way to stop.
struct RunningEntry: View {
    let progress: RunProgress
    let task: BackupTask
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(Phrases.phase(progress.phase))
                    .type(.bodyStrong)
                    .foregroundStyle(Palette.accent)
                Text("since \(Phrases.marginTime(progress.startedAt))")
                    .type(.caption)
                    .foregroundStyle(Palette.ink3)
                Spacer()
                Button("Stop") { Task { await model.cancel(task.id) } }
                    .buttonStyle(LedgerButtonStyle(kind: .quiet))
            }
            LedgerProgress(fraction: progress.fraction)
            Text(Phrases.runningDetail(progress))
                .type(.callout)
                .foregroundStyle(Palette.ink2)
        }
        .padding(.vertical, Space.m)
        .padding(.horizontal, Space.m)
        .background(Palette.accentWash)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(Phrases.phase(progress.phase)) \(task.name)")
    }
}

/// One finished run, set as a ledger entry. The date sits in the page's margin.
struct HistoryEntry: View {
    let record: RunRecord
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Phrases.marginDay(record.startedAt)).type(.margin)
                    Text(Phrases.marginTime(record.startedAt)).type(.margin)
                }
                .foregroundStyle(Palette.ink3)
                .inMargin()
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Text(Phrases.kind(record)).type(.bodyStrong).foregroundStyle(Palette.ink)
                        if let word = Phrases.outcomeWord(record.outcome) {
                            Text(word)
                                .type(.callout)
                                .foregroundStyle(record.outcome.isFailure || record.outcome == .finishedWithProblems
                                                 ? Palette.accent : Palette.ink2)
                        }
                        Spacer()
                        Glyph(.chevronRight, size: 10).foregroundStyle(hovering ? Palette.ink2 : Palette.rule)
                    }
                    Text(PlainLanguage.summary(record))
                        .type(.body)
                        .foregroundStyle(Palette.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    let facts = Phrases.facts(record)
                    if !facts.isEmpty {
                        Text(facts).type(.caption).foregroundStyle(Palette.ink3)
                    }
                }
            }
            .padding(.vertical, Space.m)
            .background(hovering ? Palette.selected.opacity(0.35) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows the run's details")
    }
}

// MARK: Archives

struct ArchivesLedger: View {
    let task: BackupTask
    @Environment(AppModel.self) private var model
    @State private var archives: [ArchiveInfo]?
    @State private var unavailable = false
    @State private var pruning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(ruleSentence)
                .type(.callout)
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, Space.m)
            Rule()
            if unavailable {
                Text("\(task.destination.displayName) isn't connected. Connect it to see its archives.")
                    .type(.body).foregroundStyle(Palette.ink2).padding(.vertical, Space.l)
            } else if let archives {
                if archives.isEmpty {
                    Text("No archives yet. When a copy replaces or removes a file, the old version is kept here.")
                        .type(.body).foregroundStyle(Palette.ink2).padding(.vertical, Space.l)
                }
                ForEach(archives) { archive in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(Phrases.marginDay(archive.date)).type(.margin)
                            Text(Phrases.marginTime(archive.date)).type(.margin)
                        }
                        .foregroundStyle(Palette.ink3)
                        .inMargin()
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Old versions from the copy of \(archive.date.formatted(date: .abbreviated, time: .shortened))")
                                .type(.body)
                            Text(PlainLanguage.bytes(archive.bytes)).type(.caption).foregroundStyle(Palette.ink3)
                        }
                        Spacer()
                        Button("Browse…") { model.restoreTask = task.id; RestoreSheet.initialArchive = archive.name }
                            .buttonStyle(LedgerButtonStyle(kind: .secondary, compact: true))
                    }
                    .padding(.vertical, Space.m)
                    .accessibilityElement(children: .combine)
                    Rule()
                }
                if !archives.isEmpty {
                    HStack {
                        LedgerMenu(title: pruning ? "Pruning…" : "Prune Now", glyph: .trash) {
                            Button("Remove Archives Older Than 30 Days") { prune(30) }
                            Button("Remove Archives Older Than 90 Days") { prune(90) }
                            Divider()
                            Button("Remove Every Archive") { prune(nil) }
                        }
                        .disabled(pruning || model.statuses[task.id]?.running != nil)
                        Spacer()
                        Text("Total \(PlainLanguage.bytes(archives.reduce(0) { $0 + $1.bytes }))")
                            .type(.caption).foregroundStyle(Palette.ink3)
                    }
                    .padding(.top, Space.l)
                }
            } else {
                HStack(spacing: Space.s) {
                    LedgerProgress(fraction: nil).frame(width: 120)
                    Text("Reading the archives…").type(.callout).foregroundStyle(Palette.ink2)
                }
                .padding(.vertical, Space.l)
            }
        }
        .task(id: task.id) { await load() }
    }

    private var ruleSentence: String {
        guard task.options.archive.keepArchives else {
            return "This task doesn't keep old versions: replaced and removed files are deleted from the copy."
        }
        var text = "When a copy replaces or removes a file, the old version moves to a dated archive on \(task.destination.displayName). Archives are kept until a copy needs the space, oldest first"
        if let days = task.options.archive.maximumAgeDays { text += ", and for at most \(days) days" }
        return text + "."
    }

    private func load() async {
        archives = nil
        unavailable = false
        if let list = await model.archives(task.id) { archives = list } else { unavailable = true }
    }

    private func prune(_ days: Int?) {
        pruning = true
        let id = self.task.id
        Task {
            await model.prune(id, olderThanDays: days)
            await load()
            pruning = false
        }
    }
}

// MARK: Disk

struct DiskLedger: View {
    let task: BackupTask
    @Environment(AppModel.self) private var model
    @State private var report: HealthReport?
    @State private var error: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("A health check reads what the disk reports about itself, checks its file system without changing it, and times a test write and read.")
                    .type(.callout)
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.l)
                Button {
                    check()
                } label: { GlyphLabel(title: checking ? "Checking…" : "Check Disk", glyph: .health) }
                .buttonStyle(LedgerButtonStyle(kind: .secondary))
                .disabled(checking || model.statuses[task.id]?.running != nil)
            }
            .padding(.vertical, Space.m)
            Rule()
            if checking {
                HStack(spacing: Space.s) {
                    LedgerProgress(fraction: nil).frame(width: 120)
                    Text("Checking \(task.destination.displayName)… this takes up to a minute.")
                        .type(.callout).foregroundStyle(Palette.ink2)
                }
                .padding(.vertical, Space.l)
            } else if let error {
                NoticeLine(glyph: .notice, text: error, emphasis: true).padding(.vertical, Space.l)
            } else if let report {
                if let volume = report.volume {
                    ReportLine(title: "Disk", value: volume.plainDescription, level: .good)
                    ReportLine(title: "Format", value: volume.fileSystem.uppercased() + (volume.isEncrypted ? ", encrypted" : ", not encrypted"),
                               level: .good)
                }
                ForEach(report.lines) { line in
                    ReportLine(title: line.title, value: line.value, level: line.level)
                }
                Text("Checked \(Phrases.relative(report.checkedAt)).")
                    .type(.caption).foregroundStyle(Palette.ink3).padding(.top, Space.m)
            } else {
                Text("Not checked yet in this session.")
                    .type(.body).foregroundStyle(Palette.ink2).padding(.vertical, Space.l)
            }
        }
    }

    private func check() {
        checking = true
        error = nil
        let id = self.task.id
        Task {
            switch await model.health(id) {
            case .success(let value): report = value
            case .failure(let failure): error = failure.message
            }
            checking = false
        }
    }
}

struct ReportLine: View {
    let title: String
    let value: String
    let level: HealthReport.Line.Level

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                Glyph(level == .good ? .check : (level == .notice ? .info : .notice), size: 13)
                    .foregroundStyle(level == .problem ? Palette.accent : Palette.ink2)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                Text(title).type(.bodyStrong).frame(width: 130, alignment: .leading)
                Text(value)
                    .type(.body)
                    .foregroundStyle(level == .problem ? Palette.accent : Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, Space.s + 2)
            Rule()
        }
        .accessibilityElement(children: .combine)
    }
}
