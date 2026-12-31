import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let version = CommandLine.arguments[2]
let canvas = NSSize(width: 640, height: 384)
for scale in [1, 2] {
  let bmp = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 640 * scale, pixelsHigh: 384 * scale, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
    bitsPerPixel: 0)!
  bmp.size = canvas
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bmp)!
  let rect = NSRect(origin: .zero, size: canvas)
  NSGradient(
    starting: NSColor(srgbRed: 0.98, green: 0.98, blue: 1, alpha: 1),
    ending: NSColor(srgbRed: 0.84, green: 0.82, blue: 0.96, alpha: 1))!.draw(in: rect, angle: -90)
  let tint = NSColor(srgbRed: 0.42, green: 0.32, blue: 0.84, alpha: 1)
  let ink = NSColor(srgbRed: 0.095, green: 0.085, blue: 0.145, alpha: 1)
  func label(
    _ text: String, _ center: CGFloat, _ pt: CGFloat, _ weight: NSFont.Weight, _ color: NSColor
  ) {
    let s = NSAttributedString(
      string: text,
      attributes: [.font: NSFont.systemFont(ofSize: pt, weight: weight), .foregroundColor: color])
    s.draw(at: NSPoint(x: (640 - s.size().width) / 2, y: 384 - center - s.size().height / 2))
  }
  label("LaxWall", 53, 31, .bold, ink)
  label("Drag LaxWall to Applications", 89, 16, .regular, ink)
  for x in [155, 485] {
    let path = NSBezierPath(
      roundedRect: NSRect(x: x - 76, y: 113, width: 152, height: 152), xRadius: 34, yRadius: 34)
    NSColor.white.withAlphaComponent(0.50).setFill()
    path.fill()
  }
  let arrow = NSBezierPath()
  arrow.move(to: NSPoint(x: 285, y: 189))
  arrow.line(to: NSPoint(x: 355, y: 189))
  arrow.move(to: NSPoint(x: 338, y: 206))
  arrow.line(to: NSPoint(x: 355, y: 189))
  arrow.line(to: NSPoint(x: 338, y: 172))
  arrow.lineWidth = 4
  arrow.lineCapStyle = .round
  arrow.lineJoinStyle = .round
  tint.setStroke()
  arrow.stroke()
  label(
    "\(version)   ·   macOS 14 or later   ·   laxoniix", 349, 12, .medium, ink.withAlphaComponent(0.68))
  NSGraphicsContext.restoreGraphicsState()
  let name = scale == 1 ? "install.png" : "install@2x.png"
  try bmp.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}
