// Clonewell's app icon, drawn as vector artwork with Core Graphics.
// Renders the 1024 pt master to PDF (vector) and PNG (for Icon Composer's AppIcon.icon).
//
//   swift design/icon/render_icon.swift <output-folder>
//
// The idea: a ledger page (bone paper, ruled lines, an oxblood margin rule, entries with dates in
// the margin) laid over the copy of itself, on an oxblood field. The palette of the app comes from it.
import AppKit
import CoreGraphics

let size: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let oxblood = color(0x6E1F24)
let oxbloodDeep = color(0x581820)
let oxbloodRule = color(0x8E2C2F)
let bone = color(0xF4EFE4)
let boneShade = color(0xE3DACA)
let rule = color(0xCFC5B3)
let ink = color(0x2B2521)

func draw(in ctx: CGContext) {
    // Field: oxblood, a touch deeper at the foot.
    let field = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [oxblood, oxbloodDeep] as CFArray,
                           locations: [0, 1])!
    ctx.drawLinearGradient(field, start: CGPoint(x: 0, y: size), end: CGPoint(x: 0, y: 0), options: [])

    // The copy behind: the same page, set back and turned a little.
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 540)
    ctx.rotate(by: -5 * .pi / 180)
    ctx.translateBy(x: -512, y: -540)
    let back = CGRect(x: 318, y: 214, width: 470, height: 640)
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 24, color: color(0x000000, 0.25))
    ctx.addPath(CGPath(roundedRect: back, cornerWidth: 16, cornerHeight: 16, transform: nil))
    ctx.setFillColor(boneShade)
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    ctx.setStrokeColor(color(0xC2B7A3))
    ctx.setLineWidth(4)
    for i in 0..<7 {
        let y = back.maxY - 120 - CGFloat(i) * 66
        ctx.move(to: CGPoint(x: back.minX + 28, y: y))
        ctx.addLine(to: CGPoint(x: back.maxX - 28, y: y))
    }
    ctx.strokePath()
    ctx.restoreGState()

    // The page in front.
    let page = CGRect(x: 256, y: 176, width: 470, height: 640)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 34, color: color(0x000000, 0.32))
    ctx.addPath(CGPath(roundedRect: page, cornerWidth: 16, cornerHeight: 16, transform: nil))
    ctx.setFillColor(bone)
    ctx.fillPath()
    ctx.restoreGState()

    // Ruled lines.
    let marginX = page.minX + 104
    let firstRule = page.maxY - 132
    let gap: CGFloat = 70
    ctx.setStrokeColor(rule)
    ctx.setLineWidth(4)
    for i in 0..<7 {
        let y = firstRule - CGFloat(i) * gap
        ctx.move(to: CGPoint(x: page.minX + 26, y: y))
        ctx.addLine(to: CGPoint(x: page.maxX - 26, y: y))
    }
    ctx.strokePath()
    // A double rule under the heading, as in a ledger.
    ctx.setStrokeColor(ink)
    ctx.setLineWidth(5)
    ctx.move(to: CGPoint(x: page.minX + 26, y: page.maxY - 70)); ctx.addLine(to: CGPoint(x: page.maxX - 26, y: page.maxY - 70))
    ctx.strokePath()
    ctx.setLineWidth(2.5)
    ctx.move(to: CGPoint(x: page.minX + 26, y: page.maxY - 82)); ctx.addLine(to: CGPoint(x: page.maxX - 26, y: page.maxY - 82))
    ctx.strokePath()

    // The oxblood margin rule.
    ctx.setStrokeColor(oxbloodRule)
    ctx.setLineWidth(6)
    ctx.move(to: CGPoint(x: marginX, y: page.minY + 30))
    ctx.addLine(to: CGPoint(x: marginX, y: page.maxY - 30))
    ctx.strokePath()

    // Entries: dates in the margin, lines of record to the right.
    let lengths: [CGFloat] = [250, 196, 270, 150, 228, 0, 0]
    for (i, length) in lengths.enumerated() {
        let y = firstRule - CGFloat(i) * gap + 16
        ctx.setFillColor(color(0x2B2521, 0.78))
        // Date in the margin.
        ctx.addPath(CGPath(roundedRect: CGRect(x: page.minX + 30, y: y, width: 48, height: 13), cornerWidth: 6.5,
                           cornerHeight: 6.5, transform: nil))
        ctx.fillPath()
        guard length > 0 else { continue }
        ctx.setFillColor(color(0x2B2521, 0.62))
        ctx.addPath(CGPath(roundedRect: CGRect(x: marginX + 26, y: y, width: length, height: 13), cornerWidth: 6.5,
                           cornerHeight: 6.5, transform: nil))
        ctx.fillPath()
    }

    // The newest entry, in oxblood.
    let lastY = firstRule - 5 * gap + 16
    ctx.setFillColor(oxblood)
    ctx.addPath(CGPath(roundedRect: CGRect(x: marginX + 26, y: lastY, width: 120, height: 13), cornerWidth: 6.5,
                       cornerHeight: 6.5, transform: nil))
    ctx.fillPath()

    // The seal: an oxblood disc on the page's corner holding two stacked pages, the copy.
    let center = CGPoint(x: page.maxX - 18, y: page.minY + 40)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: color(0x000000, 0.35))
    ctx.setFillColor(oxblood)
    ctx.fillEllipse(in: CGRect(x: center.x - 104, y: center.y - 104, width: 208, height: 208))
    ctx.restoreGState()
    ctx.setStrokeColor(bone)
    ctx.setLineWidth(6)
    ctx.strokeEllipse(in: CGRect(x: center.x - 84, y: center.y - 84, width: 168, height: 168))
    // Two small pages, one behind the other.
    let small = CGSize(width: 62, height: 78)
    ctx.setLineWidth(9)
    ctx.setLineJoin(.round)
    ctx.addPath(CGPath(roundedRect: CGRect(x: center.x - 16, y: center.y - 22, width: small.width, height: small.height),
                       cornerWidth: 8, cornerHeight: 8, transform: nil))
    ctx.strokePath()
    ctx.setFillColor(bone)
    ctx.addPath(CGPath(roundedRect: CGRect(x: center.x - 46, y: center.y - 56, width: small.width, height: small.height),
                       cornerWidth: 8, cornerHeight: 8, transform: nil))
    ctx.fillPath()
    ctx.setStrokeColor(oxblood)
    ctx.setLineWidth(5)
    for i in 0..<3 {
        let ry = center.y - 56 + small.height - 22 - CGFloat(i) * 17
        ctx.move(to: CGPoint(x: center.x - 34, y: ry))
        ctx.addLine(to: CGPoint(x: center.x - 46 + small.width - 12, y: ry))
    }
    ctx.strokePath()
}

let output = CommandLine.arguments.dropFirst().first ?? "."
let pdfURL = URL(fileURLWithPath: output).appendingPathComponent("clonewell-icon.pdf")
var box = CGRect(x: 0, y: 0, width: size, height: size)
if let pdf = CGContext(pdfURL as CFURL, mediaBox: &box, nil) {
    pdf.beginPDFPage(nil)
    draw(in: pdf)
    pdf.endPDFPage()
    pdf.closePDF()
}
for (name, pixels) in [("clonewell.png", 1024), ("clonewell-256.png", 256), ("clonewell-64.png", 64)] {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.scaleBy(x: CGFloat(pixels) / size, y: CGFloat(pixels) / size)
    draw(in: ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
}
print("Wrote icon to \(output)")
