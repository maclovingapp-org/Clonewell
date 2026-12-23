import AppKit
import ClonewellCore
import SwiftUI

/// "Restore a whole Mac": the Migration Assistant steps, set as numbered ledger entries.
struct WholeMacGuide: View {
    @Environment(AppModel.self) private var model

    private let steps: [(String, String)] = [
        ("Connect the disk with your copy.",
         "Use the copy from the task you want. Its History shows when the last copy finished and whether its checksums matched."),
        ("Reinstall macOS if the Mac needs it.",
         "Shut the Mac down, then press and hold the power button until \"Loading startup options\" appears. Choose Options, then Reinstall macOS, and follow the steps."),
        ("Open Migration Assistant.",
         "During setup, choose to transfer from a Mac, Time Machine backup or startup disk. On a Mac that's already set up, open Migration Assistant in Applications > Utilities."),
        ("Choose the disk with your copy.",
         "Pick the disk or volume that holds the Clonewell copy. If Migration Assistant doesn't list it, restore your folders file by file instead (step 6)."),
        ("Choose what to bring across.",
         "Select your user accounts, apps, settings and files. Migration Assistant copies them onto the fresh macOS."),
        ("Check, then fill any gaps.",
         "Open a few documents to check them. Anything missing, or an older version, can be put back from Restore Files, including from the dated archives."),
    ]

    var body: some View {
        LedgerPage {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: Space.page)
                Text("Restore a whole Mac")
                    .type(.display)
                    .accessibilityAddTraits(.isHeader)
                Text("Your Clonewell copy holds everything that is yours: accounts, apps, settings and files. To put it all back, reinstall macOS, then let Migration Assistant bring your things across from the copy.")
                    .type(.body)
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 620, alignment: .leading)
                    .padding(.top, Space.s)
                DoubleRule().padding(.top, Space.l)
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text("\(index + 1).")
                            .type(.margin)
                            .foregroundStyle(Palette.ink3)
                            .inMargin()
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(step.0).type(.bodyStrong)
                            Text(step.1)
                                .type(.body)
                                .foregroundStyle(Palette.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: 620, alignment: .leading)
                    }
                    .padding(.vertical, Space.m)
                    .accessibilityElement(children: .combine)
                    Rule()
                }
                HStack(spacing: Space.s) {
                    Button("Open Migration Assistant") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Migration Assistant.app"))
                    }
                    .buttonStyle(LedgerButtonStyle(kind: .secondary))
                    if let first = model.tasks.first {
                        Button("Restore Files…") { model.restoreTask = first.id }
                            .buttonStyle(LedgerButtonStyle(kind: .secondary))
                    }
                }
                .padding(.top, Space.l)

                Text("Why not a startable copy?")
                    .type(.heading)
                    .padding(.top, Space.xxl)
                    .accessibilityAddTraits(.isHeader)
                Text("A Mac with Apple silicon can't start from an external disk if its internal storage has failed, and Apple doesn't support third-party copies of the sealed system volume. That's why Clonewell's main copy is of your data, which Migration Assistant restores onto a fresh macOS. A startable copy is offered separately, as an advanced extra.")
                    .type(.body)
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 620, alignment: .leading)
                    .padding(.top, Space.xs)
            }
        } margin: {
            EmptyView()
        }
    }
}

/// "Startable copy (advanced)": Apple's asr replicates the whole system onto an erased disk.
struct StartableCopyPage: View {
    @Environment(AppModel.self) private var model
    @State private var volumes: [VolumeDescription] = []
    @State private var target: VolumeDescription?
    @State private var typed = ""
    @State private var confirming = false

    private var candidates: [VolumeDescription] {
        volumes.filter { !$0.isInternal && !$0.isStartupData && $0.connection != "Disk image" && !$0.isReadOnly }
    }

    private var canErase: Bool {
        guard let target else { return false }
        return typed == target.name && !model.isLimited && !model.startableRunning
    }

