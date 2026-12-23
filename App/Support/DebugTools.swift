import AppKit
import ClonewellCore
import MaclovingOnboarding
import SwiftUI

#if DEBUG

/// Debug only: `-ClonewellFixtures` runs the app on disk images it makes itself, never on real disks.
/// A source image filled with every awkward kind of file, and a copy image as the destination.
enum FixtureSetup {
    static var folder: URL { InProcessHost.defaultFolder.appendingPathComponent("Images", isDirectory: true) }

    static func prepare() {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let sourceImage = folder.appendingPathComponent("Fixture Source.sparsebundle").path
        let copyImage = folder.appendingPathComponent("Fixture Copy.sparsebundle").path
        if !fm.fileExists(atPath: sourceImage) {
            try? DiskImage.create(at: sourceImage, size: 1 << 30, volumeName: "Fixture Source")
            if let mount = try? DiskImage.attach(sourceImage) {
                _ = try? AwkwardFixture.populate(root: mount, includeUnreadable: true)
            }
        } else if !DiskImage.attachedImages().contains(where: { $0.image.hasSuffix("Fixture Source.sparsebundle") }) {
            _ = try? DiskImage.attach(sourceImage)
        }
        if !fm.fileExists(atPath: copyImage) {
            try? DiskImage.create(at: copyImage, size: 1 << 30, volumeName: "Fixture Copy")
        }
        // The task, written straight into the fixture data folder the first time.
        let store = TaskStore(folder: InProcessHost.defaultFolder)
        guard store.load().isEmpty,
              let mount = DiskImage.attachedImages().first(where: { $0.image.hasSuffix("Fixture Source.sparsebundle") })?.mountPoint,
              let volume = Disks.describe(mount) else { return }
        // Made two hours ago, so its hourly copy is overdue and runs as soon as the app opens.
        let task = BackupTask(name: "Fixture volume",
                              source: Endpoint(kind: .volume, path: volume.mountPoint, displayName: volume.name, volumeUUID: volume.uuid),
                              destination: .diskImage(copyImage),
                              schedule: Schedule(frequency: .hourly, minute: 0),
                              createdAt: Date().addingTimeInterval(-7_200))
        try? store.save([task])
    }
}

