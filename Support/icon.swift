import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let side = pt * scale
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(side) / 1024, y: CGFloat(side) / 1024)
    let tile = NSBezierPath(
      roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896), xRadius: 208, yRadius: 208)
    NSColor(srgbRed: 0.075, green: 0.097, blue: 0.103, alpha: 1).setFill()
    tile.fill()
    for (i, h) in [140, 268, 426, 314, 172].enumerated() {
      let r = NSRect(x: 252 + i * 112, y: 512 - h / 2, width: 72, height: h)
      NSColor(srgbRed: 0.77, green: 0.96, blue: 0.85, alpha: 1).setFill()
      NSBezierPath(roundedRect: r, xRadius: 36, yRadius: 36).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(pt)x\(pt)" + (scale == 2 ? "@2x" : "") + ".png"
    try rep.representation(using: .png, properties: [:])!.write(
      to: directory.appendingPathComponent(name))
  }
}
