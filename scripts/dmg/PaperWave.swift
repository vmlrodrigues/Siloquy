import AppKit

// Finder draws the icons and labels. Keep the wave aligned with the icon
// centres in package.py and leave a little bleed around the 720 × 460 window.
let paper = NSColor(srgbRed: 206 / 255, green: 200 / 255, blue: 189 / 255, alpha: 1)
let orange = NSColor(srgbRed: 233 / 255, green: 77 / 255, blue: 34 / 255, alpha: 1)
let ink = NSColor(srgbRed: 35 / 255, green: 34 / 255, blue: 31 / 255, alpha: 1)
let secondary = NSColor(srgbRed: 73 / 255, green: 69 / 255, blue: 63 / 255, alpha: 1)
let width = 744
let height = 480

func font(_ size: CGFloat, _ weight: NSFont.Weight, rounded: Bool = true) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    if rounded, let desc = base.fontDescriptor.withDesign(.rounded) {
        return NSFont(descriptor: desc, size: size) ?? base
    }
    return base
}

func label(_ value: String, _ type: NSFont, _ color: NSColor, _ kern: CGFloat) -> NSAttributedString {
    NSAttributedString(string: value, attributes: [.font: type, .foregroundColor: color, .kern: kern])
}

func draw(_ text: NSAttributedString, _ x: CGFloat, _ y: CGFloat) {
    let size = text.size()
    text.draw(at: CGPoint(x: x - size.width / 2, y: y - size.height / 2))
}

func paint(_ context: CGContext) {
    paper.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    context.setShouldAntialias(true)
    context.setShouldSmoothFonts(false)
    context.setLineWidth(1.16)
    for i in 0..<30 {
        let t = CGFloat(i) / 29
        let y = 211 - 44 * t
        context.beginPath()
        context.move(to: CGPoint(x: -16, y: 105 + 172 * t))
        context.addCurve(
            to: CGPoint(x: 158, y: y), control1: CGPoint(x: 40, y: 98 + 200 * t),
            control2: CGPoint(x: 65, y: 304 - 235 * t))
        context.addCurve(
            to: CGPoint(x: 312, y: 191), control1: CGPoint(x: 251, y: 2 * y - 304 + 235 * t),
            control2: CGPoint(x: 240, y: 106 + 163 * t))
        let z = 174 + 48 * t
        context.move(to: CGPoint(x: 408, y: 191))
        context.addCurve(
            to: CGPoint(x: 590, y: z), control1: CGPoint(x: 471, y: 191 - 119 * t),
            control2: CGPoint(x: 502, y: 330 - 240 * t))
        context.addCurve(
            to: CGPoint(x: 740, y: 84 + 182 * t), control1: CGPoint(x: 678, y: 2 * z - 330 + 240 * t),
            control2: CGPoint(x: 688, y: 62 + 265 * t))
        context.setStrokeColor(orange.withAlphaComponent((0.67 + 0.27 * t) * 0.82).cgColor)
        context.strokePath()
    }
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setStrokeColor(orange.cgColor)
    context.setLineWidth(5.18)
    context.move(to: CGPoint(x: 321, y: 191))
    context.addLine(to: CGPoint(x: 397, y: 191))
    context.move(to: CGPoint(x: 376, y: 170))
    context.addLine(to: CGPoint(x: 397, y: 191))
    context.addLine(to: CGPoint(x: 376, y: 212))
    context.strokePath()

    let wordmark = label("Siloquy", font(26, .bold), ink, -0.82)
    let markX = 360 - (wordmark.size().width + 44) / 2 + 18
    context.saveGState()
    context.translateBy(x: markX, y: 65)
    context.rotate(by: .pi / 15)
    context.scaleBy(x: 1.15, y: 1.15)
    context.setLineWidth(3.5)
    let bars: [CGFloat] = [3.25, 8.25, 11.75, 6.25, 2.25]
    for (i, h) in bars.enumerated() {
        let x = CGFloat(i - 2) * 6
        context.move(to: CGPoint(x: x, y: -h))
        context.addLine(to: CGPoint(x: x, y: h))
    }
    context.strokePath()
    context.restoreGState()
    draw(wordmark, 382, 65)
    draw(label("Drag Siloquy to Applications", font(23.5, .bold), ink, -0.62), 360, 340)
    draw(
        label(
            "Then eject the disk and open Siloquy from Applications.", font(15, .regular, rounded: false),
            secondary, -0.12), 360, 374)
}

for ratio in [1, 2] {
    let cg = CGContext(
        data: nil, width: width * ratio, height: height * ratio, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    cg.translateBy(x: 0, y: CGFloat(height * ratio))
    cg.scaleBy(x: CGFloat(ratio), y: -CGFloat(ratio))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    paint(cg)
    NSGraphicsContext.restoreGraphicsState()
    let rep = NSBitmapImageRep(cgImage: cg.makeImage()!)
    rep.size = NSSize(width: width, height: height)
    let file = ratio == 1 ? "PaperWave" : "PaperWave@2x"
    try rep.representation(
        using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue])!.write(
            to: URL(fileURLWithPath: file + ".tiff"))
}
