// Generates Resources/AppIcon.icns and the menu bar template icon.
// Run: swift tools/make_icons.swift   (from the project root)
import AppKit

let out = URL(fileURLWithPath: "Resources", isDirectory: true)
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int, _ draw: (CGContext, CGFloat) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    draw(ctx.cgContext, CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

/// `outline` clears the secondary layer (the display symbol's screen fill) so it reads as a frame.
func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, outline: Bool = false) -> NSImage {
    let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        .applying(.init(paletteColors: outline ? [color, .clear] : [color]))
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(config)!
}

/// The Ø mark: ring plus a slash that pokes out of it.
func drawMark(_ c: CGContext, center: CGPoint, radius: CGFloat, line: CGFloat, color: CGColor) {
    c.setStrokeColor(color)
    c.setLineWidth(line)
    c.setLineCap(.round)
    c.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    let d = radius * 1.45 / sqrt(2)
    c.move(to: CGPoint(x: center.x - d, y: center.y - d))
    c.addLine(to: CGPoint(x: center.x + d, y: center.y + d))
    c.strokePath()
}

// MARK: App icon (1024 master, macOS icon grid: 824 body, 100 margin)

func appIcon(_ px: CGFloat) -> NSBitmapImageRep {
    render(Int(px)) { c, s in
        let k = s / 1024
        c.scaleBy(x: k, y: k)
        let body = CGRect(x: 100, y: 100, width: 824, height: 824)
        let path = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        c.addPath(path)
        c.setFillColor(NSColor.white.cgColor)
        c.fillPath()
        c.restoreGState()

        c.saveGState()
        c.addPath(path)
        c.clip()
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: [NSColor(white: 1, alpha: 1).cgColor, NSColor(white: 0.93, alpha: 1).cgColor] as CFArray,
                                  locations: [0, 1])!
        c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
        c.restoreGState()

        let center = CGPoint(x: 512, y: 512)
        // Grey cross separating the four quadrants.
        c.setStrokeColor(NSColor(white: 0.78, alpha: 1).cgColor)
        c.setLineWidth(20)
        c.setLineCap(.round)
        for (a, b) in [(CGPoint(x: 512, y: 680), CGPoint(x: 512, y: 840)), (CGPoint(x: 512, y: 184), CGPoint(x: 512, y: 344)),
                       (CGPoint(x: 184, y: 512), CGPoint(x: 344, y: 512)), (CGPoint(x: 680, y: 512), CGPoint(x: 840, y: 512))] {
            c.move(to: a); c.addLine(to: b)
        }
        c.strokePath()

        // Device glyphs, one per quadrant.
        let ink = NSColor(white: 0.1, alpha: 1)
        let glyphs: [(String, CGPoint, NSFont.Weight, Bool)] = [
            ("display", CGPoint(x: 308, y: 716), .medium, true),
            ("bolt.fill", CGPoint(x: 716, y: 716), .regular, false),
            ("speaker.wave.2.fill", CGPoint(x: 308, y: 308), .regular, false),
            ("computermouse", CGPoint(x: 716, y: 308), .medium, false),
        ]
        for (name, p, w, outline) in glyphs {
            let img = symbol(name, size: 150, weight: w, color: ink, outline: outline)
            let fit = min(210 / img.size.width, 210 / img.size.height)
            let size = CGSize(width: img.size.width * fit, height: img.size.height * fit)
            img.draw(in: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height))
        }

        // Black hub with the white Ø.
        c.setShadow(offset: CGSize(width: 0, height: -4), blur: 12, color: NSColor.black.withAlphaComponent(0.25).cgColor)
        c.setFillColor(NSColor(white: 0.09, alpha: 1).cgColor)
        c.fillEllipse(in: CGRect(x: center.x - 140, y: center.y - 140, width: 280, height: 280))
        c.setShadow(offset: .zero, blur: 0, color: nil)
        drawMark(c, center: center, radius: 64, line: 22, color: NSColor.white.cgColor)
    }
}

let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes {
    try appIcon(CGFloat(px)).representation(using: .png, properties: [:])!
        .write(to: iconset.appendingPathComponent("\(name).png"))
}
try appIcon(1024).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("AppIcon-1024.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", out.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()

// MARK: Menu bar template: just the Ø mark at the largest size the menu bar fits (22 pt), black on clear.

let menuBarPoints: CGFloat = 22

func menuBarIcon(_ scale: CGFloat) -> NSBitmapImageRep {
    render(Int(menuBarPoints * scale)) { c, _ in
        c.scaleBy(x: scale, y: scale)
        let mid = menuBarPoints / 2
        drawMark(c, center: CGPoint(x: mid, y: mid), radius: 7.5, line: 2.1, color: NSColor.black.cgColor)
    }
}
try menuBarIcon(1).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("MenuBarIcon.png"))
try menuBarIcon(2).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("MenuBarIcon@2x.png"))
print("Icons written to \(out.path)")
