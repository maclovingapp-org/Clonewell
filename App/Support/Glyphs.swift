import AppKit
import SwiftUI

/// Clonewell's own glyphs, drawn on a 16-unit grid with one 1.5-unit stroke, round ends.
/// Never SF Symbols in the app's own windows.
enum GlyphName: String, CaseIterable {
    case plus, copy, stop, restore, verify, disk, folder, image, clock, archive, more, gear, helper
    case check, cross, pause, trash, chevronRight, chevronDown, chevronLeft, info, notice, moon, plug, page, seal
    case history, health, guide, startable, edit, dot, ring, bar
}

nonisolated struct GlyphShape: Shape {
    let name: GlyphName

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 16
        let ox = rect.midX - 8 * s
        let oy = rect.midY - 8 * s
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: ox + x * s, y: oy + y * s, width: w * s, height: h * s) }
        var path = Path()
        func line(_ points: (CGFloat, CGFloat)...) {
            guard let first = points.first else { return }
            path.move(to: p(first.0, first.1))
            for point in points.dropFirst() { path.addLine(to: p(point.0, point.1)) }
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat = 1.5) {
            path.addRoundedRect(in: r(x, y, w, h), cornerSize: CGSize(width: radius * s, height: radius * s))
        }
        func circle(_ cx: CGFloat, _ cy: CGFloat, _ radius: CGFloat) {
            path.addEllipse(in: r(cx - radius, cy - radius, radius * 2, radius * 2))
        }

        switch name {
        case .plus: line((8, 3), (8, 13)); line((3, 8), (13, 8))
        case .copy:
            // Two pages, the front one ruled: "copy now".
            box(5.5, 2.5, 8, 10); line((3.5, 5), (2.5, 5), (2.5, 14.5), (10.5, 14.5), (10.5, 13.5))
            line((7.5, 6), (11.5, 6)); line((7.5, 8.5), (11.5, 8.5))
        case .stop: box(4, 4, 8, 8, 1)
        case .restore:
            line((8, 10.5), (8, 2.5)); line((5, 5.5), (8, 2.5), (11, 5.5))
            line((2.5, 9), (2.5, 13.5), (13.5, 13.5), (13.5, 9))
        case .verify:
            circle(8, 8, 5.5); line((5.5, 8.2), (7.3, 10), (10.7, 6.3))
        case .disk:
            box(2.5, 4.5, 11, 7, 1.5); line((4.5, 9), (6, 9)); circle(11, 8.5, 0.6)
        case .folder:
            line((2.5, 12.5), (2.5, 4), (6.5, 4), (8, 5.5), (13.5, 5.5), (13.5, 12.5), (2.5, 12.5))
        case .image:
            box(3.5, 2.5, 9, 11, 1.5); circle(8, 8, 2.5); circle(8, 8, 0.4)
        case .clock:
            circle(8, 8, 5.5); line((8, 5), (8, 8), (10.3, 9.5))
        case .archive:
            box(2.5, 3, 11, 3, 1); line((3.5, 6), (3.5, 13), (12.5, 13), (12.5, 6)); line((6.5, 8.5), (9.5, 8.5))
        case .more:
            circle(4, 8, 0.6); circle(8, 8, 0.6); circle(12, 8, 0.6)
        case .gear:
            circle(8, 8, 2.2)
            for i in 0..<8 {
                let a = CGFloat(i) * .pi / 4
                line((8 + cos(a) * 4, 8 + sin(a) * 4), (8 + cos(a) * 5.8, 8 + sin(a) * 5.8))
            }
            circle(8, 8, 4)
        case .helper:
            line((8, 2.5), (13, 4.5), (13, 8), (8, 13.5), (3, 8), (3, 4.5), (8, 2.5)); line((6, 8), (7.5, 9.5), (10.5, 6.5))
        case .check: line((3.5, 8.5), (6.5, 11.5), (12.5, 4.5))
        case .cross: line((4, 4), (12, 12)); line((12, 4), (4, 12))
        case .pause: line((6, 4), (6, 12)); line((10, 4), (10, 12))
        case .trash:
            line((3, 4.5), (13, 4.5)); line((6.5, 4.5), (6.5, 2.5), (9.5, 2.5), (9.5, 4.5))
            line((4.5, 4.5), (5, 13.5), (11, 13.5), (11.5, 4.5))
        case .chevronRight: line((6, 3.5), (10.5, 8), (6, 12.5))
        case .chevronLeft: line((10, 3.5), (5.5, 8), (10, 12.5))
        case .chevronDown: line((3.5, 6), (8, 10.5), (12.5, 6))
        case .info: circle(8, 8, 5.5); line((8, 7.5), (8, 11)); circle(8, 5.2, 0.3)
        case .notice: circle(8, 8, 5.5); line((8, 4.8), (8, 8.8)); circle(8, 11, 0.3)
        case .moon:
            path.addArc(center: p(8, 8), radius: 5.5 * s, startAngle: .degrees(-60), endAngle: .degrees(200), clockwise: false)
            path.addQuadCurve(to: p(8 + 5.5 * cos(-.pi / 3), 8 + 5.5 * sin(-.pi / 3)), control: p(7, 6))
        case .plug:
            line((6, 2.5), (6, 5)); line((10, 2.5), (10, 5)); box(4, 5, 8, 4, 1.5); line((8, 9), (8, 13.5))
        case .page:
            box(3.5, 2.5, 9, 11, 1); line((5.5, 6), (10.5, 6)); line((5.5, 8.5), (10.5, 8.5)); line((5.5, 11), (8.5, 11))
        case .seal:
            // The menu bar mark: a ruled page with the seal of the copy.
            box(2.5, 1.5, 9, 12, 1); line((4.5, 4.5), (9.5, 4.5)); line((4.5, 7), (8, 7))
            circle(11.5, 11.5, 3.5); line((10.2, 11.6), (11.2, 12.6), (13, 10.5))
        case .history:
            line((2.5, 4), (13.5, 4)); line((2.5, 8), (13.5, 8)); line((2.5, 12), (13.5, 12)); line((5.5, 2), (5.5, 14))
        case .health:
            line((2, 8.5), (5, 8.5), (6.5, 5), (9, 12), (10.5, 8.5), (14, 8.5))
        case .guide:
            line((2.5, 3.5), (6.5, 3.5), (8, 5), (8, 13.5), (6.5, 12.5), (2.5, 12.5), (2.5, 3.5))
            line((13.5, 3.5), (9.5, 3.5), (8, 5)); line((8, 13.5), (9.5, 12.5), (13.5, 12.5), (13.5, 3.5))
        case .startable:
            box(2.5, 4.5, 11, 7, 1.5); line((8, 6.5), (8, 9.5)); line((6.5, 7.5), (8, 6.2), (9.5, 7.5))
        case .edit:
            line((3, 13), (3.5, 10.5), (10.5, 3.5), (12.5, 5.5), (5.5, 12.5), (3, 13)); line((9, 5), (11, 7))
        case .dot:
            circle(8, 8, 3)
        case .ring:
            circle(8, 8, 3)
        case .bar:
            line((4, 8), (12, 8))
        }
        return path
    }
}

/// A glyph at a given size, in the current foreground colour.
struct Glyph: View {
    let name: GlyphName
    var size: CGFloat = 16

    init(_ name: GlyphName, size: CGFloat = 16) {
        self.name = name
        self.size = size
    }

    var body: some View {
        Group {
            if name == .dot {
                GlyphShape(name: name).fill()
            } else {
                GlyphShape(name: name).stroke(style: StrokeStyle(lineWidth: Stroke.glyph * size / 16, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension GlyphName {
    /// A template image for the menu bar (macOS tints it).
    func templateImage(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            let path = GlyphShape(name: self).path(in: rect.insetBy(dx: 0.5, dy: 0.5))
            NSColor.black.setStroke()
            let bezier = NSBezierPath(cgPath: path.cgPath)
            bezier.lineWidth = Stroke.glyph * size / 16
            bezier.lineCapStyle = .round
            bezier.lineJoinStyle = .round
            bezier.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}
