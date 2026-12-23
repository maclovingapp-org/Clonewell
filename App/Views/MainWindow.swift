import ClonewellCore
import SwiftUI

/// The ledger: the index of backups on the left, the open page on the right.
struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            IndexColumn()
                .frame(width: Space.index)
            Rectangle().fill(Palette.rule).frame(width: Stroke.hairline)
            PageArea()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
        .frame(minWidth: 860, minHeight: 560)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(item: $model.preflight) { preflight in
            PreflightSheet(preflight: preflight)
        }
        .sheet(item: $model.editor) { draft in
            TaskEditor(draft: draft)
        }
        .sheet(item: $model.runDetail) { record in
            RunDetailSheet(record: record)
        }
        .sheet(item: Binding(get: { model.restoreTask.map(RestoreTarget.init) }, set: { model.restoreTask = $0?.id })) { target in
            RestoreSheet(taskID: target.id)
        }
        .alert("Clonewell", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { model.confirmDelete != nil },
                                                             set: { if !$0 { model.confirmDelete = nil } })) {
            Button("Delete Task", role: .destructive) {
                if let id = model.confirmDelete { Task { await model.delete(id) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The copy on the destination disk stays where it is. Only the task and its history are removed.")
        }
        .onAppear { MainWindowOpener.action = openWindow }
        .task {
            // Notice when macOS approves the helper.
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                await model.connectToHelperIfReady()
                await model.refresh()
            }
        }
    }

    private var deleteTitle: String {
        "Delete \(model.confirmDelete.flatMap { model.task($0)?.name } ?? "this task")?"
    }
}

struct RestoreTarget: Identifiable {
    let id: UUID
}

extension Preflight: @retroactive Identifiable {
    public var id: UUID { taskID }
}


// MARK: Index column

struct IndexColumn: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Room for the window buttons.
            Color.clear.frame(height: 40)
            HStack(alignment: .firstTextBaseline) {
                Text("Backups")
                    .type(.heading)
                    .foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                GlyphButton(glyph: .plus, label: "New Task") { model.editor = TaskDraft() }
            }
            .padding(.horizontal, Space.l)
            .padding(.bottom, Space.s)
            Rule(strong: true).padding(.horizontal, Space.l)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if model.tasks.isEmpty && model.loaded {
                        Text("No backups yet.")
                            .type(.callout)
                            .foregroundStyle(Palette.ink3)
                            .padding(.horizontal, Space.l)
                            .padding(.vertical, Space.m)
                    }
                    ForEach(model.tasks) { task in
                        IndexEntry(task: task, status: model.statuses[task.id], selected: model.selection == .task(task.id)) {
                            model.selection = .task(task.id)
                        }
                    }

                    Text("Restore")
                        .type(.heading)
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, Space.l)
                        .padding(.top, Space.xl)
                        .padding(.bottom, Space.s)
                        .accessibilityAddTraits(.isHeader)
                    Rule(strong: true).padding(.horizontal, Space.l)
                    ToolEntry(title: "Restore a whole Mac", detail: "With Migration Assistant", glyph: .guide,
                              selected: model.selection == .wholeMac) { model.selection = .wholeMac }
                    ToolEntry(title: "Startable copy", detail: "Advanced", glyph: .startable,
                              selected: model.selection == .startable) { model.selection = .startable }
                }
            }
            .scrollIndicators(.automatic)

            Spacer(minLength: 0)
            HelperFootnote()
        }
        .background(Palette.shade)
    }
}

/// One backup in the index: a mark, its name, and one line of state.
struct IndexEntry: View {
    let task: BackupTask
    let status: TaskStatus?
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                StateMark(status: status, paused: task.isPaused)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.name)
                        .type(selected ? .bodyStrong : .body)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(IndexEntry.line(task: task, status: status))
                        .type(.caption)
                        .foregroundStyle(Palette.ink3)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.s + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Palette.selected : (hovering ? Palette.selected.opacity(0.5) : .clear))
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(Palette.accent).frame(width: 3) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(task.name)
        .accessibilityValue(IndexEntry.line(task: task, status: status))
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    static func line(task: BackupTask, status: TaskStatus?) -> String {
        if let running = status?.running { return Phrases.runningShort(running) }
        if task.isPaused { return "Paused" }
        if let last = status?.lastRun, last.outcome.isFailure { return "Last copy didn't finish" }
        if status?.waitingForDestination == true { return "Waiting for \(task.destination.displayName)" }
        if let last = status?.lastRun, last.outcome == .finishedWithProblems {
            return "Copied \(Phrases.relative(last.startedAt)), with problems"
        }
        if let success = status?.lastSuccess { return "Copied \(Phrases.relative(success))" }
        return "Not copied yet"
    }
}