    var body: some View {
        LedgerPage {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: Space.page)
                Text("Startable copy")
                    .type(.display)
                    .accessibilityAddTraits(.isHeader)
                Text("Advanced. Not a replacement for your main copy.")
                    .type(.bodyStrong)
                    .foregroundStyle(Palette.accent)
                    .padding(.top, Space.xs)
                DoubleRule().padding(.top, Space.l)

                VStack(alignment: .leading, spacing: Space.s) {
                    limit("It erases the disk you choose, completely, and uses all of it.")
                    limit("macOS's own tool, asr, copies the whole system. Clonewell can't update it later: each startable copy starts from scratch.")
                    limit("A Mac with Apple silicon can start from it only while its internal disk works, and Apple doesn't support third-party copies of the sealed system. Keep your main copy for restoring.")
                    limit("It needs the helper, a disk used for nothing else, and can take an hour or more.")
                }
                .padding(.vertical, Space.l)
                Rule()

                Text("Disk to erase")
                    .type(.heading)
                    .padding(.top, Space.l)
                if model.isLimited {
                    NoticeLine(glyph: .helper, text: "A startable copy needs the Clonewell helper. Install it in Settings.")
                        .padding(.top, Space.s)
                }
                VStack(alignment: .leading, spacing: 0) {
                    if candidates.isEmpty {
                        Text("No external disk is connected. Connect the disk you want to use only for this.")
                            .type(.callout).foregroundStyle(Palette.ink2).padding(.vertical, Space.s)
                    }
                    ForEach(candidates) { volume in
                        ChoiceRow(title: volume.name,
                                  detail: "\(PlainLanguage.bytes(volume.totalBytes)), \(volume.connection), \(PlainLanguage.bytes(volume.availableBytes)) free",
                                  glyph: .disk,
                                  selected: target?.id == volume.id) {
                            target = volume
                            typed = ""
                        }
                    }
                }
                .padding(.top, Space.s)

                if let target {
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text("Everything on \(target.plainDescription) will be erased. To confirm, type the disk's name: \(target.name)")
                            .type(.body)
                            .fixedSize(horizontal: false, vertical: true)
                        LedgerField(title: "Disk name", text: $typed, prompt: target.name)
                            .frame(maxWidth: 320)
                            .accessibilityLabel("Type \(target.name) to confirm")
                        Button("Erase and Make Startable Copy") { confirming = true }
                            .buttonStyle(LedgerButtonStyle(kind: .primary))
                            .disabled(!canErase)
                            .help(canErase ? "" : (model.isLimited ? "Install the helper first" : "Type the disk's name exactly"))
                    }
                    .padding(.top, Space.l)
                }

                if model.startableRunning || model.startableProgress != nil || model.startableResult != nil {
                    VStack(alignment: .leading, spacing: Space.s) {
                        if model.startableRunning {
                            LedgerProgress(fraction: model.startableProgress.map { Double($0) / 100 })
                            HStack {
                                Text("Erasing and copying… \(model.startableProgress ?? 0)%").type(.callout)
                                Spacer()
                                Button("Stop") { Task { await model.cancelStartableCopy() } }
                                    .buttonStyle(LedgerButtonStyle(kind: .quiet))
                            }
                        } else if let result = model.startableResult {
                            NoticeLine(glyph: result == "done" ? .check : .notice,
                                       text: result == "done"
                                       ? "The startable copy is made. To try it, shut down, then hold the power button and choose the disk. Tell us whether it started."
                                       : result,
                                       emphasis: result != "done")
                        }
                    }
                    .padding(.top, Space.xl)
                }
            }
        } margin: {
            EmptyView()
        }
        .task { volumes = await model.volumes() }
        .confirmationDialog("Erase \(target?.name ?? "the disk")?", isPresented: $confirming) {
            Button("Erase and Copy", role: .destructive) {
                guard let target else { return }
                let request = StartableCopyRequest(targetMountPoint: target.mountPoint, targetUUID: target.uuid, typedName: typed)
                Task { await model.startStartableCopy(request) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(target?.plainDescription ?? "") will be erased completely. This can't be undone.")
        }
    }

    private func limit(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Glyph(.info, size: 13).foregroundStyle(Palette.ink2)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(text).type(.body).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 640, alignment: .leading)
    }
}
