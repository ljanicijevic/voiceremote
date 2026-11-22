// Draws the VoiceRemote app icon with Core Graphics (no external artwork).
//
//   swiftc -O scripts/make-icon.swift -o .build/make-icon
//   .build/make-icon <variant> <pixels> <out.png>        one PNG
//   .build/make-icon <variant> --icns Resources/AppIcon.icns
//
// Variants: midnight, ember, paper.
import AppKit
import CoreGraphics

struct Palette {
    var backgroundTop: CGColor
    var backgroundBottom: CGColor
    var glow: CGColor?
    var bodyTop: CGColor
    var bodyBottom: CGColor
    var glassTop: CGColor
    var glassBottom: CGColor
    var buttons: CGColor
    var accent: CGColor
    var waveStart: CGColor
    var waveEnd: CGColor
    var edge: CGColor
}

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

let palettes: [String: Palette] = [
    "midnight": Palette(backgroundTop: rgb(0x2B3A9F), backgroundBottom: rgb(0x0C1033), glow: rgb(0x8B6CFF, 0.55),
                        bodyTop: rgb(0xF2F4F7), bodyBottom: rgb(0xB9BEC7), glassTop: rgb(0x34363C), glassBottom: rgb(0x0D0E11),
                        buttons: rgb(0x2A2C31), accent: rgb(0xFF4D6D), waveStart: rgb(0x5EE7FF), waveEnd: rgb(0xB18CFF),
                        edge: rgb(0xFFFFFF, 0.55)),
    "ember": Palette(backgroundTop: rgb(0xFF8A5B), backgroundBottom: rgb(0xD9304F), glow: rgb(0xFFD27A, 0.45),
                     bodyTop: rgb(0x2E3035), bodyBottom: rgb(0x121316), glassTop: rgb(0x4A4D55), glassBottom: rgb(0x1A1B1F),
                     buttons: rgb(0xE9EAEE), accent: rgb(0xFFD166), waveStart: rgb(0xFFFFFF), waveEnd: rgb(0xFFE3B3),
                     edge: rgb(0xFFFFFF, 0.25)),
    "paper": Palette(backgroundTop: rgb(0xFBFBFD), backgroundBottom: rgb(0xDADDE3), glow: nil,
                     bodyTop: rgb(0x3A3C42), bodyBottom: rgb(0x141518), glassTop: rgb(0x55585F), glassBottom: rgb(0x1E1F23),
                     buttons: rgb(0xD8DADF), accent: rgb(0xFF453A), waveStart: rgb(0xFF453A), waveEnd: rgb(0xFF9F0A),
                     edge: rgb(0xFFFFFF, 0.2)),
]

func gradient(_ a: CGColor, _ b: CGColor) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [a, b] as CFArray, locations: [0, 1])!
}

