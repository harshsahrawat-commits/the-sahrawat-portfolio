// Draws the app icon: a jet-black rounded square with "TSP" in lime, in Bricolage Grotesque.
// Usage: swift scripts/make-icon.swift <font.ttf> <output.iconset>
import AppKit
import CoreText

let args = CommandLine.arguments
guard args.count == 3 else { print("usage: make-icon <font.ttf> <out.iconset>"); exit(1) }
CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: args[1]) as CFURL, .process, nil)
let out = URL(fileURLWithPath: args[2])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func font(_ size: CGFloat) -> NSFont {
    let wght = 0x77676874, opsz = 0x6F70737A
    let d = NSFontDescriptor(fontAttributes: [.family: "Bricolage Grotesque",
        NSFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wght: 800, opsz: 96]])
    return NSFont(descriptor: d, size: size) ?? NSFont.systemFont(ofSize: size, weight: .black)
}

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.09
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let lime = NSColor(red: 0xC6 / 255, green: 0xF4 / 255, blue: 0x32 / 255, alpha: 1)
    let ink = NSColor(red: 0x0A / 255, green: 0x0A / 255, blue: 0x0A / 255, alpha: 1)
    // Hard shadow in lime, then the black tile.
    let shadow = NSBezierPath(roundedRect: rect.offsetBy(dx: s * 0.025, dy: -s * 0.025), xRadius: s * 0.2, yRadius: s * 0.2)
    lime.setFill(); shadow.fill()
    let tile = NSBezierPath(roundedRect: rect, xRadius: s * 0.2, yRadius: s * 0.2)
    ink.setFill(); tile.fill()
    let text = NSAttributedString(string: "TSP", attributes: [.font: font(s * 0.3), .foregroundColor: lime, .kern: -s * 0.006])
    let size = text.size()
    text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2 - s * 0.01))
    // A small up-arrow mark under the letters.
    let bar = NSBezierPath(roundedRect: NSRect(x: rect.midX - s * 0.12, y: rect.minY + s * 0.17, width: s * 0.24, height: s * 0.035), xRadius: s * 0.017, yRadius: s * 0.017)
    lime.setFill(); bar.fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
print("icon written")
