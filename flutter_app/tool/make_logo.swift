// Draws the DBA Companion logo: "DBA" on a navy-to-blue square, circled by an orbit with a small
// companion dot. Writes a full-bleed square (iOS, Android: the system rounds it) and a rounded one
// with a margin (Mac, Windows, inside the app).
//
//   swift tool/make_logo.swift <out-dir>
import AppKit

let size: CGFloat = 1024

func draw(rounded: Bool) -> NSBitmapImageRep {
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                             bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let ctx = NSGraphicsContext.current!.cgContext

  // the tile: Apple's icon grid leaves ~10% around a rounded square on the Mac
  let inset: CGFloat = rounded ? 100 : 0
  let tile = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
  let path = rounded
    ? CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil)
    : CGPath(rect: tile, transform: nil)
  ctx.saveGState()
  ctx.addPath(path)
  ctx.clip()
  let colors = [NSColor(red: 0.12, green: 0.44, blue: 0.92, alpha: 1).cgColor,   // #1F6FEB
                NSColor(red: 0.043, green: 0.145, blue: 0.27, alpha: 1).cgColor]  // #0B2545
  let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
  ctx.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY),
                         options: [])
  // a soft light from the top left
  let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                        colors: [NSColor(white: 1, alpha: 0.16).cgColor, NSColor(white: 1, alpha: 0).cgColor] as CFArray,
                        locations: [0, 1])!
  ctx.drawRadialGradient(glow, startCenter: CGPoint(x: tile.minX + tile.width * 0.2, y: tile.maxY - tile.height * 0.15),
                         startRadius: 0, endCenter: CGPoint(x: tile.minX + tile.width * 0.2, y: tile.maxY - tile.height * 0.15),
                         endRadius: tile.width * 0.75, options: [])

  let c = CGPoint(x: size / 2, y: size / 2)
  let scale = tile.width / size

  // the orbit, tilted
  ctx.saveGState()
  ctx.translateBy(x: c.x, y: c.y)
  ctx.rotate(by: 18 * .pi / 180)
  let orbit = CGRect(x: -400 * scale, y: -205 * scale, width: 800 * scale, height: 410 * scale)
  ctx.setStrokeColor(NSColor(red: 0.62, green: 0.78, blue: 1, alpha: 0.55).cgColor)
  ctx.setLineWidth(20 * scale)
  ctx.strokeEllipse(in: orbit)
  // the companion on the orbit, upper right
  let a = 0.30 * .pi
  let dot = CGPoint(x: 400 * scale * cos(a), y: 205 * scale * sin(a))
  let r = 46 * scale
  ctx.setFillColor(NSColor(red: 0.49, green: 0.83, blue: 0.99, alpha: 1).cgColor) // #7DD3FC
  ctx.setShadow(offset: .zero, blur: 30 * scale, color: NSColor(red: 0.49, green: 0.83, blue: 0.99, alpha: 0.8).cgColor)
  ctx.fillEllipse(in: CGRect(x: dot.x - r, y: dot.y - r, width: 2 * r, height: 2 * r))
  ctx.restoreGState()

  // DBA
  let font = NSFont.systemFont(ofSize: 300 * scale, weight: .heavy)
  let text = NSAttributedString(string: "DBA", attributes: [
    .font: font, .foregroundColor: NSColor.white, .kern: -12 * scale,
  ])
  let box = text.size()
  text.draw(at: CGPoint(x: c.x - box.width / 2 + 4 * scale, y: c.y - box.height / 2 + 6 * scale))
  ctx.restoreGState()

  NSGraphicsContext.restoreGraphicsState()
  return rep
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
for (name, rounded) in [("logo_square.png", false), ("logo_rounded.png", true)] {
  let data = draw(rounded: rounded).representation(using: .png, properties: [:])!
  try! data.write(to: URL(fileURLWithPath: out).appendingPathComponent(name))
}
print("written to \(out)")
