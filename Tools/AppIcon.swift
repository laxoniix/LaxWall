import AppKit

enum IconRender {
    static func bitmap(_ w: Int, _ h: Int, _ draw: () -> Void) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!
        ctx.imageInterpolation = .none
        NSGraphicsContext.current = ctx
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// App icon PNG at `px` pixels: neutral graphite squircle, the screen angel in white with purple wings.
    static func appIcon(px: Int, to path: String) throws {
        let s = CGFloat(px)
        let rep = bitmap(px, px) {
            let inset = s * 0.1, rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
            let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
            NSGradient(starting: NSColor(white: 0.20, alpha: 1), ending: NSColor(white: 0.07, alpha: 1))!.draw(in: path, angle: -90)
            NSColor(white: 1, alpha: 0.10).setStroke(); path.lineWidth = max(1, s / 256); path.stroke()
            let r = [
                ".........XXXX.........",
                "........X....X........",
                ".........XXXX.........",
                "......................",
                ".....XXXXXXXXXXXX.....",
                "..X.XXXXXXXXXXXXXX.X..",
                ".XX.XXXXXXXXXXXXXX.XX.",
                "XXX.XXXXXXXXXXXXXX.XXX",
                "XXX.XXXX.XXXX.XXXX.XXX",
                "XXX.XXXX.XXXX.XXXX.XXX",
                "X.X.XXXXXXXXXXXXXX.X.X",
                "X...XXXXXXXXXXXXXX...X",
                "X...XXXXXXXXXXXXXX...X",
                ".....XXXXXXXXXXXX.....",
                "..........XX..........",
                "........XXXXXX........",
            ]
            let cell = px < 64 ? rect.width * 0.66 / 22 : floor(rect.width * 0.66 / 22)
            let gw = cell * 22, gh = cell * CGFloat(r.count)
            let ox = (s - gw) / 2, oy = (s - gh) / 2 + cell * 0.5
            let white = NSColor(white: 0.96, alpha: 1)
            let purple = NSColor(srgbRed: 0x8A/255, green: 0x6C/255, blue: 0xEF/255, alpha: 1)
            let lilac = NSColor(srgbRed: 0xB9/255, green: 0xA6/255, blue: 0xFF/255, alpha: 1)
            for (y, row) in r.enumerated() {
                for (x, ch) in row.enumerated() where ch != "." {
                    let wing = x < 3 || x > 18
                    (y == 0 ? lilac : wing ? purple : white).setFill()
                    NSRect(x: ox + CGFloat(x) * cell, y: s - oy - CGFloat(y + 1) * cell, width: cell, height: cell).fill()
                }
            }
        }
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 1 ? "" : "@2x"
        let url = directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try IconRender.appIcon(px: size * scale, to: url.path)
    }
}
