import AppKit
import ClonewellCore
import SwiftUI

/// Browse the copy and its archives, and put files and folders back.
struct RestoreSheet: View {
    /// Set before opening to start in an archive.
    static var initialArchive: String?

    let taskID: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var archive: String?
    @State private var archives: [ArchiveInfo] = []
    @State private var path = ""
    @State private var items: [BrowseItem] = []
    @State private var selection: Set<String> = []
    @State private var loading = true
    @State private var error: String?
    @State private var result: String?
    @State private var confirmPutBack = false
    @State private var working = false

    private var task: BackupTask? { model.task(taskID) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("Restore from \(task?.name ?? "the copy")").type(.title).accessibilityAddTraits(.isHeader)
                    Text("Choose files or folders in the copy, or in an older version from an archive, then put them back.")
                        .type(.callout).foregroundStyle(Palette.ink2)
                }
                Spacer()
            }
            .padding([.horizontal, .top], Space.xl)
            DoubleRule().padding(.horizontal, Space.xl).padding(.top, Space.m)

            HStack(spacing: 0) {
                sources
                    .frame(width: 210)
                    .background(Palette.shade)
                Rectangle().fill(Palette.rule).frame(width: 1)
                browser
            }
            .frame(minHeight: 340)

            Rule()
            HStack(spacing: Space.s) {
                Text(footnote).type(.callout).foregroundStyle(result == nil ? Palette.ink2 : Palette.ink).lineLimit(2)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(LedgerButtonStyle(kind: .secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Restore To…", action: restoreTo)
                    .buttonStyle(LedgerButtonStyle(kind: .secondary))
                    .disabled(selection.isEmpty || working)
                Button("Put Back") { confirmPutBack = true }
                    .buttonStyle(LedgerButtonStyle(kind: .primary))
                    .disabled(selection.isEmpty || working || task == nil)
                    .help("Put the selected items back where they were on \(task?.source.displayName ?? "the source")")
            }
            .padding(.horizontal, Space.xl)
            .padding(.vertical, Space.l)
        }
        .frame(width: 860, height: 600)
        .background(Palette.page)
        .foregroundStyle(Palette.ink)
        .confirmationDialog("Put back \(PlainLanguage.items(selection.count, "item"))?", isPresented: $confirmPutBack) {
            Button("Put Back") { putBack() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each item goes back to its folder on \(task?.source.displayName ?? "the source"). Anything already there with the same name is kept, renamed \"before restore\".")
        }
        .onDisappear {
            let id = taskID
            Task { _ = await model.host.send(.endBrowse(id)) }
        }
        .task {
            archive = Self.initialArchive
            Self.initialArchive = nil
            if let list = await model.archives(taskID) { archives = list }
            await load()
        }
    }

    private var footnote: String {
        if let result { return result }
        if selection.isEmpty { return "Nothing selected." }
        return "\(PlainLanguage.items(selection.count, "item")) selected."
    }

    // MARK: Columns

    private var sources: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SourceRow(title: "The copy", detail: "As of the last copy", selected: archive == nil) { open(archive: nil) }
                Text("Archives")
                    .type(.caption)
                    .foregroundStyle(Palette.ink3)
                    .padding(.horizontal, Space.m)
                    .padding(.top, Space.l)
                    .padding(.bottom, Space.xs)
                if archives.isEmpty {
                    Text("None yet").type(.caption).foregroundStyle(Palette.ink3).padding(.horizontal, Space.m)
                }
                ForEach(archives) { entry in
                    SourceRow(title: entry.date.formatted(date: .abbreviated, time: .shortened),
                              detail: "Old versions, \(PlainLanguage.bytes(entry.bytes))",
                              selected: archive == entry.name) { open(archive: entry.name) }
                }
            }
            .padding(.vertical, Space.s)
        }
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Where we are.
            HStack(spacing: Space.xs) {
                Button(archive == nil ? "Copy" : "Archive") { navigate("") }
                    .buttonStyle(LedgerButtonStyle(kind: .quiet))
                ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                    Glyph(.chevronRight, size: 9).foregroundStyle(Palette.ink3)
                    Button(crumb) { navigate(crumbs.prefix(index + 1).joined(separator: "/")) }
                        .buttonStyle(LedgerButtonStyle(kind: .quiet))
                }
                Spacer()
            }
            .padding(.horizontal, Space.m)
            .frame(height: 34)
            Rule()
            if loading {
                HStack(spacing: Space.s) {
                    LedgerProgress(fraction: nil).frame(width: 120)
                    Text("Reading the copy…").type(.callout).foregroundStyle(Palette.ink2)
                }
                .padding(Space.l)
                Spacer()
            } else if let error {
                NoticeLine(glyph: .notice, text: error, emphasis: true).padding(Space.l)
                Spacer()
            } else if items.isEmpty {
                Text("This folder is empty.").type(.callout).foregroundStyle(Palette.ink2).padding(Space.l)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            BrowseRow(item: item, selected: selection.contains(item.path)) {
                                if selection.contains(item.path) { selection.remove(item.path) } else { selection.insert(item.path) }
                            } open: {
                                navigate(item.path)
                            }
                            Rule()
                        }
                    }
                }
            }
        }
    }

    private var crumbs: [String] { path.split(separator: "/").map(String.init) }

    // MARK: Actions

    private func open(archive: String?) {
        self.archive = archive
        selection = []
        path = ""
        Task { await load() }
    }

    private func navigate(_ newPath: String) {
        path = newPath
        Task { await load() }
    }

    private func load() async {
        loading = true
        error = nil
        let response = await model.host.send(.browse(taskID: taskID, archive: archive, path: path))
        if case .browse(let list) = response { items = list } else { error = response.failureMessage; items = [] }
        loading = false
    }

    private func restoreTo() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Restore Here"
        panel.message = "Choose where to put the restored items."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run(groups: [url.path: Array(selection)], replace: false)
    }

    private func putBack() {
        guard let task else { return }
        let root = task.source.path
        var groups: [String: [String]] = [:]
        for item in selection {
            let parent = (item as NSString).deletingLastPathComponent
            groups[parent.isEmpty ? root : (root as NSString).appendingPathComponent(parent), default: []].append(item)
        }
        run(groups: groups, replace: true)
    }

    private func run(groups: [String: [String]], replace: Bool) {
        working = true
        result = nil
        Task {
            var restored = 0
            var problems: [String] = []
            for (target, paths) in groups {
                let response = await model.host.send(.restore(taskID: taskID, archive: archive, items: paths, to: target,
                                                              replaceExisting: replace))
                if case .restored(let outcome) = response {
                    restored += outcome.restored.count
                    problems += outcome.problems.map { "\($0.path): \($0.message)" }
                } else if let failure = response.failureMessage {
                    problems.append(failure)
                }
            }
            result = problems.isEmpty
                ? "Restored \(PlainLanguage.items(restored, "item"))."
                : "Restored \(PlainLanguage.items(restored, "item")). \(problems.first ?? "")"
            selection = []
            working = false
            await model.refresh()
        }
    }
}

