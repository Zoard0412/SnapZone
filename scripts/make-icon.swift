// A SnapZone ikon megrajzolása és az összes macOS méret legenerálása.
//   swift scripts/make-icon.swift SnapZone/Assets.xcassets/AppIcon.appiconset
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.appiconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func draw(_ ctx: CGContext, _ size: CGFloat) {
    ctx.scaleBy(x: size / 1024, y: size / 1024)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0.4))
    ctx.addPath(tile); ctx.setFillColor(rgb(0x101828)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    let bg = CGGradient(colorsSpace: space, colors: [rgb(0x2A3F75), rgb(0x0F1730)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // 2×2 rács: a bal felső negyed kiemelve (oda „pattan” az ablak).
    let gap: CGFloat = 28, inset: CGFloat = 230, cell = (1024 - 2 * inset - gap) / 2
    for row in 0..<2 {
        for col in 0..<2 {
            let r = CGRect(x: inset + CGFloat(col) * (cell + gap), y: inset + CGFloat(row) * (cell + gap),
                           width: cell, height: cell)
            let p = CGPath(roundedRect: r, cornerWidth: 34, cornerHeight: 34, transform: nil)
            let highlighted = row == 1 && col == 0
            ctx.addPath(p)
            if highlighted {
                ctx.saveGState(); ctx.clip()
                let g = CGGradient(colorsSpace: space, colors: [rgb(0x7FB2FF), rgb(0x3D7BFF)] as CFArray, locations: [0, 1])!
                ctx.drawLinearGradient(g, start: CGPoint(x: r.minX, y: r.maxY), end: CGPoint(x: r.maxX, y: r.minY), options: [])
                ctx.restoreGState()
            } else {
                ctx.setFillColor(rgb(0xFFFFFF, 0.10)); ctx.fillPath()
                ctx.addPath(p); ctx.setStrokeColor(rgb(0xFFFFFF, 0.35)); ctx.setLineWidth(10); ctx.strokePath()
            }
        }
    }
}

var images: [[String: String]] = []
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(ctx, CGFloat(px))
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name)"))
        images.append(["idiom": "mac", "size": "\(base)x\(base)", "scale": "\(scale)x", "filename": name])
    }
}
let json: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try! JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
    .write(to: URL(fileURLWithPath: "\(out)/Contents.json"))
print("✓ \(out)")
