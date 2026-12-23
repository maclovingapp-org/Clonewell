import ClonewellCore
import MaclovingOnboarding
import SwiftUI

/// First-run onboarding: the shared Macloving template, in Clonewell's ledger look.
/// Four pages: what it does, the helper, Full Disk Access, how to start.
enum OnboardingDesign {
    static var style: OnboardingStyle {
        var style = OnboardingStyle()
        style.titleFont = Font(TypeStyle.display.nsFont(scale: 1.1))
        style.messageFont = Font(TypeStyle.body.nsFont(scale: 1.15))
        style.itemTitleFont = Font(TypeStyle.bodyStrong.nsFont(scale: 1))
        style.bodyFont = Font(TypeStyle.body.nsFont(scale: 1))
        style.noteFont = Font(TypeStyle.callout.nsFont(scale: 1))
        style.keyFont = Font(TypeStyle.title.nsFont(scale: 1))
        style.primaryText = Palette.ink
        style.secondaryText = Palette.ink2
        style.accent = Palette.accent
        style.groupBackground = Palette.page
        style.separator = Palette.rule
        style.cornerRadius = Radius.panel
        style.background = AnyView(Palette.paper)
        style.primaryButton = OnboardingButtonStyle(LedgerButtonStyle(kind: .primary))
        style.secondaryButton = OnboardingButtonStyle(LedgerButtonStyle(kind: .secondary))
        return style
    }

    @OnboardingBuilder
    static func pages(model: AppModel) -> [OnboardingPage] {
        OnboardingPage.welcome(
            title: "Welcome to Clonewell",
            message: "Clonewell keeps a complete, checked copy of your Mac on another disk, and helps you put it back.",
            items: [
                OnboardingItem(symbol: "externaldrive", title: "A full copy of what's yours",
                               detail: "Accounts, apps, settings and files, checked against the original."),
                OnboardingItem(symbol: "calendar", title: "Kept up to date",
                               detail: "On a schedule, copying only what changed. Old versions stay in a dated archive."),
                OnboardingItem(symbol: "arrow.uturn.backward", title: "Simple to put back",
                               detail: "Restore a file, a folder, or a whole Mac with Migration Assistant."),
            ]
        )
        OnboardingPage.custom(id: "helper", title: "Install the helper",
                              message: "To read every file, copy from a frozen snapshot and copy while Clonewell is closed, Clonewell installs a small helper. macOS asks an administrator to approve it.",
                              symbol: OnboardingSymbol("lock.shield", tint: Palette.accent)) {
            HelperOnboardingPanel(model: model)
        }
        OnboardingPage.permission(.fullDiskAccess(
            reason: "Full Disk Access lets Clonewell copy Mail, Messages, Safari and other folders macOS protects.",
            instructions: "In the list, turn on Clonewell.",
            isGranted: { BackupService.hasFullDiskAccess() }
        ))
        OnboardingPage.done(
            title: "Make your first copy",
            message: "Choose New Task, pick what to copy and the disk to copy it to. Before anything is written, Clonewell shows what it will copy, replace and remove.",
            items: [
                OnboardingItem(symbol: "plus", title: "New Task", detail: "File > New Task, or Command-N."),
                OnboardingItem(symbol: "questionmark.circle", title: "This welcome", detail: "Help > Welcome to Clonewell."),
            ],
            finishTitle: "Open Clonewell"
        )
    }
}

/// The helper page's own content: the live state and the button.
struct HelperOnboardingPanel: View {
    let model: AppModel
    @State private var state = HelperInstaller.state

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Glyph(state == .installed ? .check : .ring, size: 14)
                    .foregroundStyle(state == .installed ? Palette.ink : Palette.ink3)
                Text(statusText).font(Font(TypeStyle.bodyStrong.nsFont(scale: 1))).foregroundStyle(Palette.ink)
            }
            .accessibilityElement(children: .combine)
            switch state {
            case .installed:
                EmptyView()
            case .needsApproval:
                Button("Open Login Items…") { HelperInstaller.openApproval() }
                    .buttonStyle(LedgerButtonStyle(kind: .secondary))
            default:
                Button("Install Helper…") {
                    model.installHelper()
                    state = HelperInstaller.state
                }
                .buttonStyle(LedgerButtonStyle(kind: .secondary))
            }
            Text("You can skip this. Clonewell then copies only what your account can read, and only while it's open.")
                .font(Font(TypeStyle.callout.nsFont(scale: 1)))
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                state = HelperInstaller.state
            }
        }
    }

    private var statusText: String {
        switch state {
        case .installed: "Installed"
        case .needsApproval: "Waiting for approval in Login Items"
        default: "Not installed yet"
        }
    }
}
