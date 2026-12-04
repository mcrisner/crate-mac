// Renders Crate's app icon ("Night": a teal record with a download arrow in its label).
//
// Writes an Icon Composer bundle, Resources/AppIcon.icon (layers + icon.json), which
// scripts/build-app.sh compiles with actool so macOS 26+ draws it as a native
// Liquid Glass icon instead of a legacy icon inset on a grey plate. Also writes a
// flattened Resources/AppIcon-1024.png preview and a fallback Resources/AppIcon.icns.
//
// Run from the repo root: swift scripts/make-icon.swift
import AppKit

let S: CGFloat = 1024   // Icon Composer canvas; the system applies the squircle mask.

func color(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}
func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(ovalIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
}

// Palette.
let bgTop: UInt32 = 0x1F2937, bgBottom: UInt32 = 0x0B0F17
let discA: UInt32 = 0x34D399, discB: UInt32 = 0x0EA5E9

// Geometry on the full-bleed canvas.
let disc = (cx: CGFloat(512), cy: CGFloat(512), r: CGFloat(372))
let labelR = disc.r * 0.36

func bitmap(_ size: CGFloat, _ draw: (CGContext) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: size / S, y: size / S)
    draw(ctx)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func drawBackground(_ ctx: CGContext) {
    NSGradient(colors: [color(bgTop), color(bgBottom)])!.draw(in: CGRect(x: 0, y: 0, width: S, height: S), angle: -90)
}

func drawRecord(_ ctx: CGContext) {
    let (cx, cy, r) = disc
    ctx.saveGState()
    let outer = circle(cx, cy, r)
    let label = circle(cx, cy, labelR)
    let ring = NSBezierPath(); ring.append(outer); ring.append(label); ring.windingRule = .evenOdd
    ctx.saveGState(); ring.addClip()
    NSGradient(colors: [color(discA), color(discB)])!.draw(in: outer, angle: -60)
    color(bgBottom, 0.22).setStroke()
    for rr in stride(from: r - 56, to: r * 0.42, by: -46) {
        let g = circle(cx, cy, rr); g.lineWidth = 5; g.stroke()
    }
    ctx.restoreGState()
    ctx.restoreGState()
}

// Download arrow centred in the label, stroked in the record's gradient.
func drawArrow(_ ctx: CGContext) {
    let (cx, cy, _) = disc
    let u = labelR / 100
    let a = NSBezierPath()
    a.move(to: CGPoint(x: cx, y: cy + 50 * u)); a.line(to: CGPoint(x: cx, y: cy - 46 * u))
    a.move(to: CGPoint(x: cx - 40 * u, y: cy - 6 * u)); a.line(to: CGPoint(x: cx, y: cy - 46 * u)); a.line(to: CGPoint(x: cx + 40 * u, y: cy - 6 * u))
    ctx.saveGState()
    ctx.addPath(a.cgPath); ctx.setLineWidth(24 * u); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    NSGradient(colors: [color(discA), color(discB)])!.draw(in: CGRect(x: cx - labelR, y: cy - labelR, width: 2 * labelR, height: 2 * labelR), angle: -60)
    ctx.restoreGState()
}

// Flattened version for the preview PNG and the legacy .icns: squircle on the 824 px grid.
func squircle(_ r: CGRect, n: CGFloat = 4) -> NSBezierPath {
    let p = NSBezierPath()
    for i in 0...720 {
        let t = CGFloat(i) / 720 * 2 * .pi
        let ct = cos(t), st = sin(t)
        let pt = CGPoint(x: r.midX + r.width / 2 * (ct >= 0 ? 1 : -1) * pow(abs(ct), 2 / n),
                         y: r.midY + r.height / 2 * (st >= 0 ? 1 : -1) * pow(abs(st), 2 / n))
        i == 0 ? p.move(to: pt) : p.line(to: pt)
    }
    p.close()
    return p
}
func drawFlat(_ ctx: CGContext) {
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let sq = squircle(body)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    color(bgBottom).setFill(); sq.fill()
    ctx.restoreGState()
    ctx.saveGState(); sq.addClip()
    ctx.translateBy(x: 100, y: 100); ctx.scaleBy(x: 824 / S, y: 824 / S)
    drawBackground(ctx)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 40, color: NSColor.black.withAlphaComponent(0.5).cgColor)
    drawRecord(ctx)
    ctx.restoreGState()
    drawArrow(ctx)
    ctx.restoreGState()
    ctx.saveGState(); sq.addClip()
    sq.lineWidth = 4; color(0xFFFFFF, 0.18).setStroke(); sq.stroke()
    NSGradient(colors: [color(0xFFFFFF, 0.14), color(0xFFFFFF, 0)])!.draw(in: CGRect(x: 100, y: 600, width: 824, height: 324), angle: -90)
    ctx.restoreGState()
}

func png(_ rep: NSBitmapImageRep, _ url: URL) { try! rep.representation(using: .png, properties: [:])!.write(to: url) }
func hexComponents(_ hex: UInt32) -> String {
    let f = { (v: UInt32) in String(format: "%.5f", Double(v & 0xff) / 255) }
    return "srgb:\(f(hex >> 16)),\(f(hex >> 8)),\(f(hex)),1.00000"
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let fm = FileManager.default

// 1. Icon Composer bundle.
let icon = root.appendingPathComponent("Resources/AppIcon.icon")
try? fm.removeItem(at: icon)
try! fm.createDirectory(at: icon.appendingPathComponent("Assets"), withIntermediateDirectories: true)
png(bitmap(S, drawRecord), icon.appendingPathComponent("Assets/record.png"))
png(bitmap(S, drawArrow), icon.appendingPathComponent("Assets/arrow.png"))
let json = """
{
  "fill" : {
    "automatic-gradient" : "\(hexComponents(bgTop))"
  },
  "groups" : [
    {
      "layers" : [
        { "image-name" : "arrow.png", "name" : "arrow" }
      ],
      "shadow" : { "kind" : "neutral", "opacity" : 0.3 },
      "translucency" : { "enabled" : false, "value" : 0 }
    },
    {
      "layers" : [
        { "image-name" : "record.png", "name" : "record" }
      ],
      "shadow" : { "kind" : "neutral", "opacity" : 0.5 },
      "translucency" : { "enabled" : false, "value" : 0 }
    }
  ],
  "supported-platforms" : {
    "squares" : [ "macOS" ]
  }
}
"""
try! json.write(to: icon.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)

// 2. Flattened preview + legacy .icns fallback.
png(bitmap(1024, drawFlat), root.appendingPathComponent("Resources/AppIcon-1024.png"))
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        png(bitmap(CGFloat(base * scale), drawFlat), iconset.appendingPathComponent(name))
    }
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try! iconutil.run(); iconutil.waitUntilExit()
precondition(iconutil.terminationStatus == 0, "iconutil failed")
print("Resources/AppIcon.icon, AppIcon.icns, AppIcon-1024.png written")
