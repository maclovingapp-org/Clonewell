import ClonewellCore
import MaclovingOnboarding
import SwiftUI

/// Settings in the ledger look: General and Helper.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var section: Section = .general
    @AppStorage("showMenuBarItem") private var showMenuBarItem = true
    @AppStorage("textScale") private var textScale = TextScale.standard.rawValue
    @AppStorage(Notifier.settingKey) private var notifyOnFailure = false
    @State private var openAtLogin = LoginItem.isEnabled
    @State private var loginError: String?

    enum Section: Hashable { case general, helper }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerTabs(options: [(Section.general, "General"), (.helper, "Helper and access")], selection: $section)
                .padding(.horizontal, Space.xl)
                .padding(.top, Space.l)
            DoubleRule().padding(.horizontal, Space.xl).padding(.top, Space.xs)
            VStack(alignment: .leading, spacing: Space.l) {
                switch section {
                case .general: general
                case .helper: helper
                }
            }
            .padding(Space.xl)
            Spacer(minLength: 0)
        }
        .frame(width: 600, height: 440)
        .background(Palette.page)
        .foregroundStyle(Palette.ink)
        .task {
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                await model.connectToHelperIfReady()
            }
        }
    }

    @ViewBuilder private var general: some View {
        FormLine(label: "Menu bar", note: "Shows each backup's state and lets you copy now. Without the helper, keep it on so scheduled copies run while the window is closed.") {
            Toggle("Show Clonewell in the menu bar", isOn: $showMenuBarItem).toggleStyle(LedgerToggleStyle())
        }
        FormLine(label: "Login", note: loginError) {
            Toggle("Open Clonewell at login", isOn: Binding(get: { openAtLogin }, set: { on in
                do {
                    try LoginItem.set(on)
                    openAtLogin = LoginItem.isEnabled
                    loginError = nil
                } catch {
                    loginError = "macOS didn't change the login item."
                }
            }))
            .toggleStyle(LedgerToggleStyle())
        }
        FormLine(label: "Notifications") {
            Toggle("Tell me when a copy fails or doesn't verify", isOn: Binding(get: { notifyOnFailure }, set: { on in
                if on { Task { notifyOnFailure = await Notifier.requestPermission() } } else { notifyOnFailure = false }
            }))
            .toggleStyle(LedgerToggleStyle())
        }
        FormLine(label: "Text size") {
            LedgerSegments(options: TextScale.allCases.map { ($0.rawValue, $0.title) }, selection: $textScale)
                .frame(maxWidth: 300)
        }
        FormLine(label: "Welcome") {
            Button("Show the Welcome Again") {
                MaclovingOnboarding.show(style: OnboardingDesign.style) { OnboardingDesign.pages(model: model) }
            }
            .buttonStyle(LedgerButtonStyle(kind: .secondary, compact: true))
        }
    }

    @ViewBuilder private var helper: some View {
        FormLine(label: "Helper", note: "The helper reads every file, copies from a frozen snapshot and runs scheduled copies while Clonewell is closed. It waits without using the processor between copies.") {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(helperSentence).type(.body).fixedSize(horizontal: false, vertical: true)
                switch model.helperState {
                case .notInstalled, .unavailable:
                    Button("Install Helper…") { model.installHelper() }
                        .buttonStyle(LedgerButtonStyle(kind: .primary, compact: true))
                case .needsApproval:
                    Button("Open Login Items…") { HelperInstaller.openApproval() }
                        .buttonStyle(LedgerButtonStyle(kind: .primary, compact: true))
                case .installed:
                    Button("Remove Helper") {
                        Task {
                            try? await HelperInstaller.uninstall()
                            await model.start()
                        }
                    }
                    .buttonStyle(LedgerButtonStyle(kind: .secondary, compact: true))
                }
            }
        }
        FormLine(label: "Full Disk Access", note: "Lets Clonewell copy Mail, Messages, Safari and other folders macOS protects. Turn on Clonewell in the list.") {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(model.environment?.hasFullDiskAccess == true ? "Allowed" : "Not allowed yet")
                    .type(.bodyStrong)
                    .foregroundStyle(model.environment?.hasFullDiskAccess == true ? Palette.ink : Palette.accent)
                Button("Open Privacy Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
                .buttonStyle(LedgerButtonStyle(kind: .secondary, compact: true))
            }
        }
    }

    private var helperSentence: String {
        switch model.helperState {
        case .installed where model.hostKind == .helper: "Installed and running."
        case .installed: "Installed. Clonewell connects to it when it starts."
        case .needsApproval: "Waiting for approval. In System Settings > General > Login Items, turn on Clonewell."
        case .notInstalled: "Not installed. Copies use your own access while Clonewell is open."
        case .unavailable: "This copy of Clonewell can't install its helper. Move Clonewell to the Applications folder and open it again."
        }
    }
}

/// The menu bar item's menu: each backup's state, Copy Now, and the way back to the window.
struct MenuBarMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if model.tasks.isEmpty {
            Text("No backups yet")
        }
        ForEach(model.tasks) { task in
            let status = model.statuses[task.id]
            Text("\(task.name): \(IndexEntry.line(task: task, status: status))")
            if status?.running != nil {
                Button("Stop \(task.name)") { Task { await model.cancel(task.id) } }
            } else {
                Button("Copy \(task.name) Now") { Task { await model.startCopy(task.id) } }
            }
            Divider()
        }
        Button("Open Clonewell") { MainWindowOpener.open() }
            .keyboardShortcut("o")
        Button("Settings…") {
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit Clonewell") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
