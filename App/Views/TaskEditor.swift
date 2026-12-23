import AppKit
import ClonewellCore
import SwiftUI

/// A task being made or changed. The destination is never chosen for the person.
struct TaskDraft: Identifiable {
    var id: UUID
    var isNew: Bool
    var name: String
    var source: Endpoint?
    var destination: Endpoint?
    var schedule: Schedule
    var options: TaskOptions
    var createdAt: Date
    var isPaused: Bool

    init() {
        id = UUID()
        isNew = true
        name = ""
        schedule = Schedule(frequency: .daily, minute: 0, hour: 22)
        options = TaskOptions()
        createdAt = Date()
        isPaused = false
    }

    init(_ task: BackupTask) {
        id = task.id
        isNew = false
        name = task.name
        source = task.source
        destination = task.destination
        schedule = task.schedule
        options = task.options
        createdAt = task.createdAt
        isPaused = task.isPaused
    }

    /// Why the task can't be saved yet, or nil.
    var missing: String? {
        if source == nil { return "Choose what to copy." }
        if destination == nil { return "Choose where to copy it." }
        if let source, let destination, source.path == destination.path { return "The source and destination must differ." }
        return nil
    }

    func task() -> BackupTask? {
        guard let source, let destination else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return BackupTask(id: id, name: trimmed.isEmpty ? "\(source.displayName) to \(destination.displayName)" : trimmed,
                          source: source, destination: destination, schedule: schedule, options: options,
                          createdAt: createdAt, isPaused: isPaused)
    }
}

struct TaskEditor: View {
    @State private var draft: TaskDraft
    @Environment(AppModel.self) private var model

    init(draft: TaskDraft) {
        _draft = State(initialValue: draft)
    }
    @Environment(\.dismiss) private var dismiss
    @State private var volumes: [VolumeDescription] = []
    @State private var newExclusion = ""
    @State private var creatingImage = false
    @AppStorage(Notifier.settingKey) private var notifyOnFailure = false

