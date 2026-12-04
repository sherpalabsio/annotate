import Cocoa
let dir = CommandLine.arguments[1]
let svg = NSImage(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))!
for scale in [1, 2] {
  let side = 20 * scale, art = 18.0 * Double(scale)
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let w = art * 61 / 57.5
  svg.draw(in: NSRect(x: (Double(side) - w) / 2, y: (Double(side) - art) / 2, width: w, height: art))
  NSGraphicsContext.restoreGraphicsState()
  try! rep.representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: dir + (scale == 2 ? "/AnnotateIcon@2x.png" : "/AnnotateIcon.png")))
}
