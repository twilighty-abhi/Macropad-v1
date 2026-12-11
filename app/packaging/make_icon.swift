// Draws the CutPad app icon (a dark macropad: OLED strip, knob, 2x3 keys) at 1024 px
// and writes a PNG. make_icon.sh turns it into AppIcon.icns.
//   swift make_icon.swift out.png
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                          space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }

func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [CGFloat((h >> 16) & 255) / 255, CGFloat((h >> 8) & 255) / 255,
                                         CGFloat(h & 255) / 255, a])!
}
func rr(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }
func linear(_ path: CGPath, _ c0: CGColor, _ c1: CGColor, from: CGPoint, to: CGPoint) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    let g = CGGradient(colorsSpace: cs, colors: [c0, c1] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

// CoreGraphics origin is bottom-left; work in a top-left system for readability.
ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)

// Body: macOS icon grid (824 pt square inset 100, ~22% corner radius), soft drop shadow.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = rr(body, 185)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 36, color: rgb(0x000000, 0.45))
ctx.addPath(bodyPath); ctx.setFillColor(rgb(0x1C1F25)); ctx.fillPath()
ctx.restoreGState()
linear(bodyPath, rgb(0x343842), rgb(0x15171C), from: CGPoint(x: 0, y: body.minY), to: CGPoint(x: 0, y: body.maxY))
// Bevel highlight on the top edge.
ctx.saveGState()
ctx.addPath(rr(body.insetBy(dx: 3, dy: 3), 182)); ctx.setStrokeColor(rgb(0xFFFFFF, 0.10)); ctx.setLineWidth(6); ctx.strokePath()
ctx.restoreGState()

// Key grid metrics; the OLED and knob align to its left and right edges.
let keyW: CGFloat = 176, gap: CGFloat = 42
let left = (S - (3 * keyW + 2 * gap)) / 2
let top: CGFloat = 470
let right = left + 3 * keyW + 2 * gap
let kr: CGFloat = 112, kc = CGPoint(x: right - kr, y: 300)

// OLED strip, top-left.
let oled = CGRect(x: left, y: 206, width: kc.x - kr - 56 - left, height: 188)
ctx.addPath(rr(oled.insetBy(dx: -10, dy: -10), 34)); ctx.setFillColor(rgb(0x0B0C0F)); ctx.fillPath()
linear(rr(oled, 24), rgb(0x06121A), rgb(0x020608), from: CGPoint(x: 0, y: oled.minY), to: CGPoint(x: 0, y: oled.maxY))
// Glowing text bars on the OLED.
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 14, color: rgb(0x4FD8FF, 0.85))
ctx.setFillColor(rgb(0x7FE6FF))
ctx.addPath(rr(CGRect(x: oled.minX + 36, y: oled.minY + 40, width: 190, height: 34), 10)); ctx.fillPath()
ctx.setFillColor(rgb(0x4FD8FF, 0.75))
ctx.addPath(rr(CGRect(x: oled.minX + 36, y: oled.minY + 104, width: 120, height: 22), 8)); ctx.fillPath()
ctx.addPath(rr(CGRect(x: oled.minX + 170, y: oled.minY + 104, width: 120, height: 22), 8)); ctx.fillPath()
ctx.addPath(rr(CGRect(x: oled.minX + 36, y: oled.minY + 142, width: 90, height: 22), 8)); ctx.fillPath()
ctx.restoreGState()

// Knob, top-right: dark collar, brushed-metal cap, orange indicator.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 22, color: rgb(0x000000, 0.6))
ctx.addEllipse(in: CGRect(x: kc.x - kr - 10, y: kc.y - kr - 10, width: 2 * kr + 20, height: 2 * kr + 20))
ctx.setFillColor(rgb(0x0E0F12)); ctx.fillPath()
ctx.restoreGState()
let cap = CGPath(ellipseIn: CGRect(x: kc.x - kr, y: kc.y - kr, width: 2 * kr, height: 2 * kr), transform: nil)
linear(cap, rgb(0xC9CDD4), rgb(0x5D626B), from: CGPoint(x: kc.x - kr, y: kc.y - kr), to: CGPoint(x: kc.x + kr, y: kc.y + kr))
let inner = CGPath(ellipseIn: CGRect(x: kc.x - kr + 22, y: kc.y - kr + 22, width: 2 * kr - 44, height: 2 * kr - 44), transform: nil)
linear(inner, rgb(0x9DA2AB), rgb(0xD6DAE0), from: CGPoint(x: kc.x - kr, y: kc.y - kr), to: CGPoint(x: kc.x + kr, y: kc.y + kr))
ctx.saveGState()
ctx.setStrokeColor(rgb(0xFF8A3D)); ctx.setLineWidth(16); ctx.setLineCap(.round)
let ang = -CGFloat.pi / 4  // pointing up-right
ctx.move(to: CGPoint(x: kc.x + cos(ang) * 30, y: kc.y + sin(ang) * 30))
ctx.addLine(to: CGPoint(x: kc.x + cos(ang) * (kr - 36), y: kc.y + sin(ang) * (kr - 36)))
ctx.strokePath()
ctx.restoreGState()

// Six keys, 2 rows x 3. The first key is the accent (orange); the rest are light caps.
for row in 0..<2 {
    for col in 0..<3 {
        let r = CGRect(x: left + CGFloat(col) * (keyW + gap), y: top + CGFloat(row) * (keyW + gap), width: keyW, height: keyW)
        let accent = row == 0 && col == 0
        // Well + drop shadow.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 16, color: rgb(0x000000, 0.55))
        ctx.addPath(rr(r, 34)); ctx.setFillColor(rgb(0x101114)); ctx.fillPath()
        ctx.restoreGState()
        // Cap with a slightly inset, lighter top face.
        let (c0, c1, f0, f1): (UInt32, UInt32, UInt32, UInt32) = accent
            ? (0xFF9A4D, 0xD9531E, 0xFFB277, 0xF06A2C)
            : (0xE9EBEF, 0xA9AEB7, 0xF7F8FA, 0xD3D6DC)
        linear(rr(r, 34), rgb(c0), rgb(c1), from: CGPoint(x: 0, y: r.minY), to: CGPoint(x: 0, y: r.maxY))
        let face = CGRect(x: r.minX + 16, y: r.minY + 12, width: r.width - 32, height: r.height - 36)
        linear(rr(face, 24), rgb(f0), rgb(f1), from: CGPoint(x: 0, y: face.minY), to: CGPoint(x: 0, y: face.maxY))
    }
}

guard let img = ctx.makeImage(),
      let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)
else { exit(1) }
CGImageDestinationAddImage(dst, img, nil)
exit(CGImageDestinationFinalize(dst) ? 0 : 1)