    var body: some View {
        LedgerSheet(title: draft.isNew ? "New task" : "Edit task", width: 680) {
            VStack(alignment: .leading, spacing: Space.l) {
                FormLine(label: "Name") {
                    LedgerField(title: "Name", text: $draft.name, prompt: placeholderName)
                }
                Rule()
                FormLine(label: "Copy", note: sourceNote) {
                    EndpointChoices(volumes: volumes.filter { !$0.isReadOnly || $0.isStartupData },
                                    selection: $draft.source, role: .source,
                                    exclude: draft.destination?.volumeUUID)
                }
                FormLine(label: "To", note: "Clonewell never picks a destination for you. Choose a disk or folder used only for this copy.") {
                    EndpointChoices(volumes: volumes.filter { !$0.isStartupData && !$0.isReadOnly && !$0.isInternal || $0.connection == "Disk image" },
                                    selection: $draft.destination, role: .destination,
                                    exclude: draft.source?.volumeUUID)
                }
                Rule()
                FormLine(label: "When") {
                    VStack(alignment: .leading, spacing: Space.s) {
                        LedgerSegments(options: [(Schedule.Frequency.manual, "Manually"), (.hourly, "Hourly"), (.daily, "Daily"),
                                                 (.weekly, "Weekly"), (.whenConnected, "On connect")],
                                       selection: $draft.schedule.frequency)
                        scheduleDetail
                        Toggle("Also copy when the Mac is about to sleep on its own", isOn: $draft.schedule.beforeSleep)
                            .toggleStyle(LedgerToggleStyle())
                        Text("Missed copies run at the next chance: when the Mac wakes or the disk is connected.")
                            .type(.caption).foregroundStyle(Palette.ink3)
                        if draft.schedule.frequency != .manual {
                            Toggle("Tell me when a copy fails", isOn: Binding(get: { notifyOnFailure }, set: { on in
                                if on { Task { notifyOnFailure = await Notifier.requestPermission() } } else { notifyOnFailure = false }
                            }))
                            .toggleStyle(LedgerToggleStyle())
                        }
                    }
                }
                Rule()
                FormLine(label: "Check") {
                    LedgerSegments(options: [(TaskOptions.VerifyMode.none, "Don't verify"), (.copiedFiles, "Copied files"),
                                             (.everything, "Every file")],
                                   selection: $draft.options.verifyAfterCopy)
                }
                FormLine(label: "Old versions",
                         note: "Replaced and removed files move to a dated archive on the destination. When a copy needs the space, the oldest archives go first.") {
                    VStack(alignment: .leading, spacing: Space.s) {
                        Toggle("Keep old versions in a safety archive", isOn: $draft.options.archive.keepArchives)
                            .toggleStyle(LedgerToggleStyle())
                        if draft.options.archive.keepArchives {
                            LedgerMenu(title: retentionTitle) {
                                Button("Until the space is needed") { draft.options.archive.maximumAgeDays = nil }
                                Button("At most 30 days") { draft.options.archive.maximumAgeDays = 30 }
                                Button("At most 90 days") { draft.options.archive.maximumAgeDays = 90 }
                                Button("At most a year") { draft.options.archive.maximumAgeDays = 365 }
                            }
                        }
                    }
                }
                FormLine(label: "Point in time",
                         note: "A frozen snapshot means files changing during the copy can't mix old and new versions. It needs the helper and an APFS source.") {
                    Toggle("Copy from a frozen snapshot when possible", isOn: $draft.options.useSnapshot)
                        .toggleStyle(LedgerToggleStyle())
                }
                Rule()
                FormLine(label: "Leave out",
                         note: "Caches, swap, Trash and other files Apple leaves out of backups are always skipped. Add folders or patterns like *.tmp.") {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        ForEach(draft.options.extraExclusions, id: \.self) { pattern in
                            HStack {
                                Text(pattern).type(.log)
                                Spacer()
                                GlyphButton(glyph: .cross, label: "Remove \(pattern)") {
                                    draft.options.extraExclusions.removeAll { $0 == pattern }
                                }
                            }
                        }
                        HStack(spacing: Space.s) {
                            LedgerField(title: "Path or pattern", text: $newExclusion, prompt: "Users/me/Movies or *.tmp")
                                .onSubmit(addExclusion)
                            Button("Add", action: addExclusion)
                                .buttonStyle(LedgerButtonStyle(kind: .secondary, compact: true))
                                .disabled(newExclusion.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
            }
        } buttons: {
            if let missing = draft.missing {
                Text(missing).type(.callout).foregroundStyle(Palette.ink2)
            }
            Button("Cancel") { dismiss() }
                .buttonStyle(LedgerButtonStyle(kind: .secondary))
                .keyboardShortcut(.cancelAction)
            Button(draft.isNew ? "Save Task" : "Save Changes") {
                guard let task = draft.task() else { return }
                Task {
                    await model.save(task)
                    dismiss()
                }
            }
            .buttonStyle(LedgerButtonStyle(kind: .primary))
            .keyboardShortcut(.defaultAction)
            .disabled(draft.missing != nil)
        }
        .task { volumes = await model.volumes() }
    }

    private var placeholderName: String {
        if let source = draft.source, let destination = draft.destination { return "\(source.displayName) to \(destination.displayName)" }
        return "My Mac"
    }

    private var sourceNote: String? {
        guard let source = draft.source else { return nil }
        if source.path == Disks.startupDataPath {
            return "Everything that is yours: accounts, apps, settings and files. Restore it with Migration Assistant or file by file."
        }
        return nil
    }

    private var retentionTitle: String {
        switch draft.options.archive.maximumAgeDays {
        case nil: "Until the space is needed"
        case 365?: "At most a year"
        case let days?: "At most \(days) days"
        }
    }

    @ViewBuilder private var scheduleDetail: some View {
        switch draft.schedule.frequency {
        case .hourly:
            HStack(spacing: Space.s) {
                Text("At minute").type(.callout).foregroundStyle(Palette.ink2)
                LedgerMenu(title: String(format: ":%02d", draft.schedule.minute)) {
                    ForEach(Array(stride(from: 0, to: 60, by: 5)), id: \.self) { m in
                        Button(String(format: ":%02d", m)) { draft.schedule.minute = m }
                    }
                }
            }
        case .daily, .weekly:
            HStack(spacing: Space.s) {
                if draft.schedule.frequency == .weekly {
                    Text("On").type(.callout).foregroundStyle(Palette.ink2)
                    LedgerMenu(title: Calendar.current.weekdaySymbols[draft.schedule.weekday - 1]) {
                        ForEach(1...7, id: \.self) { day in
                            Button(Calendar.current.weekdaySymbols[day - 1]) { draft.schedule.weekday = day }
                        }
                    }
                }
                Text("At").type(.callout).foregroundStyle(Palette.ink2)
                LedgerMenu(title: String(format: "%02d", draft.schedule.hour)) {
                    ForEach(0..<24, id: \.self) { h in Button(String(format: "%02d", h)) { draft.schedule.hour = h } }
                }
                Text(":").type(.body)
                LedgerMenu(title: String(format: "%02d", draft.schedule.minute)) {
                    ForEach(Array(stride(from: 0, to: 60, by: 5)), id: \.self) { m in
                        Button(String(format: "%02d", m)) { draft.schedule.minute = m }
                    }
                }
            }
        case .whenConnected:
            Text("Each time the destination is connected, at most once an hour.").type(.caption).foregroundStyle(Palette.ink3)
        case .manual:
            Text("Only when you choose Copy Now.").type(.caption).foregroundStyle(Palette.ink3)
        }
    }

    private func addExclusion() {
        let pattern = newExclusion.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty, !draft.options.extraExclusions.contains(pattern) else { return }
        draft.options.extraExclusions.append(pattern)
        newExclusion = ""
    }
}

/// A list of volumes to choose from, plus a folder or a new disk image.
struct EndpointChoices: View {
    enum Role { case source, destination }

    let volumes: [VolumeDescription]
    @Binding var selection: Endpoint?
    let role: Role
    let exclude: String?
    @State private var imageError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(volumes.filter { $0.uuid == nil || $0.uuid != exclude }) { volume in
                ChoiceRow(title: volume.name, detail: detail(volume),
                          glyph: volume.connection == "Disk image" ? .image : .disk,
                          selected: selection?.kind == .volume && (selection?.volumeUUID == volume.uuid && volume.uuid != nil
                                                                    || selection?.path == volume.mountPoint)) {
                    selection = Endpoint(kind: .volume, path: volume.mountPoint, displayName: volume.name, volumeUUID: volume.uuid)
                }
            }
            if volumes.isEmpty {
                Text(role == .destination ? "No other disks are connected. Connect one, or use a folder or a disk image."
                                          : "Looking for disks…")
                    .type(.callout).foregroundStyle(Palette.ink3).padding(.vertical, Space.s)
            }
            if let selection, selection.kind != .volume {
                ChoiceRow(title: selection.displayName, detail: selection.path, glyph: selection.kind == .diskImage ? .image : .folder,
                          selected: true) {}
            }
            HStack(spacing: Space.s) {
                Button("Choose Folder…", action: chooseFolder)
                    .buttonStyle(LedgerButtonStyle(kind: .secondary, compact: true))
                if role == .destination {
                    Button("New Disk Image…", action: newImage)
                        .buttonStyle(LedgerButtonStyle(kind: .secondary, compact: true))
                    Button("Use Disk Image…", action: chooseImage)
                        .buttonStyle(LedgerButtonStyle(kind: .secondary, compact: true))
                }
            }
            .padding(.top, Space.s)
            if let imageError {
                Text(imageError).type(.caption).foregroundStyle(Palette.accent)
            }
        }
    }

    private func detail(_ volume: VolumeDescription) -> String {
        var parts = ["\(PlainLanguage.bytes(volume.totalBytes)), \(volume.connection)"]
        if role == .destination {
            parts.append("\(PlainLanguage.bytes(volume.availableBytes)) free")
            if volume.fileSystem != "apfs" { parts.append(volume.fileSystem.uppercased()) }
        }
        if volume.isEncrypted { parts.append("encrypted") }
        return parts.joined(separator: ", ")
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = role == .destination
        panel.prompt = "Choose"
        panel.message = role == .source ? "Choose the folder to copy." : "Choose the folder to copy into."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var endpoint = Endpoint.folder(url.path)
        endpoint.volumeUUID = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        selection = endpoint
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.diskImage]
        panel.treatsFilePackagesAsDirectories = false
        panel.message = "Choose a disk image to copy into. Clonewell attaches it for each copy."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selection = .diskImage(url.path)
    }

