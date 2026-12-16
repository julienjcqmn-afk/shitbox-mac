// Draws the Shitbox icon (teal rounded square with sound bars, as on the website) into an .iconset folder.
// Usage: swift tools/make_icon.swift build/AppIcon.iconset   (then: iconutil -c icns build/AppIcon.iconset)
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let s = CGFloat(px) / 32, inset = CGFloat(px) * 0.09  // macOS icons sit inside a margin
  let box = NSRect(x: inset, y: inset, width: CGFloat(px) - 2 * inset, height: CGFloat(px) - 2 * inset)
  let k = box.width / 32
  NSColor(srgbRed: 0x5e / 255, green: 0xea / 255, blue: 0xd4 / 255, alpha: 1).setFill()
  NSBezierPath(roundedRect: box, xRadius: 7 * k, yRadius: 7 * k).fill()
  NSColor(srgbRed: 0x0f / 255, green: 0x11 / 255, blue: 0x15 / 255, alpha: 1).setStroke()
  // M7 16h3 M12 10v12 M17 6v20 M22 11v10 M26 15v2 (y flipped)
  let lines: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(7, 16, 10, 16), (12, 10, 12, 22), (17, 6, 17, 26), (22, 11, 22, 21), (26, 15, 26, 17)]
  for (x1, y1, x2, y2) in lines {
    let p = NSBezierPath()
    p.lineWidth = 2.6 * k; p.lineCapStyle = .round
    p.move(to: NSPoint(x: box.minX + x1 * k, y: box.maxY - y1 * k))
    p.line(to: NSPoint(x: box.minX + x2 * k, y: box.maxY - y2 * k))
    p.stroke()
  }
  _ = s
  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
  try! draw(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
