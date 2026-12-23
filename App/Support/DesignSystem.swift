import AppKit
import CoreText
import SwiftUI

// Clonewell's design tokens: an archive ledger. Bone paper, ruled lines, one oxblood accent.
// Views use these roles, never literal colours, sizes or fonts. docs/design-system.md explains them;
// script/contrast.py measures every text and control colour against every surface.

// MARK: Colour roles

enum Palette {
    private static func dynamic(_ light: UInt32, _ dark: UInt32, _ lightHC: UInt32? = nil, _ darkHC: UInt32? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua,
                                                    .accessibilityHighContrastDarkAqua])
            let hex: UInt32 = switch match {
            case .darkAqua?: dark
            case .accessibilityHighContrastAqua?: lightHC ?? light
            case .accessibilityHighContrastDarkAqua?: darkHC ?? dark
            default: light
            }
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    /// The window: bone paper.
    static let paper = dynamic(0xF4EFE4, 0x1A1715, 0xF4EFE4, 0x100E0C)
    /// The open page, a lighter sheet.
    static let page = dynamic(0xFBF8F1, 0x221E1B, 0xFBF8F1, 0x181513)
    /// The index column and the margin.
    static let shade = dynamic(0xEAE3D3, 0x151210, 0xEAE3D3, 0x0C0A09)
    /// Text fields and wells.
    static let field = dynamic(0xFFFDF8, 0x2A2522, 0xFFFDF8, 0x1F1B18)
    /// The selected index entry and hovered rows.
    static let selected = dynamic(0xE6DDCB, 0x332C27, 0xE6DDCB, 0x2A2420)

    /// Body text and the double rule.
    static let ink = dynamic(0x2B2521, 0xEEE7DA, 0x1A1512, 0xFFFFFF)
    /// Secondary text.
    static let ink2 = dynamic(0x574E45, 0xC4BAAB, 0x3F372F, 0xDDD4C6)
    /// Dates in the margin, captions.
    static let ink3 = dynamic(0x665C51, 0xA89E90, 0x4C443B, 0xC9BFB0)

    /// The single accent: oxblood. Margin rule, primary action, selection mark, focus, failures.
    static let accent = dynamic(0x7A2228, 0xE0918B, 0x64161C, 0xF2ABA5)
    /// Text and glyphs on an accent fill.
    static let onAccent = dynamic(0xFBF8F1, 0x1A1715, 0xFFFFFF, 0x100E0C)
    /// A faint accent wash for the running entry.
    static let accentWash = dynamic(0xF1E3DC, 0x3A2624, 0xEED9D2, 0x3F2523)

    /// Control outlines (3:1 on every surface).
    static let control = dynamic(0x7D7264, 0x857B6F, 0x5E5549, 0xA0968A)
    /// Ruled lines between entries. Decorative, so lighter than a control outline.
    static let rule = dynamic(0xDDD3C1, 0x3A332D, 0xB9AE9B, 0x5A5148)
}

// MARK: Type

/// Public Sans for the interface, Courier Prime for logs, dates in the margin and checksums.
enum Typeface {
    static let interfaceFamily = "Public Sans"
    static let typewriterRegular = "CourierPrime-Regular"
    static let typewriterBold = "CourierPrime-Bold"

    /// Registers the bundled fonts for this process. Call once at launch.
    static func register() {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

/// Text sizes for "Settings > Text size".
enum TextScale: String, CaseIterable, Identifiable {
    case standard, large, larger
    var id: String { rawValue }
    var factor: CGFloat {
        switch self {
        case .standard: 1
        case .large: 1.15
        case .larger: 1.3
        }
    }
    var title: String {
        switch self {
        case .standard: "Standard"
        case .large: "Large"
        case .larger: "Larger"
        }
    }
}

enum TypeStyle {
    case display, title, heading, body, bodyStrong, callout, caption, margin, log, logStrong, numeral

    var size: CGFloat {
        switch self {
        case .display: 26
        case .title: 19
        case .heading: 14
        case .body, .bodyStrong: 13
        case .callout: 12
        case .caption: 11
        case .margin: 12
        case .log, .logStrong: 12
        case .numeral: 13
        }
    }

    var weight: NSFont.Weight {
        switch self {
        case .display: .semibold
        case .title: .semibold
        case .heading, .bodyStrong: .semibold
        case .numeral: .medium
        default: .regular
        }
    }

    var isTypewriter: Bool { self == .margin || self == .log || self == .logStrong }

    func nsFont(scale: CGFloat) -> NSFont {
        let pointSize = (size * scale).rounded()
        if isTypewriter {
            let name = self == .logStrong ? Typeface.typewriterBold : Typeface.typewriterRegular
            return NSFont(name: name, size: pointSize) ?? .monospacedSystemFont(ofSize: pointSize, weight: .regular)
        }
        var attributes: [NSFontDescriptor.AttributeName: Any] = [
            .family: Typeface.interfaceFamily,
            .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue],
        ]
        if self == .numeral || self == .caption {
            // Tabular figures keep counts and sizes aligned in columns.
            attributes[.featureSettings] = [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                             NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]
        }
        let descriptor = NSFontDescriptor(fontAttributes: attributes)
        return NSFont(descriptor: descriptor, size: pointSize) ?? .systemFont(ofSize: pointSize, weight: weight)
    }
}

private struct TextScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var textScale: CGFloat {
        get { self[TextScaleKey.self] }
        set { self[TextScaleKey.self] = newValue }
    }
}

private struct LedgerFont: ViewModifier {
    @Environment(\.textScale) private var scale
    let style: TypeStyle
    func body(content: Content) -> some View {
        content.font(Font(style.nsFont(scale: scale)))
    }
}

extension View {
    /// Sets one of the type styles, scaled by the person's text size.
    func type(_ style: TypeStyle) -> some View { modifier(LedgerFont(style: style)) }
}

// MARK: Space, shape, motion

enum Space {
    static let hair: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    static let page: CGFloat = 40
    /// Width of the date margin on a page, left of the oxblood rule.
    static let margin: CGFloat = 96
    /// Width of the index column.
    static let index: CGFloat = 248
    /// Height of a ledger entry's first line, the ruled interval.
    static let ruled: CGFloat = 28
}

enum Radius {
    /// Buttons, fields, checkboxes. A ledger is crisp: small radii.
    static let control: CGFloat = 4
    /// Panels and sheets.
    static let panel: CGFloat = 6
}

enum Stroke {
    static let hairline: CGFloat = 1
    static let control: CGFloat = 1
    static let focus: CGFloat = 2
    static let marginRule: CGFloat = 1.5
    static let glyph: CGFloat = 1.5
}

enum Motion {
    /// The only animation curve: short and calm. Off with Reduce Motion.
    static func standard(_ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.16)
    }
}

// MARK: Rules

/// One ruled line.
struct Rule: View {
    var strong = false
    var body: some View {
        Rectangle()
            .fill(strong ? Palette.ink : Palette.rule)
            .frame(height: Stroke.hairline)
            .accessibilityHidden(true)
    }
}

/// The ledger's double rule under a heading.
struct DoubleRule: View {
    var body: some View {
        VStack(spacing: 2) {
            Rectangle().fill(Palette.ink).frame(height: 1.5)
            Rectangle().fill(Palette.ink).frame(height: 0.75)
        }
        .accessibilityHidden(true)
    }
}

/// The oxblood margin rule.
struct MarginRule: View {
    var body: some View {
        Rectangle().fill(Palette.accent).frame(width: Stroke.marginRule).accessibilityHidden(true)
    }
}
