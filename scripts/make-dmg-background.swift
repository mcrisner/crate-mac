// Renders the disk image window background: Resources/dmg-background.tiff
// (640x400 points, 1x + 2x). Dark graphite to match the icon, a teal-to-blue
// arrow from Crate to Applications, and one quiet line of text.
// Run from the repo root: swift scripts/make-dmg-background.swift
import AppKit

let W: CGFloat = 640, H: CGFloat = 400
func color(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func render(_ scale: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Background: graphite, a little lighter at the top.
    NSGradient(starting: color(0x1F2937), ending: color(0x0B0F17))!.draw(in: CGRect(x: 0, y: 0, width: W, height: H), angle: -90)
    // Soft glow behind each icon spot (icons sit at y = 190 from the top).
    for cx in [CGFloat(170), 470] {
        let g = NSGradient(colors: [color(0x38BDF8, 0.10), color(0x38BDF8, 0)])!
        g.draw(fromCenter: CGPoint(x: cx, y: H - 190), radius: 0, toCenter: CGPoint(x: cx, y: H - 190), radius: 130, options: [])
    }

    // Arrow between the icons.
    let y = H - 190, x0: CGFloat = 268, x1: CGFloat = 372
    let shaft = NSBezierPath()
    shaft.move(to: CGPoint(x: x0, y: y)); shaft.line(to: CGPoint(x: x1, y: y))
    shaft.move(to: CGPoint(x: x1 - 14, y: y + 13)); shaft.line(to: CGPoint(x: x1, y: y)); shaft.line(to: CGPoint(x: x1 - 14, y: y - 13))
    shaft.lineWidth = 6; shaft.lineCapStyle = .round; shaft.lineJoinStyle = .round
    ctx.saveGState()
    ctx.addPath(shaft.cgPath); ctx.setLineWidth(6); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    NSGradient(starting: color(0x34D399), ending: color(0x0EA5E9))!.draw(in: CGRect(x: x0 - 4, y: y - 20, width: x1 - x0 + 8, height: 40), angle: 0)
    ctx.restoreGState()

    // Caption.
    let p = NSMutableParagraphStyle(); p.alignment = .center
    let s = NSAttributedString(string: "Drag Crate into Applications, then open it", attributes: [
        .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.7), .paragraphStyle: p])
    s.draw(in: CGRect(x: 0, y: 62, width: W, height: 22))

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let img = NSImage(size: NSSize(width: W, height: H))
img.addRepresentation(render(1)); img.addRepresentation(render(2))
try! img.tiffRepresentation(using: .lzw, factor: 0)!.write(to: URL(fileURLWithPath: "Resources/dmg-background.tiff"))
try! render(2).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/dmg-background-preview.png"))
print("Resources/dmg-background.tiff")
