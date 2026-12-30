import AppKit

/// Cut the wave out of a solid display during playback.
enum MenuIcon {
    private static func wavePath() -> CGPath {
        let p = CGMutablePath(), x0: CGFloat = 5.25, x1: CGFloat = 16.75, cy: CGFloat = 7.5, a: CGFloat = 1.6
        p.move(to: CGPoint(x: x0, y: cy))
        let steps = 48
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            p.addLine(to: CGPoint(x: x0 + (x1 - x0) * t, y: cy - a * sin(t * 2 * .pi)))
        }
        return p
    }

    static func image(playing: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 22, height: 18), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let rect = CGRect(x: 2, y: 1.75, width: 18, height: 11.5)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setLineWidth(1.5)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.move(to: CGPoint(x: 7.75, y: 15.5))
            ctx.addLine(to: CGPoint(x: 14.25, y: 15.5))
            ctx.strokePath()
            if playing {
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil))
                ctx.fillPath()
                ctx.setBlendMode(.clear)
            } else {
                ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), cornerWidth: 2.25, cornerHeight: 2.25, transform: nil))
                ctx.strokePath()
            }
            ctx.addPath(wavePath())
            ctx.strokePath()
            ctx.endTransparencyLayer()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = playing ? "LaxWall, playing" : "LaxWall, paused"
        return img
    }
}