/// The state mark beside an index entry: shape first, colour second.
struct StateMark: View {
    let status: TaskStatus?
    let paused: Bool

    var body: some View {
        Group {
            if status?.running != nil {
                Glyph(.dot, size: 12).foregroundStyle(Palette.accent)
            } else if paused {
                Glyph(.pause, size: 12).foregroundStyle(Palette.ink3)
            } else if let last = status?.lastRun, last.outcome.isFailure || last.outcome == .finishedWithProblems {
                Glyph(.notice, size: 12).foregroundStyle(Palette.accent)
            } else if status?.lastSuccess != nil {
                Glyph(.check, size: 12).foregroundStyle(Palette.ink2)
            } else {
                Glyph(.ring, size: 12).foregroundStyle(Palette.ink3)
            }
        }
        .frame(width: 12, height: 12)
    }
}

struct ToolEntry: View {
    let title: String
    let detail: String
    let glyph: GlyphName
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                Glyph(glyph, size: 14).foregroundStyle(Palette.ink2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).type(selected ? .bodyStrong : .body).foregroundStyle(Palette.ink)
                    Text(detail).type(.caption).foregroundStyle(Palette.ink3)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.s + 2)
            .background(selected ? Palette.selected : (hovering ? Palette.selected.opacity(0.5) : .clear))
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(Palette.accent).frame(width: 3) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// The helper's state at the foot of the index, linking to Settings.
struct HelperFootnote: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if model.hostKind != .sample {
            Button {
                openSettings()
            } label: {
                HStack(spacing: Space.s) {
                    Glyph(.helper, size: 14).foregroundStyle(model.isLimited ? Palette.accent : Palette.ink2)
                    Text(text).type(.caption).foregroundStyle(Palette.ink2).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(Space.l)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open Settings")
        }
    }

    private var text: String {
        switch model.helperState {
        case .installed where !model.isLimited: "Helper installed"
        case .needsApproval: "Helper waiting for approval"
        default: "Helper not installed. Copies use your own access."
        }
    }
}

// MARK: Page area

struct PageArea: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.selection {
            case .task(let id):
                if let task = model.task(id) { TaskPage(task: task) } else { EmptyPage() }
            case .wholeMac:
                WholeMacGuide()
            case .startable:
                StartableCopyPage()
            case nil:
                EmptyPage()
            }
        }
        .background(Palette.page)
    }
}

/// No task chosen (or none made yet).
struct EmptyPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LedgerPage {
            VStack(alignment: .leading, spacing: Space.m) {
                Color.clear.frame(height: Space.page)
                Text(model.tasks.isEmpty ? "Make your first copy" : "Choose a backup")
                    .type(.display)
                    .accessibilityAddTraits(.isHeader)
                DoubleRule()
                if model.loaded && model.tasks.isEmpty {
                    Text("A task copies a disk or a folder to another disk, then keeps the copy up to date. Before anything is written, Clonewell shows what it will copy, replace and remove.")
                        .type(.body)
                        .foregroundStyle(Palette.ink2)
                        .frame(maxWidth: 520, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        model.editor = TaskDraft()
                    } label: {
                        GlyphLabel(title: "New Task", glyph: .plus)
                    }
                    .buttonStyle(LedgerButtonStyle(kind: .primary))
                    .padding(.top, Space.s)
                } else if model.loaded {
                    Text("Pick a backup in the index to see its history, archives and disk.")
                        .type(.body)
                        .foregroundStyle(Palette.ink2)
                }
            }
        } margin: {
            EmptyView()
        }
    }
}

/// The page layout: a date margin, the oxblood rule, and the entries.
struct LedgerPage<Content: View, Margin: View>: View {
    @ViewBuilder let content: () -> Content
    @ViewBuilder let margin: () -> Margin

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 0) {
                // A fixed column, even when the margin is empty.
                Color.clear
                    .frame(width: Space.margin - Space.m, height: 1)
                    .overlay(alignment: .topTrailing) { margin().fixedSize() }
                    .padding(.trailing, Space.m)
                Color.clear.frame(width: Stroke.marginRule, height: 1)
                content()
                    .padding(.leading, Space.xl)
                    .padding(.trailing, Space.page)
                    .padding(.bottom, Space.page)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(alignment: .leading) {
            MarginRule().padding(.leading, Space.margin)
        }
    }
}

extension View {
    /// Places a view in the page's date margin, right-aligned against the oxblood rule, without
    /// taking space in the entry column.
    func inMargin() -> some View {
        frame(width: Space.margin - Space.m, alignment: .trailing)
            .padding(.trailing, Space.m + Space.xl)
            .padding(.leading, -(Space.margin + Space.xl))
    }
}
