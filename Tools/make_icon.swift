// Renders the Latch app icon into an .appiconset.
// Usage: swift Tools/make_icon.swift Latch/Assets.xcassets/AppIcon.appiconset
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func drawIcon(_ ctx: CGContext, size: CGFloat) {
    let s = size / 1024
    ctx.scaleBy(x: s, y: s)

    // macOS icon grid: 824pt body centred on a 1024 canvas.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.45))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x15141B))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let background = CGGradient(colorsSpace: space, colors: [color(0x2B2445), color(0x15141B)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    let glow = CGGradient(colorsSpace: space, colors: [color(0xA277FF, 0.35), color(0xA277FF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 560), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 560), endRadius: 420, options: [])
    ctx.restoreGState()

    // Hairline rim.
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 184, cornerHeight: 184, transform: nil))
    ctx.setStrokeColor(color(0xEDECEE, 0.12))
    ctx.setLineWidth(4)
    ctx.strokePath()

    let lavender = CGGradient(colorsSpace: space, colors: [color(0xC3A6FF), color(0xA277FF), color(0x7E55E0)] as CFArray,
                              locations: [0, 0.55, 1])!

    func fill(_ path: CGPath, gradient: CGGradient, from: CGPoint, to: CGPoint) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.drawLinearGradient(gradient, start: from, end: to, options: [])
        ctx.restoreGState()
    }

    // An "L" whose foot is a bolt, held by a keeper strap in Aura green.
    let keeperPlate = CGPath(roundedRect: CGRect(x: 604, y: 246, width: 136, height: 204), cornerWidth: 40, cornerHeight: 40, transform: nil)
    ctx.addPath(keeperPlate)
    ctx.setFillColor(color(0x221D36))
    ctx.fillPath()
    ctx.addPath(keeperPlate)
    ctx.setStrokeColor(color(0xA277FF, 0.45))
    ctx.setLineWidth(6)
    ctx.strokePath()

    let letter = CGMutablePath()
    letter.addRoundedRect(in: CGRect(x: 284, y: 300, width: 104, height: 440), cornerWidth: 52, cornerHeight: 52)
    letter.addRoundedRect(in: CGRect(x: 284, y: 300, width: 420, height: 104), cornerWidth: 52, cornerHeight: 52)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: color(0x000000, 0.5))
    fill(letter, gradient: lavender, from: CGPoint(x: 284, y: 740), to: CGPoint(x: 704, y: 300))
    ctx.restoreGState()

    let highlight = CGMutablePath()
    highlight.addRoundedRect(in: CGRect(x: 306, y: 420, width: 12, height: 290), cornerWidth: 6, cornerHeight: 6)
    ctx.addPath(highlight)
    ctx.setFillColor(color(0xFFFFFF, 0.25))
    ctx.fillPath()

    let strap = CGPath(roundedRect: CGRect(x: 640, y: 270, width: 64, height: 164), cornerWidth: 30, cornerHeight: 30, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: -6, height: -4), blur: 14, color: color(0x000000, 0.55))
    fill(strap, gradient: CGGradient(colorsSpace: space, colors: [color(0xB8FFE8), color(0x61FFCA)] as CFArray, locations: [0, 1])!,
         from: CGPoint(x: 640, y: 434), to: CGPoint(x: 704, y: 270))
    ctx.restoreGState()

}

let sizes: [(String, Int)] = [
    ("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
    ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024),
]
var images: [[String: String]] = []
for (name, pixels) in sizes {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    drawIcon(ctx, size: CGFloat(pixels))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    let file = "icon_\(name).png"
    try! rep.representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent(file))
    let parts = name.split(separator: "@")
    images.append(["idiom": "mac", "size": String(parts[0]), "scale": parts.count > 1 ? "2x" : "1x", "filename": file])
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: outDir.appendingPathComponent("Contents.json"))
print("wrote \(outDir.path)")