/// Debug only: `-ClonewellSnapshots <folder>` renders every main surface offscreen, in light and
/// dark, at the smallest and a normal window size, then quits. Used with `-ClonewellSample`.
@MainActor
enum SnapshotWriter {
    static func runIfRequested() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "-ClonewellOnboardingSnapshots"), i + 1 < args.count {
            let model = AppModel(host: SampleHost())
            NSApp.windows.forEach { $0.orderOut(nil) }
            _ = try? MaclovingOnboarding.writeSnapshots(style: OnboardingDesign.style, to: URL(fileURLWithPath: args[i + 1])) {
                OnboardingDesign.pages(model: model)
            }
            NSApp.terminate(nil)
            return
        }
        guard let i = args.firstIndex(of: "-ClonewellSnapshots"), i + 1 < args.count else { return }
        let folder = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApp.setActivationPolicy(.accessory)
        NSApp.windows.forEach { $0.orderOut(nil) }
        Task { @MainActor in
            await writeAll(to: folder)
            NSApp.terminate(nil)
        }
    }

    static func writeAll(to folder: URL) async {
        let full = AppModel(host: SampleHost(empty: false, limited: false))
        let limited = AppModel(host: SampleHost(empty: false, limited: true))
        let empty = AppModel(host: SampleHost(empty: true, limited: false))
        for model in [full, limited, empty] { await model.start() }
        full.selection = .task(SampleHost.macID)
        limited.selection = .task(SampleHost.projectsID)

        struct Shot {
            let name: String
            let size: CGSize
            let model: AppModel
            let view: AnyView
        }
        func main(_ model: AppModel, _ section: TaskPage.Section? = nil) -> AnyView {
            AnyView(MainWindow().environment(\.initialTaskSection, section))
        }
        let running = AppModel(host: SampleHost())
        await running.start()
        running.selection = .task(SampleHost.photosID)
        let guide = AppModel(host: SampleHost())
        await guide.start()
        guide.selection = .wholeMac
        let startable = AppModel(host: SampleHost())
        await startable.start()
        startable.selection = .startable

        let preflight = SampleHost.preflight(SampleHost.macID)
        let blocked = SampleHost.preflight(SampleHost.projectsID)
        let shots: [Shot] = [
            Shot(name: "01-main-history", size: CGSize(width: 1080, height: 720), model: full, view: main(full)),
            Shot(name: "02-main-history-smallest", size: CGSize(width: 860, height: 560), model: full, view: main(full)),
            Shot(name: "03-main-archives", size: CGSize(width: 1080, height: 720), model: full, view: main(full, .archives)),
            Shot(name: "04-main-disk", size: CGSize(width: 1080, height: 720), model: full, view: main(full, .disk)),
            Shot(name: "05-main-running", size: CGSize(width: 1080, height: 720), model: running, view: main(running)),
            Shot(name: "06-main-waiting-no-helper", size: CGSize(width: 1080, height: 720), model: limited, view: main(limited)),
            Shot(name: "07-main-empty", size: CGSize(width: 1080, height: 720), model: empty, view: main(empty)),
            Shot(name: "08-restore-whole-mac", size: CGSize(width: 1080, height: 820), model: guide, view: main(guide)),
            Shot(name: "09-startable-copy", size: CGSize(width: 1080, height: 720), model: startable, view: main(startable)),
            Shot(name: "10-sheet-before-copying", size: CGSize(width: 620, height: 640), model: full,
                 view: AnyView(PreflightSheet(preflight: preflight))),
            Shot(name: "11-sheet-before-copying-blocked", size: CGSize(width: 620, height: 340), model: limited,
                 view: AnyView(PreflightSheet(preflight: blocked))),
            Shot(name: "12-sheet-new-task", size: CGSize(width: 680, height: 760), model: full,
                 view: AnyView(TaskEditor(draft: TaskDraft(SampleHost.tasks[0])))),
            Shot(name: "13-sheet-restore", size: CGSize(width: 860, height: 600), model: full,
                 view: AnyView(RestoreSheet(taskID: SampleHost.macID))),
            Shot(name: "14-sheet-run-details", size: CGSize(width: 620, height: 640), model: full,
                 view: AnyView(RunDetailSheet(record: SampleHost.macHistory[0]))),
            Shot(name: "15-settings", size: CGSize(width: 600, height: 440), model: limited, view: AnyView(SettingsView())),
        ]
        for shot in shots {
            for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let image = await render(shot.view.environment(shot.model), size: shot.size, appearance: appearance)
                if let data = image?.representation(using: .png, properties: [:]) {
                    try? data.write(to: folder.appendingPathComponent("\(shot.name)-\(label).png"))
                }
            }
        }
        // The menu bar mark, as macOS tints it.
        let mark = GlyphName.seal.templateImage(size: 64)
        if let tiff = mark.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: folder.appendingPathComponent("16-menu-bar-mark.png"))
        }
    }

    /// Renders a view in an offscreen window (placed beyond every display; never shown or focused).
    static func render(_ view: some View, size: CGSize, appearance: NSAppearance.Name) async -> NSBitmapImageRep? {
        let hosting = NSHostingView(rootView: view.environment(\.textScale, 1).frame(width: size.width, height: size.height))
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: CGRect(x: -30_000, y: -30_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        window.orderBack(nil)
        try? await Task.sleep(for: .milliseconds(900))
        hosting.layoutSubtreeIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        window.orderOut(nil)
        return rep
    }
}
#endif

private struct InitialTaskSectionKey: EnvironmentKey {
    static let defaultValue: TaskPage.Section? = nil
}

extension EnvironmentValues {
    /// Debug screenshots open a task page on a given section.
    var initialTaskSection: TaskPage.Section? {
        get { self[InitialTaskSectionKey.self] }
        set { self[InitialTaskSectionKey.self] = newValue }
    }
}
