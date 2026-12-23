import ClonewellCore
import MaclovingKit
import MaclovingOnboarding
import SwiftUI

/// Starts the app. Debug fixture mode prepares its disk images first, before SwiftUI builds anything.
@main
enum Launcher {
    static func main() {
        #if DEBUG
        if AppInfo.isFixtureMode { FixtureSetup.prepare() }
        #endif
        ClonewellApp.main()
    }
}

struct ClonewellApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    // The app's one Macloving object (About, updates, Report a Problem).
    @StateObject private var macloving = Macloving(appSlug: "clonewell")
    @State private var model = AppModel.make()
    @AppStorage("textScale") private var textScale = TextScale.standard.rawValue
    @AppStorage("showMenuBarItem") private var showMenuBarItem = true

    private var scale: CGFloat { (TextScale(rawValue: textScale) ?? .standard).factor }

    var body: some Scene {
        Window("Clonewell", id: "main") {
            MainWindow()
                .environment(model)
                .environment(\.textScale, scale)
                .modifier(FirstRunOnboarding(model: model))
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 720)
        .commands {
            MaclovingCommands(macloving: macloving)
            MaclovingOnboardingCommand(style: OnboardingDesign.style) { OnboardingDesign.pages(model: model) }
            AppCommands(model: model)
        }

        Settings {
            SettingsView()
                .environment(model)
                .environment(\.textScale, scale)
        }
        .windowResizability(.contentSize)

        MenuBarExtra(isInserted: $showMenuBarItem) {
            MenuBarMenu().environment(model)
        } label: {
            Image(nsImage: GlyphName.seal.templateImage())
                .accessibilityLabel("Clonewell")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        Typeface.register()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        SnapshotWriter.runIfRequested()
        #endif
    }

    /// Closing the window keeps Clonewell in the menu bar so scheduled copies run (without the helper).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { MainWindowOpener.open() }
        return true
    }
}

/// Opens the main window from places without SwiftUI's openWindow (the Dock, the menu bar).
enum MainWindowOpener {
    @MainActor static var action: OpenWindowAction?
    @MainActor static func open() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" || $0.title == "Clonewell" }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            action?(id: "main")
        }
    }
}

/// Shows the welcome once. Skipped in the Debug fixture and sample modes, which run unattended.
struct FirstRunOnboarding: ViewModifier {
    let model: AppModel
    func body(content: Content) -> some View {
        if AppInfo.isFixtureMode || AppInfo.isSampleMode {
            content
        } else {
            content.maclovingOnboarding(style: OnboardingDesign.style, pages: { OnboardingDesign.pages(model: model) })
        }
    }
}

extension AppModel {
    static func make() -> AppModel {
        #if DEBUG
        if AppInfo.isSampleMode { return AppModel(host: SampleHost()) }
        #endif
        return AppModel()
    }
}

/// Every command, with its shortcut, in the menu bar.
struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Task…") { model.editor = TaskDraft() }
                .keyboardShortcut("n")
        }
        CommandMenu("Task") {
            let task = model.selectedTask
            let running = task.flatMap { model.statuses[$0.id]?.running } != nil
            Button("Copy Now…") { if let task { Task { await model.copyNow(task.id) } } }
                .keyboardShortcut("r")
                .disabled(task == nil || running)
            Button("Stop") { if let task { Task { await model.cancel(task.id) } } }
                .keyboardShortcut(".")
                .disabled(!running)
            Divider()
            Button("Verify Copy") { if let task { Task { await model.verify(task.id) } } }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(task == nil || running)
            Button("Restore Files…") { if let task { model.restoreTask = task.id } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(task == nil)
            Divider()
            Button("Edit Task…") { if let task { model.editor = TaskDraft(task) } }
                .keyboardShortcut("e")
                .disabled(task == nil)
            Button(task?.isPaused == true ? "Resume Schedule" : "Pause Schedule") {
                if let task { Task { await model.setPaused(task.id, !task.isPaused) } }
            }
            .disabled(task == nil || task?.schedule.frequency == .manual)
            Divider()
            Button("Delete Task…") { model.confirmDelete = task?.id }
                .keyboardShortcut(.delete)
                .disabled(task == nil)
        }
        CommandGroup(after: .sidebar) {
            Button("Restore a Whole Mac") { model.selection = .wholeMac }
                .keyboardShortcut("1", modifiers: [.command, .option])
            Button("Startable Copy") { model.selection = .startable }
                .keyboardShortcut("2", modifiers: [.command, .option])
            Divider()
        }
    }
}
