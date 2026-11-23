import AppKit

enum MenuIcon {
    enum State { case routing, waiting, off }

    /// メニューバー用テンプレート画像: [アプリ] → [スピーカー]
    static func image(_ state: State) -> NSImage {
        let img = NSImage(size: NSSize(width: 40, height: 18), flipped: false) { rect in
            func sym(_ name: String, _ pt: CGFloat, _ w: NSFont.Weight) -> NSImage? {
                let cfg = NSImage.SymbolConfiguration(pointSize: pt, weight: w)
                guard let s = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return nil }
                return NSImage(size: s.size, flipped: false) { r in
                    s.draw(in: r); NSColor.black.set(); r.fill(using: .sourceAtop); return true
                }
            }
            let mid: String
            switch state {
            case .routing: mid = "arrow.right"
            case .waiting: mid = "ellipsis"
            case .off:     mid = "arrow.right"
            }
            let items = [sym("macwindow", 10, .medium), sym(mid, 7, .bold), sym("speaker.wave.2.fill", 10, .medium)].compactMap { $0 }
            let gap: CGFloat = 1.5
            let total = items.reduce(0) { $0 + $1.size.width } + gap * CGFloat(items.count - 1)
            var x = (rect.width - total) / 2
            let alpha: CGFloat = state == .off ? 0.4 : 1
            for i in items {
                i.draw(in: NSRect(x: x, y: (rect.height - i.size.height) / 2, width: i.size.width, height: i.size.height),
                       from: .zero, operation: .sourceOver, fraction: alpha)
                x += i.size.width + gap
            }
            if state == .off {   // 取り消し線
                let p = NSBezierPath()
                p.move(to: NSPoint(x: 6, y: 3)); p.line(to: NSPoint(x: rect.width - 6, y: rect.height - 3))
                p.lineWidth = 1.6; p.lineCapStyle = .round
                NSColor.black.setStroke(); p.stroke()
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}
