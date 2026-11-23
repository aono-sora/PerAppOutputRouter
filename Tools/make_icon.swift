import AppKit

// 1024x1024 のアプリアイコン PNG を生成する: swift Tools/make_icon.swift <出力パス>
let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// macOS 風の角丸（余白 100px、角丸半径 ~185px）
let inset: CGFloat = 100
let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let shape = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

// 影
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: NSColor.black.withAlphaComponent(0.35).cgColor)
NSColor.black.setFill()
shape.fill()
ctx.restoreGState()

// グラデーション背景
shape.addClip()
NSGradient(colors: [NSColor(calibratedRed: 0.10, green: 0.62, blue: 0.78, alpha: 1),
                    NSColor(calibratedRed: 0.20, green: 0.24, blue: 0.62, alpha: 1)])!
    .draw(in: rect, angle: -60)

// 上部のハイライト
NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])!
    .draw(in: NSRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height / 2), angle: -90)

// 白い記号: アプリ(ウィンドウ) → スピーカー
func glyph(_ name: String, pointSize: CGFloat, weight: NSFont.Weight) -> NSImage? {
    let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
    guard let sym = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return nil }
    return NSImage(size: sym.size, flipped: false) { r in
        sym.draw(in: r)
        NSColor.white.set()
        r.fill(using: .sourceAtop)
        return true
    }
}
let parts: [(NSImage?, CGFloat)] = [
    (glyph("macwindow", pointSize: 185, weight: .semibold), 0),
    (glyph("arrow.right", pointSize: 120, weight: .bold), 0),
    (glyph("speaker.wave.2.fill", pointSize: 185, weight: .semibold), 0),
]
let gap: CGFloat = 34
let imgs = parts.compactMap { $0.0 }
let total = imgs.reduce(0) { $0 + $1.size.width } + gap * CGFloat(imgs.count - 1)
var x = (size - total) / 2
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: NSColor.black.withAlphaComponent(0.3).cgColor)
for img in imgs {
    img.draw(in: NSRect(x: x, y: (size - img.size.height) / 2 - 6, width: img.size.width, height: img.size.height))
    x += img.size.width + gap
}
ctx.restoreGState()
NSGraphicsContext.restoreGraphicsState()

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