/// Draws the icon into a 1024x1024 coordinate space (y up).
func draw(_ p: Palette, in ctx: CGContext) {
    // Big Sur icon grid: 824pt rounded square centred on a 1024 canvas, with a soft drop shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35))
    ctx.addPath(tilePath); ctx.setFillColor(p.backgroundBottom); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    ctx.drawLinearGradient(gradient(p.backgroundTop, p.backgroundBottom), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    if let glow = p.glow {
        ctx.drawRadialGradient(gradient(glow, glow.copy(alpha: 0)!), startCenter: CGPoint(x: 540, y: 600), startRadius: 0,
                               endCenter: CGPoint(x: 540, y: 600), endRadius: 430, options: [])
    }
    // Subtle top sheen.
    ctx.drawLinearGradient(gradient(rgb(0xFFFFFF, 0.14), rgb(0xFFFFFF, 0)), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])

    // The remote: tilted, with its microphone at the top edge.
    let center = CGPoint(x: 420, y: 425)
    let angle: CGFloat = -0.36                                  // radians; negative = top leans right, pointing up-right
    let w: CGFloat = 220, h: CGFloat = 530
    let body = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 74, cornerHeight: 74, transform: nil)

    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angle)

    // Shadow under the remote.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 10, height: -22), blur: 40, color: rgb(0x000000, 0.45))
    ctx.addPath(bodyPath); ctx.setFillColor(p.bodyBottom); ctx.fillPath()
    ctx.restoreGState()

    // Body.
    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()
    ctx.drawLinearGradient(gradient(p.bodyTop, p.bodyBottom), start: CGPoint(x: -w / 2, y: h / 2), end: CGPoint(x: w / 2, y: -h / 2), options: [])

    // Glass touch surface (top 40%).
    let split = h / 2 - h * 0.40
    ctx.saveGState()
    ctx.clip(to: CGRect(x: -w, y: split, width: 2 * w, height: h))
    ctx.drawLinearGradient(gradient(p.glassTop, p.glassBottom), start: CGPoint(x: 0, y: h / 2), end: CGPoint(x: 0, y: split), options: [])
    // Diagonal reflection across the glass.
    let sheen = CGMutablePath()
    sheen.move(to: CGPoint(x: -w / 2, y: split + 40))
    sheen.addLine(to: CGPoint(x: -w / 2, y: h / 2))
    sheen.addLine(to: CGPoint(x: w * 0.05, y: h / 2))
    sheen.closeSubpath()
    ctx.addPath(sheen); ctx.setFillColor(rgb(0xFFFFFF, 0.08)); ctx.fillPath()
    ctx.restoreGState()
    // Seam between glass and body.
    ctx.setStrokeColor(rgb(0x000000, 0.35)); ctx.setLineWidth(4)
    ctx.move(to: CGPoint(x: -w, y: split)); ctx.addLine(to: CGPoint(x: w, y: split)); ctx.strokePath()
    ctx.restoreGState()

    // Rim highlight.
    ctx.addPath(bodyPath); ctx.setStrokeColor(p.edge); ctx.setLineWidth(5); ctx.strokePath()

    // Buttons: two on top, mic (accent) + play below, volume pill on the right.
    func circle(_ c: CGPoint, _ r: CGFloat, _ color: CGColor) {
        ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)); ctx.setFillColor(color); ctx.fillPath()
    }
    let row1 = split - 72, row2 = split - 172
    circle(CGPoint(x: -52, y: row1), 33, p.buttons)
    circle(CGPoint(x: 52, y: row1), 33, p.buttons)
    circle(CGPoint(x: -52, y: row2), 33, p.accent)
    let pill = CGRect(x: 52 - 30, y: row2 - 120, width: 60, height: 154)
    ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 30, cornerHeight: 30, transform: nil)); ctx.setFillColor(p.buttons); ctx.fillPath()
    circle(CGPoint(x: -52, y: row2 - 100), 33, p.buttons)

    // Tiny mic glyph on the accent button.
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.95)); ctx.setLineWidth(6); ctx.setLineCap(.round)
    ctx.addPath(CGPath(roundedRect: CGRect(x: -52 - 9, y: row2 - 4, width: 18, height: 26), cornerWidth: 9, cornerHeight: 9, transform: nil))
    ctx.strokePath()
    ctx.addArc(center: CGPoint(x: -52, y: row2 + 6), radius: 17, startAngle: .pi * 1.1, endAngle: .pi * 1.9, clockwise: false)
    ctx.strokePath()
    ctx.move(to: CGPoint(x: -52, y: row2 - 11)); ctx.addLine(to: CGPoint(x: -52, y: row2 - 20)); ctx.strokePath()

    ctx.restoreGState()

    // Voice waves leaving the top of the remote, aimed where it points.
    let top = CGPoint(x: center.x - sin(angle) * (h / 2 - 10), y: center.y + cos(angle) * (h / 2 - 10))
    let pointing = CGFloat.pi / 2 + angle
    let radii: [CGFloat] = [92, 152, 212]
    for (i, r) in radii.enumerated() {
        let t = CGFloat(i) / CGFloat(radii.count - 1)
        let color = p.waveStart.blended(with: p.waveEnd, t)
        ctx.setStrokeColor(color.copy(alpha: 1 - 0.18 * t)!)
        ctx.setLineWidth(36 - 8 * t)
        ctx.setLineCap(.round)
        ctx.addArc(center: top, radius: r, startAngle: pointing - 0.62, endAngle: pointing + 0.62, clockwise: false)
        ctx.strokePath()
    }
    ctx.restoreGState()
}

extension CGColor {
    func blended(with other: CGColor, _ t: CGFloat) -> CGColor {
        let a = components ?? [0, 0, 0, 1], b = other.components ?? [0, 0, 0, 1]
        return CGColor(srgbRed: a[0] + (b[0] - a[0]) * t, green: a[1] + (b[1] - a[1]) * t, blue: a[2] + (b[2] - a[2]) * t, alpha: 1)
    }
}

func render(_ variant: String, pixels: Int) -> Data {
    let palette = palettes[variant] ?? palettes["midnight"]!
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    draw(palette, in: ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: make-icon <midnight|ember|paper> <pixels> <out.png> | make-icon <variant> --icns <out.icns>")
    exit(64)
}
let variant = args[1]
if args[2] == "--icns", args.count >= 4 {
    let out = URL(fileURLWithPath: args[3])
    let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceRemote.iconset")
    try? FileManager.default.removeItem(at: iconset)
    try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for size in [16, 32, 128, 256, 512] {
        try! render(variant, pixels: size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
        try! render(variant, pixels: size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
    try! p.run(); p.waitUntilExit()
    try? FileManager.default.removeItem(at: iconset)
    print(p.terminationStatus == 0 ? "wrote \(out.path)" : "iconutil failed")
    exit(p.terminationStatus)
} else {
    let pixels = Int(args[2]) ?? 1024
    try! render(variant, pixels: pixels).write(to: URL(fileURLWithPath: args.count > 3 ? args[3] : "icon.png"))
}