    private func newImage() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Clonewell Copy.sparsebundle"
        panel.message = "The image grows as it fills, up to its size. Put it on a disk other than the one you copy."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let free = VolumeFacts.freeBytes(url.deletingLastPathComponent().path)
        let size = max(Int64(1) << 30, free * 9 / 10)
        let name = url.deletingPathExtension().lastPathComponent
        do {
            try DiskImage.create(at: url.path, size: size, volumeName: String(name.prefix(27)))
            selection = .diskImage(url.path)
            imageError = nil
        } catch {
            imageError = "macOS couldn't make the disk image: \(error)"
        }
    }
}

struct ChoiceRow: View {
    let title: String
    let detail: String
    let glyph: GlyphName
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                ZStack {
                    Circle().strokeBorder(selected ? Palette.accent : Palette.control, lineWidth: Stroke.control)
                    if selected { Circle().fill(Palette.accent).padding(3.5) }
                }
                .frame(width: 15, height: 15)
                Glyph(glyph, size: 14).foregroundStyle(Palette.ink2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).type(selected ? .bodyStrong : .body).foregroundStyle(Palette.ink)
                    Text(detail).type(.caption).foregroundStyle(Palette.ink3).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, Space.xs + 2)
            .padding(.horizontal, Space.xs)
            .background(hovering ? Palette.selected.opacity(0.5) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}
