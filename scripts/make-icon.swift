#!/usr/bin/env swift
// Renders the forkhand app icon (the "handoff" mark) to PNGs and an .iconset.
//   swift scripts/make-icon.swift assets/icon
// Then: iconutil -c icns assets/icon/AppIcon.iconset -o assets/icon/AppIcon.icns
// Colours are the Factory UI tokens: blue = you (the lead tine), orange = your agents.
import CoreGraphics
import Foundation
import ImageIO

struct Look {
    var tileTop: UInt32, tileBottom: UInt32
    var ink: UInt32, agent: UInt32, lead: UInt32
    var edge: Bool
}
let dark = Look(tileTop: 0x232327, tileBottom: 0x0a0a0b, ink: 0xfafafa, agent: 0xff7a3d, lead: 0x2563eb, edge: true)
let blue = Look(tileTop: 0x2563eb, tileBottom: 0x2563eb, ink: 0xffffff, agent: 0xffffff, lead: 0xffffff, edge: false)
let light = Look(tileTop: 0xfafafa, tileBottom: 0xfafafa, ink: 0x0a0a0b, agent: 0xc2410c, lead: 0x2563eb, edge: false)

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}

/// The macOS icon shape: a superellipse (n = 5), which has the continuous corners of the system icons.
func squircle(in r: CGRect) -> CGPath {
    let p = CGMutablePath(), n = 5.0, steps = 240
    for i in 0..<steps {
        let t = 2 * Double.pi * Double(i) / Double(steps), c = cos(t), s = sin(t)
        let x = r.midX + r.width / 2 * CGFloat(c.sign == .minus ? -pow(abs(c), 2 / n) : pow(abs(c), 2 / n))
        let y = r.midY + r.height / 2 * CGFloat(s.sign == .minus ? -pow(abs(s), 2 / n) : pow(abs(s), 2 / n))
        i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

/// Draws the mark in a 64-unit box. `px` is the final pixel size, which picks a bolder, simpler drawing for the small sizes.
func drawMark(_ g: CGContext, look: Look, px: Int, map: (CGFloat, CGFloat) -> CGPoint, unit: CGFloat) {
    let stroke: CGFloat, dotSide: CGFloat, dotLead: CGFloat, simple: Bool
    switch px {
    case ...16: stroke = 9; dotSide = 7; dotLead = 9; simple = true
    case ...32: stroke = 7; dotSide = 6; dotLead = 7.5; simple = false
    case ...64: stroke = 5.5; dotSide = 5; dotLead = 6.5; simple = false
    default: stroke = 5; dotSide = 4.5; dotLead = 6; simple = false
    }
    g.setStrokeColor(color(look.ink)); g.setLineWidth(stroke * unit); g.setLineCap(.round); g.setLineJoin(.round)
    func line(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat)) { g.move(to: map(a.0, a.1)); g.addLine(to: map(b.0, b.1)); g.strokePath() }
    line((32, 12), (32, 56))
    if !simple {
        line((18, 24), (18, 38)); line((46, 24), (46, 38))
        g.move(to: map(18, 38)); g.addQuadCurve(to: map(32, 48), control: map(18, 48)); g.addQuadCurve(to: map(46, 38), control: map(46, 48)); g.strokePath()
    }
    func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ c: UInt32) {
        let p = map(x, y); g.setFillColor(color(c)); g.fillEllipse(in: CGRect(x: p.x - r * unit, y: p.y - r * unit, width: 2 * r * unit, height: 2 * r * unit))
    }
    if !simple { dot(18, 22, dotSide, look.agent); dot(46, 22, dotSide, look.agent) }
    dot(32, 10, dotLead, look.lead)
}

/// `art` is the squircle's side as a fraction of the canvas (824/1024 for the macOS template); 1 with `bleed` is a plain square.
func render(px: Int, look: Look, art: CGFloat = 824.0 / 1024.0, bleed: Bool = false, shadow: Bool = true) -> CGImage {
    let S = CGFloat(px)
    let g = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    g.translateBy(x: 0, y: S); g.scaleBy(x: 1, y: -1)           // y down, like the SVG drawings
    let A = bleed ? S : S * art, off = (S - A) / 2, rect = CGRect(x: off, y: off, width: A, height: A)
    let shape = bleed ? CGPath(rect: rect, transform: nil) : squircle(in: rect)
    if shadow && !bleed {
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: -S * 12 / 1024), blur: S * 28 / 1024, color: color(0x000000, 0.5))
        g.setFillColor(color(look.tileBottom)); g.addPath(shape); g.fillPath()
        g.restoreGState()
    }
    g.saveGState(); g.addPath(shape); g.clip()
    let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(look.tileTop), color(look.tileBottom)] as CFArray, locations: [0, 1])!
    g.drawLinearGradient(grad, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
    if look.edge && !bleed {
        g.setStrokeColor(color(0xffffff, 0.24)); g.setLineWidth(A * 0.014); g.addPath(shape); g.strokePath()
    }
    g.restoreGState()
    // The mark: 1.2x the 100-unit tile, centred on the fork itself (x 32, y 30 in its 64-unit box).
    let u = A / 100 * 1.2
    drawMark(g, look: look, px: px, map: { x, y in CGPoint(x: off + (11.6 + 1.2 * x) * A / 100, y: off + (14 + 1.2 * y) * A / 100) }, unit: u)
    return g.makeImage()!
}

func write(_ img: CGImage, to url: URL) {
    let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil)
    guard CGImageDestinationFinalize(d) else { fatalError("could not write \(url.path)") }
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "assets/icon")
let set = out.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

// The 1024 masters.
write(render(px: 1024, look: dark), to: out.appendingPathComponent("forkhand-1024.png"))
write(render(px: 1024, look: blue), to: out.appendingPathComponent("forkhand-1024-blue.png"))
write(render(px: 1024, look: light), to: out.appendingPathComponent("forkhand-1024-light.png"))
write(render(px: 1024, look: dark, bleed: true), to: out.appendingPathComponent("forkhand-1024-square.png"))

// The macOS iconset: each name is a point size, each @2x is twice the pixels.
for (name, px) in [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128), ("icon_128x128@2x", 256),
                   ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)] {
    write(render(px: px, look: dark), to: set.appendingPathComponent("\(name).png"))
}
print("wrote \(out.path)")
