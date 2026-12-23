import SwiftUI

// Clonewell's controls, drawn in the ledger look. They keep native roles, labels and keyboard
// behaviour; focus shows as a 2 pt oxblood outline.

/// Buttons: a solid oxblood primary (one per surface), outlined secondary, and quiet text buttons.
struct LedgerButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet }
    var kind: Kind = .secondary
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        LedgerButtonBody(configuration: configuration, kind: kind, compact: compact)
    }
}

private struct LedgerButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: LedgerButtonStyle.Kind
    let compact: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var hovering = false

    var body: some View {
        configuration.label
            .type(kind == .quiet ? .callout : .bodyStrong)
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, kind == .quiet ? Space.xs : (compact ? Space.s : Space.m))
            .frame(minHeight: compact ? 22 : 28)
            .background(background)
            .overlay {
                if kind == .secondary {
                    RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.control, lineWidth: Stroke.control)
                }
            }
            .overlay {
                if isFocused {
                    RoundedRectangle(cornerRadius: Radius.control + 2)
                        .strokeBorder(Palette.accent, lineWidth: Stroke.focus)
                        .padding(-3)
                }
            }
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        switch kind {
        case .primary: Palette.onAccent
        case .secondary: Palette.ink
        case .quiet: hovering ? Palette.ink : Palette.accent
        }
    }

    @ViewBuilder private var background: some View {
        switch kind {
        case .primary:
            RoundedRectangle(cornerRadius: Radius.control)
                .fill(Palette.accent)
                .brightness(configuration.isPressed ? -0.08 : 0)
        case .secondary:
            RoundedRectangle(cornerRadius: Radius.control)
                .fill(configuration.isPressed ? Palette.selected : (hovering ? Palette.selected.opacity(0.6) : Palette.page))
        case .quiet:
            Color.clear
        }
    }
}

/// A button with a glyph and a label.
struct GlyphLabel: View {
    let title: String
    let glyph: GlyphName
    var body: some View {
        HStack(spacing: Space.xs + 2) {
            Glyph(glyph, size: 14)
            Text(title)
        }
    }
}

/// A square glyph-only button with a tooltip and an accessibility label.
struct GlyphButton: View {
    let glyph: GlyphName
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Glyph(glyph, size: 14)
                .foregroundStyle(hovering ? Palette.ink : Palette.ink2)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: Radius.control).fill(hovering ? Palette.selected : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Check boxes: a square outline; checked is filled oxblood with a paper tick.
struct LedgerToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        LedgerToggleBody(configuration: configuration)
    }
}

private struct LedgerToggleBody: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                ZStack {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(configuration.isOn ? Palette.accent : Palette.field)
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(configuration.isOn ? Palette.accent : Palette.control, lineWidth: Stroke.control)
                    if configuration.isOn {
                        Glyph(.check, size: 11).foregroundStyle(Palette.onAccent)
                    }
                }
                .frame(width: 15, height: 15)
                .overlay {
                    if isFocused {
                        RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.accent, lineWidth: Stroke.focus).padding(-3)
                    }
                }
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                configuration.label
                    .type(.body)
                    .foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// Text tabs with an oxblood underline under the current one: for two to four sections.
struct LedgerTabs<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var underline

    var body: some View {
        HStack(spacing: Space.xl) {
            ForEach(options, id: \.0) { value, title in
                Button {
                    withAnimation(Motion.standard(reduceMotion)) { selection = value }
                } label: {
                    VStack(spacing: 5) {
                        Text(title)
                            .type(selection == value ? .bodyStrong : .body)
                            .foregroundStyle(selection == value ? Palette.ink : Palette.ink2)
                        ZStack {
                            Rectangle().fill(Color.clear).frame(height: 2)
                            if selection == value {
                                Rectangle().fill(Palette.accent).frame(height: 2)
                                    .matchedGeometryEffect(id: "underline", in: underline)
                            }
                        }
                    }
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == value ? [.isSelected] : [])
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// A segmented choice for short exclusive options (frequency, verify mode).
struct LedgerSegments<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                Button {
                    selection = option.0
                } label: {
                    Text(option.1)
                        .type(.callout)
                        .foregroundStyle(selection == option.0 ? Palette.onAccent : Palette.ink)
                        .padding(.horizontal, Space.s + 2)
                        .frame(minHeight: 24)
                        .frame(maxWidth: .infinity)
                        .background(selection == option.0 ? Palette.accent : Palette.field)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option.0 ? [.isSelected] : [])
                if index < options.count - 1 {
                    Rectangle().fill(Palette.control).frame(width: Stroke.control)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.control, lineWidth: Stroke.control))
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A text field in the ledger look.
struct LedgerField: View {
    let title: String
    @Binding var text: String
    var prompt: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt).foregroundStyle(Palette.ink3))
            .textFieldStyle(.plain)
            .type(.body)
            .foregroundStyle(Palette.ink)
            .focused($focused)
            .padding(.horizontal, Space.s)
            .frame(minHeight: 28)
            .background(RoundedRectangle(cornerRadius: Radius.control).fill(Palette.field))
            .overlay(RoundedRectangle(cornerRadius: Radius.control)
                .strokeBorder(focused ? Palette.accent : Palette.control, lineWidth: focused ? Stroke.focus : Stroke.control))
    }
}

/// A pop-up menu with a ledger button as its face. The menu itself stays macOS's.
struct LedgerMenu<Content: View>: View {
    let title: String
    var glyph: GlyphName? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu {
            content()
        } label: {
            HStack(spacing: Space.xs + 2) {
                if let glyph { Glyph(glyph, size: 14) }
                Text(title)
                Glyph(.chevronDown, size: 10)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(LedgerButtonStyle(kind: .secondary))
        .fixedSize()
    }
}

/// Measured progress: a thin oxblood line on a ruled track. Without a total, a quiet moving segment
/// (a still one with Reduce Motion).
struct LedgerProgress: View {
    var fraction: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(Palette.rule)
                if let fraction {
                    Rectangle().fill(Palette.accent).frame(width: proxy.size.width * max(0, min(1, fraction)))
                } else if reduceMotion {
                    Rectangle().fill(Palette.accent).frame(width: proxy.size.width * 0.25)
                } else {
                    TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                        let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                        Rectangle().fill(Palette.accent)
                            .frame(width: proxy.size.width * 0.22)
                            .offset(x: proxy.size.width * (t * 1.22 - 0.22))
                    }
                    .clipped()
                }
            }
        }
        .frame(height: 3)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(fraction.map { "\(Int($0 * 100)) percent" } ?? "In progress")
    }
}

/// A labelled row in a form: label in the margin, control on the page.
struct FormLine<Content: View>: View {
    let label: String
    var note: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.l) {
            Text(label)
                .type(.callout)
                .foregroundStyle(Palette.ink2)
                .frame(width: 112, alignment: .trailing)
            VStack(alignment: .leading, spacing: Space.xs) {
                content()
                if let note {
                    Text(note).type(.caption).foregroundStyle(Palette.ink3).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A calm notice line: a glyph, a sentence, and an optional action.
struct NoticeLine: View {
    let glyph: GlyphName
    let text: String
    var emphasis = false
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Glyph(glyph, size: 14)
                .foregroundStyle(emphasis ? Palette.accent : Palette.ink2)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(text)
                .type(.callout)
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.s)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(LedgerButtonStyle(kind: .secondary, compact: true))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// The page surface: the lighter sheet the content sits on.
    func pageSurface() -> some View {
        background(Palette.page)
    }
}
