// Draws the app icon (a printer on a blue rounded square) into an .iconset folder, for iconutil.
//   swift tools/make-icon.swift build/AppIcon.iconset

import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])

func draw(_ pixels: Int) -> Data {
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                             bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let s = CGFloat(pixels)
  // macOS icon grid: the shape is 824/1024 of the canvas, centered.
  let inset = s * 100 / 1024
  let shape = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
  let path = NSBezierPath(roundedRect: shape, xRadius: shape.width * 0.225, yRadius: shape.width * 0.225)
  NSGradient(starting: NSColor(calibratedRed: 0.20, green: 0.55, blue: 1.0, alpha: 1),
             ending: NSColor(calibratedRed: 0.05, green: 0.30, blue: 0.85, alpha: 1))!.draw(in: path, angle: -90)
  let config = NSImage.SymbolConfiguration(pointSize: s * 0.42, weight: .regular)
    .applying(.init(paletteColors: [.white]))
  if let symbol = NSImage(systemSymbolName: "printer.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
    let size = symbol.size
    symbol.draw(in: NSRect(x: (s - size.width) / 2, y: (s - size.height) / 2, width: size.width, height: size.height))
  }
  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try! draw(points * scale).write(to: folder.appendingPathComponent(name))
  }
}