struct SourceRow: View {
    let title: String
    let detail: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).type(selected ? .bodyStrong : .body).foregroundStyle(Palette.ink)
                Text(detail).type(.caption).foregroundStyle(Palette.ink3)
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Palette.selected : .clear)
            .overlay(alignment: .leading) { if selected { Rectangle().fill(Palette.accent).frame(width: 3) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct BrowseRow: View {
    let item: BrowseItem
    let selected: Bool
    let toggle: () -> Void
    let open: () -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            Toggle(isOn: Binding(get: { selected }, set: { _ in toggle() })) { EmptyView() }
                .toggleStyle(LedgerToggleStyle())
                .accessibilityLabel("Select \(item.name)")
            Glyph(item.type == .directory ? .folder : (item.type == .symlink ? .chevronRight : .page), size: 14)
                .foregroundStyle(Palette.ink2)
            Text(item.name.replacingOccurrences(of: "\n", with: "↵"))
                .type(.body)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Space.s)
            Text(item.type == .directory ? "Folder" : PlainLanguage.bytes(item.size))
                .type(.caption).foregroundStyle(Palette.ink3)
                .frame(width: 80, alignment: .trailing)
            Text(item.modified.formatted(date: .abbreviated, time: .shortened))
                .type(.caption).foregroundStyle(Palette.ink3)
                .frame(width: 140, alignment: .trailing)
            if item.type == .directory {
                GlyphButton(glyph: .chevronRight, label: "Open \(item.name)", action: open)
            } else {
                Color.clear.frame(width: 26, height: 26)
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.xs)
        .background(selected ? Palette.selected.opacity(0.6) : .clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if item.type == .directory { open() } }
        .onTapGesture { toggle() }
    }
}
