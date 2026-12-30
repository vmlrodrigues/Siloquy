// Run from ios with 'swift EmberIcon.swift' to render the app asset.
// Matches the five tilted bars in the Siloquy wordmark.
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation

let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
                    bytesPerRow: 4096, space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func colour(_ hex: Int) -> CGColor {
    CGColor(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}
func gradient(_ colours: [Int], _ top: CGFloat, _ bottom: CGFloat) {
    let fill = CGGradient(colorsSpace: rgb, colors: colours.map(colour) as CFArray, locations: nil)!
    ctx.drawLinearGradient(fill, start: CGPoint(x: 380, y: top), end: CGPoint(x: 590, y: bottom),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
gradient([0x38342F, 0x201D1A, 0x120F0C], 1024, 0)
ctx.translateBy(x: 512, y: 512)
ctx.rotate(by: -.pi / 15)
ctx.scaleBy(x: 1.15, y: 1.15)
for (index, length) in [130, 330, 470, 250, 90].enumerated() {
    let rect = CGRect(x: (index - 2) * 120 - 35, y: -length / 2 - 35, width: 70, height: length + 70)
    let bar = CGPath(roundedRect: rect, cornerWidth: 35, cornerHeight: 35, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: colour(0x120F0C))
    ctx.addPath(bar)
    ctx.setFillColor(colour(0xEF471B))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(bar)
    ctx.clip()
    let fill = CGGradient(colorsSpace: rgb, colors: [colour(0xFF9566), colour(0xFF7142), colour(0xF04C1A)] as CFArray, locations: nil)!
    ctx.drawLinearGradient(fill, start: CGPoint(x: -100, y: 270), end: CGPoint(x: 100, y: -270),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}
let url = URL(fileURLWithPath: "Siloquy/Assets.xcassets/AppIcon.appiconset/Icon-1024.png")
let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(output, ctx.makeImage()!, nil)
precondition(CGImageDestinationFinalize(output))
