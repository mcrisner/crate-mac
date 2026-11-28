// Renders Crate's app icon (1024 px master) and writes Resources/AppIcon.icns.
// Run: swift scripts/make-icon.swift
import AppKit

let S: CGFloat = 1024
func color(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func render(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: size / S, y: size / S)

    // macOS icon grid: 824 px body centered in 1024, continuous-corner squircle.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

    // Drop shadow under the body.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    color(0x1B1630).setFill(); squircle.fill()
    ctx.restoreGState()

    // Background: deep night gradient.
    ctx.saveGState()
    squircle.addClip()
    NSGradient(colors: [color(0x2A1F5C), color(0x120E26)])!.draw(in: body, angle: -90)
    // Soft glow behind the records.
    let glow = NSGradient(colors: [color(0xFF6A3D, 0.55), color(0xFF6A3D, 0)])!
    glow.draw(fromCenter: CGPoint(x: 512, y: 520), radius: 0, toCenter: CGPoint(x: 512, y: 520), radius: 420, options: [])

    // Records standing in the crate, back to front.
    func record(cx: CGFloat, cy: CGFloat, r: CGFloat, label: NSColor) {
        let disc = NSBezierPath(ovalIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        color(0x0B0B10).setFill(); disc.fill()
        ctx.restoreGState()
        NSGradient(colors: [color(0x2B2B36), color(0x08080C)])!.draw(in: disc, angle: -60)
        // Grooves.
        color(0xFFFFFF, 0.07).setStroke()
        var rr = r - 18
        while rr > r * 0.42 {
            let g = NSBezierPath(ovalIn: CGRect(x: cx - rr, y: cy - rr, width: 2 * rr, height: 2 * rr))
            g.lineWidth = 2.5; g.stroke(); rr -= 16
        }
        // Sheen.
        ctx.saveGState(); disc.addClip()
        NSGradient(colors: [color(0xFFFFFF, 0.16), color(0xFFFFFF, 0)])!.draw(in: CGRect(x: cx - r, y: cy, width: 2 * r, height: r), angle: -90)
        ctx.restoreGState()
        let lr = r * 0.36
        label.setFill(); NSBezierPath(ovalIn: CGRect(x: cx - lr, y: cy - lr, width: 2 * lr, height: 2 * lr)).fill()
        color(0x0B0B10).setFill(); NSBezierPath(ovalIn: CGRect(x: cx - 9, y: cy - 9, width: 18, height: 18)).fill()
    }
    record(cx: 380, cy: 560, r: 210, label: color(0x7C5CFF))
    record(cx: 644, cy: 575, r: 210, label: color(0x2EC4B6))
    record(cx: 512, cy: 520, r: 230, label: color(0xFF6A3D))

    // Crate front: warm wood slats with a hand-hold cutout.
    let crate = CGRect(x: 170, y: 140, width: 684, height: 330)
    let cratePath = NSBezierPath(roundedRect: crate, xRadius: 36, yRadius: 36)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 30, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    color(0xC9733A).setFill(); cratePath.fill()
    ctx.restoreGState()
    ctx.saveGState(); cratePath.addClip()
    NSGradient(colors: [color(0xF2A65A), color(0xD9783F)])!.draw(in: crate, angle: -90)
    // Slat seams.
    color(0x7A3E1C, 0.35).setFill()
    for y in [250.0, 360.0] { NSBezierPath(rect: CGRect(x: crate.minX, y: y, width: crate.width, height: 6)).fill() }
    // Top highlight.
    color(0xFFFFFF, 0.25).setFill()
    NSBezierPath(rect: CGRect(x: crate.minX, y: crate.maxY - 10, width: crate.width, height: 10)).fill()
    ctx.restoreGState()
    // Hand-hold.
    let hold = NSBezierPath(roundedRect: CGRect(x: 432, y: 385, width: 160, height: 44), xRadius: 22, yRadius: 22)
    color(0x5A2C12, 0.85).setFill(); hold.fill()
    // Down-arrow mark on the crate: "into the crate".
    let arrow = NSBezierPath()
    arrow.move(to: CGPoint(x: 512, y: 190)); arrow.line(to: CGPoint(x: 452, y: 262)); arrow.line(to: CGPoint(x: 492, y: 262))
    arrow.line(to: CGPoint(x: 492, y: 335)); arrow.line(to: CGPoint(x: 532, y: 335)); arrow.line(to: CGPoint(x: 532, y: 262))
    arrow.line(to: CGPoint(x: 572, y: 262)); arrow.close()
    color(0xFFF4E8, 0.92).setFill(); arrow.fill()

    // Inner edge highlight (glass rim).
    squircle.lineWidth = 3
    color(0xFFFFFF, 0.12).setStroke(); squircle.stroke()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! render(size: px).representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
try! render(size: 1024).representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("Resources/AppIcon-1024.png"))
print("iconset written")
