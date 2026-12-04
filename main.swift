import Cocoa
import ImageIO
import UniformTypeIdentifiers

let finderResult = NSPasteboard.PasteboardType("local.annotate.result")
let red = CGColor(srgbRed: 0.93, green: 0.13, blue: 0.13, alpha: 1)

enum Tool: Int { case select, rect, arrow, crop }

struct Shape: Equatable {
  enum Kind { case rect, arrow }
  var kind: Kind
  var a: CGPoint
  var b: CGPoint
  var width: CGFloat

  var rect: CGRect {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
  }
  var size: CGFloat { kind == .rect ? max(rect.width, rect.height) : hypot(b.x - a.x, b.y - a.y) }

  mutating func normalize() {
    guard kind == .rect else { return }
    let r = rect
    a = r.origin
    b = CGPoint(x: r.maxX, y: r.maxY)
  }

  mutating func offset(_ dx: CGFloat, _ dy: CGFloat) {
    a.x += dx; a.y += dy; b.x += dx; b.y += dy
  }
}

struct Handle {
  var p: CGPoint
  var ax = false, ay = false, bx = false, by = false
}

func handles(_ s: Shape) -> [Handle] {
  if s.kind == .arrow { return [Handle(p: s.a, ax: true, ay: true), Handle(p: s.b, bx: true, by: true)] }
  let mx = (s.a.x + s.b.x) / 2, my = (s.a.y + s.b.y) / 2
  return [
    Handle(p: s.a, ax: true, ay: true),
    Handle(p: CGPoint(x: s.b.x, y: s.a.y), ay: true, bx: true),
    Handle(p: CGPoint(x: s.a.x, y: s.b.y), ax: true, by: true),
    Handle(p: s.b, bx: true, by: true),
    Handle(p: CGPoint(x: mx, y: s.a.y), ay: true),
    Handle(p: CGPoint(x: mx, y: s.b.y), by: true),
    Handle(p: CGPoint(x: s.a.x, y: my), ax: true),
    Handle(p: CGPoint(x: s.b.x, y: my), bx: true),
  ]
}

func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
  let dx = b.x - a.x, dy = b.y - a.y
  let len2 = dx * dx + dy * dy
  let t = len2 == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
  return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
}

struct Doc: Equatable {
  var shapes: [Shape] = []
  var crop: CGRect?
}

@MainActor
final class Canvas: NSView {
  enum Target { case shape(Int), crop }
  enum Drag { case none, create, createCrop, move(Target, CGPoint, Shape), resize(Target, Handle, CGPoint, Shape) }

  let url: URL
  let image: CGImage
  let ppp: CGFloat
  var doc = Doc()
  var saved = Doc()
  var undoStack: [Doc] = []
  var redoStack: [Doc] = []
  var tool = Tool.rect
  var lastDrawTool = Tool.rect
  var thick = false
  var selected: Int?
  var pendingCrop: Shape?
  var drag = Drag.none
  var before: Doc?
  var onChange: (() -> Void)?
  var onSaved: (() -> Void)?

  init(url: URL, image: CGImage, ppp: CGFloat) {
    self.url = url
    self.image = image
    self.ppp = ppp
    super.init(frame: .zero)
  }

  required init?(coder: NSCoder) { fatalError() }

  override var acceptsFirstResponder: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  var lineWidth: CGFloat { (thick ? 6 : 3) * ppp }
  var imageBounds: CGRect { CGRect(x: 0, y: 0, width: image.width, height: image.height) }
  var visible: CGRect { tool == .crop ? imageBounds : (doc.crop ?? imageBounds) }
  var area: CGRect { bounds.insetBy(dx: 16, dy: 16) }
  var scale: CGFloat {
    let v = visible
    return min(area.width / v.width, area.height / v.height, 1 / ppp)
  }
  var origin: CGPoint {
    let v = visible, s = scale
    return CGPoint(x: area.midX - v.width * s / 2, y: area.midY - v.height * s / 2)
  }

  func toView(_ p: CGPoint) -> CGPoint {
    let v = visible, s = scale, o = origin
    return CGPoint(x: o.x + (p.x - v.minX) * s, y: o.y + (p.y - v.minY) * s)
  }

  func toImage(_ p: CGPoint) -> CGPoint {
    let v = visible, s = scale, o = origin
    return CGPoint(x: v.minX + (p.x - o.x) / s, y: v.minY + (p.y - o.y) / s)
  }

  func viewRect(_ r: CGRect) -> CGRect {
    let o = toView(r.origin)
    return CGRect(x: o.x, y: o.y, width: r.width * scale, height: r.height * scale)
  }

  func clamp(_ p: CGPoint) -> CGPoint {
    CGPoint(x: max(0, min(CGFloat(image.width), p.x)), y: max(0, min(CGFloat(image.height), p.y)))
  }

  // MARK: Drawing

  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    NSColor(white: 0.12, alpha: 1).setFill()
    bounds.fill()

    let v = visible, s = scale, o = origin
    ctx.saveGState()
    ctx.translateBy(x: o.x, y: o.y)
    ctx.scaleBy(x: s, y: s)
    ctx.translateBy(x: -v.minX, y: -v.minY)
    ctx.clip(to: v)
    ctx.interpolationQuality = .high
    render(ctx)
    ctx.restoreGState()

    if tool == .crop {
      if let c = pendingCrop {
        let cr = viewRect(c.rect)
        ctx.addRect(viewRect(imageBounds))
        ctx.addRect(cr)
        ctx.setFillColor(NSColor(white: 0, alpha: 0.55).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(.white)
        ctx.setLineWidth(1)
        ctx.stroke(cr)
        drawCropHandles(cr, in: ctx)
      }
    } else if let i = selected {
      handles(doc.shapes[i]).forEach { drawHandle(toView($0.p), in: ctx) }
    }
  }

  func render(_ ctx: CGContext) {
    ctx.draw(image, in: imageBounds)
    doc.shapes.forEach { drawShape($0, in: ctx) }
  }

  func drawShape(_ s: Shape, in ctx: CGContext) {
    ctx.setStrokeColor(red)
    ctx.setFillColor(red)
    ctx.setLineWidth(s.width)
    switch s.kind {
    case .rect:
      ctx.setLineJoin(.round)
      ctx.stroke(s.rect)
    case .arrow:
      let len = hypot(s.b.x - s.a.x, s.b.y - s.a.y)
      guard len > 0.5 else { return }
      let ux = (s.b.x - s.a.x) / len, uy = (s.b.y - s.a.y) / len
      let head = min(len, s.width * 3 + 10 * ppp)
      let half = head * 0.6
      let base = CGPoint(x: s.b.x - ux * head, y: s.b.y - uy * head)
      ctx.setLineCap(.round)
      ctx.move(to: s.a)
      ctx.addLine(to: CGPoint(x: s.b.x - ux * head * 0.5, y: s.b.y - uy * head * 0.5))
      ctx.strokePath()
      ctx.move(to: s.b)
      ctx.addLine(to: CGPoint(x: base.x - uy * half, y: base.y + ux * half))
      ctx.addLine(to: CGPoint(x: base.x + uy * half, y: base.y - ux * half))
      ctx.closePath()
      ctx.fillPath()
    }
  }

  func drawCropHandles(_ r: CGRect, in ctx: CGContext) {
    let l: CGFloat = 20, t: CGFloat = 4, m: CGFloat = 26
    var bars: [CGRect] = []
    for (x, dx) in [(r.minX, true), (r.maxX, false)] {
      for (y, dy) in [(r.minY, true), (r.maxY, false)] {
        bars.append(CGRect(x: dx ? x - t : x + t - l, y: dy ? y - t : y, width: l, height: t))
        bars.append(CGRect(x: dx ? x - t : x, y: dy ? y - t : y + t - l, width: t, height: l))
      }
    }
    bars += [
      CGRect(x: r.midX - m / 2, y: r.minY - t, width: m, height: t),
      CGRect(x: r.midX - m / 2, y: r.maxY, width: m, height: t),
      CGRect(x: r.minX - t, y: r.midY - m / 2, width: t, height: m),
      CGRect(x: r.maxX, y: r.midY - m / 2, width: t, height: m),
    ]
    ctx.setFillColor(.white)
    bars.forEach { ctx.fill($0) }
  }

  func drawHandle(_ p: CGPoint, in ctx: CGContext) {
    let r = CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
    ctx.setFillColor(.white)
    ctx.fillEllipse(in: r)
    ctx.setStrokeColor(NSColor(white: 0.3, alpha: 1).cgColor)
    ctx.setLineWidth(1)
    ctx.strokeEllipse(in: r)
  }

  // MARK: Hit testing

  func hit(_ p: CGPoint) -> Int? {
    let tol = 8 / scale
    for i in doc.shapes.indices.reversed() {
      let s = doc.shapes[i]
      let t = tol + s.width / 2
      switch s.kind {
      case .rect:
        let r = s.rect
        let inside = r.insetBy(dx: t, dy: t).contains(p)
        if r.insetBy(dx: -t, dy: -t).contains(p) && (!inside || tool == .select) { return i }
      case .arrow:
        if distance(p, toSegment: s.a, s.b) <= t { return i }
      }
    }
    return nil
  }

  func handleHit(_ s: Shape, _ p: CGPoint) -> Handle? {
    let tol = (tool == .crop ? 16 : 9) / scale
    if let h = handles(s).first(where: { hypot($0.p.x - p.x, $0.p.y - p.y) <= tol }) { return h }
    guard tool == .crop else { return nil }
    let r = s.rect
    let tol2 = 8 / scale
    guard r.insetBy(dx: -tol2, dy: -tol2).contains(p) else { return nil }
    var h = Handle(p: p)
    h.ax = abs(p.x - s.a.x) <= tol2
    h.bx = abs(p.x - s.b.x) <= tol2
    h.ay = abs(p.y - s.a.y) <= tol2
    h.by = abs(p.y - s.b.y) <= tol2
    return h.ax || h.bx || h.ay || h.by ? h : nil
  }

  // MARK: Cursor

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                   owner: self))
  }

  override func mouseMoved(with e: NSEvent) { cursor(at: point(e)).set() }
  override func cursorUpdate(with e: NSEvent) { cursor(at: point(e)).set() }

  func cursor(at p: CGPoint) -> NSCursor {
    if tool == .crop {
      guard let c = pendingCrop else { return .crosshair }
      if let h = handleHit(c, p) { return resizeCursor(h) }
      return c.rect.contains(p) ? .openHand : .crosshair
    }
    if let i = selected, let h = handleHit(doc.shapes[i], p) {
      return doc.shapes[i].kind == .arrow ? .crosshair : resizeCursor(h)
    }
    if hit(p) != nil { return .openHand }
    return tool == .select ? .arrow : .crosshair
  }

  func resizeCursor(_ h: Handle) -> NSCursor {
    let position: NSCursor.FrameResizePosition
    switch (h.ax, h.bx, h.ay, h.by) {
    case (true, _, true, _): position = .bottomLeft
    case (_, true, true, _): position = .bottomRight
    case (true, _, _, true): position = .topLeft
    case (_, true, _, true): position = .topRight
    case (true, _, _, _): position = .left
    case (_, true, _, _): position = .right
    case (_, _, true, _): position = .bottom
    default: position = .top
    }
    return NSCursor.frameResize(position: position, directions: .all)
  }

  // MARK: Mouse

  func point(_ e: NSEvent) -> CGPoint { toImage(convert(e.locationInWindow, from: nil)) }

  override func mouseDown(with e: NSEvent) {
    window?.makeFirstResponder(self)
    let p = point(e)
    before = nil

    if tool == .crop {
      if let c = pendingCrop {
        if let h = handleHit(c, p) { drag = .resize(.crop, h, p, c); return }
        if c.rect.contains(p) { drag = .move(.crop, p, c); return }
      }
      let q = clamp(p)
      pendingCrop = Shape(kind: .rect, a: q, b: q, width: 0)
      drag = .createCrop
      needsDisplay = true
      return
    }

    before = doc
    if let i = selected, let h = handleHit(doc.shapes[i], p) {
      drag = .resize(.shape(i), h, p, doc.shapes[i])
      return
    }
    if var i = hit(p) {
      if e.modifierFlags.contains(.option) {
        doc.shapes.append(doc.shapes[i])
        i = doc.shapes.count - 1
      }
      select(i)
      drag = .move(.shape(i), p, doc.shapes[i])
      NSCursor.closedHand.set()
      return
    }
    selected = nil
    drag = .none
    if tool == .rect || tool == .arrow {
      doc.shapes.append(Shape(kind: tool == .rect ? .rect : .arrow, a: p, b: p, width: lineWidth))
      selected = doc.shapes.count - 1
      drag = .create
    }
    needsDisplay = true
    onChange?()
  }

  override func mouseDragged(with e: NSEvent) {
    let p = point(e)
    switch drag {
    case .none:
      return
    case .create:
      guard let i = selected else { return }
      var b = p
      if e.modifierFlags.contains(.shift) { b = constrain(from: doc.shapes[i].a, to: p, kind: doc.shapes[i].kind) }
      doc.shapes[i].b = b
    case .createCrop:
      pendingCrop?.b = clamp(p)
    case let .move(target, start, orig):
      var s = orig
      var dx = p.x - start.x, dy = p.y - start.y
      if case .crop = target {
        let r = orig.rect
        dx = max(-r.minX, min(CGFloat(image.width) - r.maxX, dx))
        dy = max(-r.minY, min(CGFloat(image.height) - r.maxY, dy))
      }
      s.offset(dx, dy)
      set(target, s)
    case let .resize(target, h, start, orig):
      var s = orig
      let dx = p.x - start.x, dy = p.y - start.y
      if h.ax { s.a.x += dx }
      if h.ay { s.a.y += dy }
      if h.bx { s.b.x += dx }
      if h.by { s.b.y += dy }
      if case .crop = target { s.a = clamp(s.a); s.b = clamp(s.b) }
      set(target, s)
    }
    needsDisplay = true
  }

  override func mouseUp(with e: NSEvent) {
    switch drag {
    case .create:
      if let i = selected, doc.shapes[i].size * scale < 4 {
        doc.shapes.remove(at: i)
        selected = nil
      }
    case .createCrop:
      if let c = pendingCrop, c.size * scale < 4 { pendingCrop = nil }
    default:
      break
    }
    if let i = selected { doc.shapes[i].normalize() }
    pendingCrop?.normalize()
    drag = .none
    cursor(at: point(e)).set()
    if let b = before { commit(from: b) }
    before = nil
    needsDisplay = true
  }

  func constrain(from a: CGPoint, to p: CGPoint, kind: Shape.Kind) -> CGPoint {
    let dx = p.x - a.x, dy = p.y - a.y
    if kind == .rect {
      let m = max(abs(dx), abs(dy))
      return CGPoint(x: a.x + (dx < 0 ? -m : m), y: a.y + (dy < 0 ? -m : m))
    }
    let step = CGFloat.pi / 4
    let angle = (atan2(dy, dx) / step).rounded() * step
    let len = hypot(dx, dy)
    return CGPoint(x: a.x + cos(angle) * len, y: a.y + sin(angle) * len)
  }

  func set(_ target: Target, _ s: Shape) {
    switch target {
    case let .shape(i): doc.shapes[i] = s
    case .crop: pendingCrop = s
    }
  }

  func select(_ i: Int) {
    selected = i
    thick = doc.shapes[i].width > 4.5 * ppp
    needsDisplay = true
    onChange?()
  }

  // MARK: Edits

  func commit(from b: Doc) {
    guard doc != b else { return }
    undoStack.append(b)
    redoStack.removeAll()
    onChange?()
  }

  func setTool(_ t: Tool) {
    guard t != tool else { return }
    if t == .crop {
      let r = doc.crop ?? imageBounds
      pendingCrop = Shape(kind: .rect, a: r.origin, b: CGPoint(x: r.maxX, y: r.maxY), width: 0)
      selected = nil
    } else {
      pendingCrop = nil
    }
    if t != .crop { lastDrawTool = t }
    tool = t
    needsDisplay = true
    onChange?()
  }

  func applyCrop() {
    guard tool == .crop else { return }
    let b = doc
    if let r = pendingCrop?.rect.intersection(imageBounds).integral, !r.isEmpty, r != imageBounds {
      doc.crop = r
    } else {
      doc.crop = nil
    }
    commit(from: b)
    setTool(lastDrawTool)
  }

  func setThick(_ v: Bool) {
    thick = v
    if let i = selected {
      let b = doc
      doc.shapes[i].width = lineWidth
      commit(from: b)
    }
    needsDisplay = true
    onChange?()
  }

  func nudge(_ dx: CGFloat, _ dy: CGFloat) {
    guard let i = selected else { return }
    let b = doc
    doc.shapes[i].offset(dx / scale, dy / scale)
    commit(from: b)
    needsDisplay = true
  }

  @objc func duplicate(_ sender: Any?) {
    guard let i = selected, tool != .crop else { return }
    let b = doc
    var s = doc.shapes[i]
    s.offset(14 / scale, -14 / scale)
    doc.shapes.append(s)
    select(doc.shapes.count - 1)
    commit(from: b)
  }

  @objc func delete(_ sender: Any?) {
    guard let i = selected, tool != .crop else { return }
    let b = doc
    doc.shapes.remove(at: i)
    selected = nil
    commit(from: b)
    needsDisplay = true
  }

  @objc func undoEdit(_ sender: Any?) {
    guard let d = undoStack.popLast() else { return }
    if tool == .crop { setTool(lastDrawTool) }
    redoStack.append(doc)
    doc = d
    selected = nil
    needsDisplay = true
    onChange?()
  }

  @objc func redoEdit(_ sender: Any?) {
    guard let d = redoStack.popLast() else { return }
    if tool == .crop { setTool(lastDrawTool) }
    undoStack.append(doc)
    doc = d
    selected = nil
    needsDisplay = true
    onChange?()
  }

  override func keyDown(with e: NSEvent) {
    let step: CGFloat = e.modifierFlags.contains(.shift) ? 10 : 1
    switch e.keyCode {
    case 51, 117: delete(nil); return
    case 36, 76: applyCrop(); return
    case 53:
      if tool == .crop { setTool(lastDrawTool) } else { selected = nil; needsDisplay = true }
      return
    case 123: nudge(-step, 0); return
    case 124: nudge(step, 0); return
    case 125: nudge(0, -step); return
    case 126: nudge(0, step); return
    default: break
    }
    guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return super.keyDown(with: e) }
    switch e.charactersIgnoringModifiers?.lowercased() {
    case "v": setTool(.select)
    case "r": setTool(.rect)
    case "a": setTool(.arrow)
    case "c": setTool(.crop)
    case "1": setThick(false)
    case "2": setThick(true)
    default: super.keyDown(with: e)
    }
  }

  // MARK: Output

  func rendered() -> CGImage? {
    let r = doc.crop ?? imageBounds
    var space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
    if space.model != .rgb { space = CGColorSpace(name: CGColorSpace.sRGB)! }
    guard let ctx = CGContext(
      data: nil, width: Int(r.width), height: Int(r.height), bitsPerComponent: 8, bytesPerRow: 0,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.translateBy(x: -r.minX, y: -r.minY)
    render(ctx)
    return ctx.makeImage()
  }

  @discardableResult
  func save() -> Bool {
    if tool == .crop { applyCrop() }
    let type = UTType(filenameExtension: url.pathExtension) ?? .png
    guard let img = rendered(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
    else { return false }
    let props: [CFString: Any] = [
      kCGImagePropertyDPIWidth: 72 * ppp,
      kCGImagePropertyDPIHeight: 72 * ppp,
      kCGImageDestinationLossyCompressionQuality: 0.92,
    ]
    CGImageDestinationAddImage(dest, img, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return false }
    saved = doc
    onSaved?()
    onChange?()
    return true
  }

  @objc func saveImage(_ sender: Any?) {
    if !save() {
      let alert = NSAlert()
      alert.messageText = "Could not save \(url.lastPathComponent)"
      alert.runModal()
    }
  }

  @objc func copy(_ sender: Any?) {
    guard let img = rendered() else { return }
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.writeObjects([NSImage(cgImage: img, size: NSSize(width: CGFloat(img.width) / ppp, height: CGFloat(img.height) / ppp))])
  }
}

@MainActor
final class IconButton: NSButton {
  var on = false {
    didSet { layer?.backgroundColor = on ? NSColor.white.withAlphaComponent(0.2).cgColor : nil }
  }

  convenience init(_ image: NSImage?, _ tip: String, _ target: AnyObject, _ action: Selector) {
    self.init(frame: .zero)
    self.image = image?.withSymbolConfiguration(.init(pointSize: 15, weight: .regular)) ?? image
    imagePosition = .imageOnly
    isBordered = false
    toolTip = tip
    self.target = target
    self.action = action
    contentTintColor = .labelColor
    wantsLayer = true
    layer?.cornerRadius = 6
    widthAnchor.constraint(equalToConstant: 32).isActive = true
    heightAnchor.constraint(equalToConstant: 26).isActive = true
  }
}

let barColor = NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  ? NSColor(srgbRed: 100 / 255, green: 100 / 255, blue: 100 / 255, alpha: 1) : NSColor(white: 0.9, alpha: 1) }

@MainActor
final class FlatBar: NSView {
  override func draw(_ dirtyRect: NSRect) {
    barColor.setFill()
    bounds.fill()
  }

  override func mouseDown(with event: NSEvent) {
    window?.performDrag(with: event)
  }
}

final class EditorWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}

@MainActor
func textButton(_ title: String, _ target: AnyObject, _ action: Selector) -> NSButton {
  let b = NSButton(title: title, target: target, action: action)
  b.isBordered = false
  b.font = .systemFont(ofSize: 14)
  b.contentTintColor = .labelColor
  b.wantsLayer = true
  b.layer?.cornerRadius = 6
  b.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.1).cgColor
  b.widthAnchor.constraint(equalToConstant: b.intrinsicContentSize.width + 18).isActive = true
  b.heightAnchor.constraint(equalToConstant: 24).isActive = true
  return b
}

func lineImage(_ thickness: CGFloat) -> NSImage {
  let img = NSImage(size: NSSize(width: 22, height: 16), flipped: false) { r in
    NSColor.black.setFill()
    NSBezierPath(roundedRect: NSRect(x: 2, y: r.midY - thickness / 2, width: 18, height: thickness),
                 xRadius: thickness / 2, yRadius: thickness / 2).fill()
    return true
  }
  img.isTemplate = true
  return img
}

func separator() -> NSView {
  let v = NSBox()
  v.boxType = .separator
  v.heightAnchor.constraint(equalToConstant: 22).isActive = true
  return v
}

@MainActor
final class Editor: NSObject, NSWindowDelegate {
  let window: NSWindow
  let canvas: Canvas
  var toolButtons: [IconButton] = []
  var thin: IconButton!
  var thick: IconButton!
  var cropButton: NSButton!
  var onClose: (() -> Void)?
  var finderBoard: NSPasteboard?
  var finderType = ""
  var answered = false

  init?(url: URL) {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Int,
          let h = props[kCGImagePropertyPixelHeight] as? Int,
          let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h),
          ] as CFDictionary)
    else { return nil }
    let dpi = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
    let ppp = max(1, CGFloat(dpi) / 72)
    canvas = Canvas(url: url, image: image, ppp: ppp)

    let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1400, height: 900)
    let barHeight: CGFloat = 38
    let iw = CGFloat(image.width) / ppp + 32, ih = CGFloat(image.height) / ppp + 32
    let fit = min(1, screen.width * 0.85 / iw, (screen.height * 0.85 - barHeight) / ih)
    let size = NSSize(width: max(640, iw * fit), height: max(320, ih * fit + barHeight))
    window = EditorWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.borderless, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
    super.init()

    window.title = url.lastPathComponent
    window.representedURL = url
    window.backgroundColor = .clear
    window.isOpaque = false
    window.hasShadow = true
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.minSize = NSSize(width: 640, height: 320)

    for (tool, symbol, tip) in [(Tool.select, "cursorarrow", "Select (V)"), (.rect, "rectangle", "Rectangle (R)"),
                                (.arrow, "arrow.up.right", "Arrow (A)"), (.crop, "crop", "Crop (C)")] {
      let b = IconButton(NSImage(systemSymbolName: symbol, accessibilityDescription: tip), tip, self, #selector(toolPicked))
      b.tag = tool.rawValue
      toolButtons.append(b)
    }
    thin = IconButton(lineImage(1.5), "Thin (1)", self, #selector(sizePicked))
    thick = IconButton(lineImage(4), "Thick (2)", self, #selector(sizePicked))
    thick.tag = 1

    let swatch = NSImageView(image: NSImage(systemSymbolName: "square.fill", accessibilityDescription: "Red")!
      .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))!)
    swatch.contentTintColor = NSColor(cgColor: red)
    swatch.toolTip = "Red"

    cropButton = textButton("Crop", self, #selector(cropPressed))
    let done = textButton("Done", self, #selector(donePressed))
    let spacer = NSView()
    spacer.setContentHuggingPriority(.init(1), for: .horizontal)

    let close = IconButton(NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close"),
                           "Close (Cmd W)", self, #selector(closePressed))
    close.contentTintColor = .secondaryLabelColor
    let bar = NSStackView(views: [close, separator()] + Array(toolButtons[0...2]) + [separator(), thin, thick, swatch, separator(),
                                                            toolButtons[3], cropButton, spacer, done])
    bar.orientation = .horizontal
    bar.spacing = 6
    bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 12)
    bar.setCustomSpacing(14, after: toolButtons[2])
    bar.setCustomSpacing(14, after: swatch)

    let barBackground = FlatBar()
    barBackground.translatesAutoresizingMaskIntoConstraints = false
    bar.translatesAutoresizingMaskIntoConstraints = false
    canvas.translatesAutoresizingMaskIntoConstraints = false

    let root = NSView()
    root.addSubview(canvas)
    root.addSubview(barBackground)
    barBackground.addSubview(bar)
    NSLayoutConstraint.activate([
      barBackground.topAnchor.constraint(equalTo: root.topAnchor),
      barBackground.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      barBackground.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      barBackground.heightAnchor.constraint(equalToConstant: barHeight),
      bar.leadingAnchor.constraint(equalTo: barBackground.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: barBackground.trailingAnchor),
      bar.centerYAnchor.constraint(equalTo: barBackground.centerYAnchor),
      canvas.topAnchor.constraint(equalTo: barBackground.bottomAnchor),
      canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor),
    ])
    root.wantsLayer = true
    root.layer?.cornerRadius = 10
    root.layer?.masksToBounds = true
    window.contentView = root

    canvas.onChange = { [weak self] in self?.sync() }
    canvas.onSaved = { [weak self] in self?.sendToFinder() }
    sync()
    window.center()
    window.makeFirstResponder(canvas)
    window.invalidateShadow()
  }

  func sync() {
    toolButtons.forEach { $0.on = $0.tag == canvas.tool.rawValue }
    thin.on = !canvas.thick
    thick.on = canvas.thick
    cropButton.isHidden = canvas.tool != .crop
    window.isDocumentEdited = canvas.doc != canvas.saved
  }

  @objc func toolPicked(_ sender: NSButton) {
    canvas.setTool(Tool(rawValue: sender.tag) ?? .select)
    window.makeFirstResponder(canvas)
  }

  @objc func sizePicked(_ sender: NSButton) {
    canvas.setThick(sender.tag == 1)
    window.makeFirstResponder(canvas)
  }

  @objc func closePressed() {
    if windowShouldClose(window) { window.close() }
  }

  @objc func cropPressed() {
    canvas.applyCrop()
    window.makeFirstResponder(canvas)
  }

  @objc func donePressed() {
    if window.isDocumentEdited && !canvas.save() {
      canvas.saveImage(nil)
      return
    }
    window.close()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard window.isDocumentEdited else { return true }
    let alert = NSAlert()
    alert.messageText = "Save changes to \(canvas.url.lastPathComponent)?"
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Don't Save")
    alert.addButton(withTitle: "Cancel")
    switch alert.runModal() {
    case .alertFirstButtonReturn: return canvas.save()
    case .alertSecondButtonReturn: return true
    default: return false
    }
  }

  func sendToFinder() {
    guard let board = finderBoard, !answered, let data = try? Data(contentsOf: canvas.url) else { return }
    answered = true
    board.declareTypes([.init(finderType), finderResult], owner: nil)
    board.setData(data, forType: .init(finderType))
    board.setString("done", forType: finderResult)
    DispatchQueue.main.async { self.window.close() }
  }

  func windowWillClose(_ notification: Notification) {
    if let board = finderBoard, !answered {
      answered = true
      board.declareTypes([finderResult], owner: nil)
      board.setString("cancel", forType: finderResult)
    }
    onClose?()
  }
}

@MainActor
final class App: NSObject, NSApplicationDelegate {
  var editors: [Editor] = []

  func applicationDidFinishLaunching(_ notification: Notification) {
    buildMenu()
    DispatchQueue.main.async {
      if self.editors.isEmpty { self.openDocument(nil) }
    }
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    for url in urls {
      if url.scheme == "annotate" && url.host == "finder" {
        openFinderSelection()
      } else if url.scheme == "annotate" {
        edit(url)
      } else {
        open(url)
      }
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func openFinderSelection() {
    let script = NSAppleScript(source: """
      set out to ""
      tell application "Finder"
        repeat with f in (get selection)
          set out to out & POSIX path of (f as alias) & linefeed
        end repeat
      end tell
      return out
      """)
    var error: NSDictionary?
    let paths = script?.executeAndReturnError(&error).stringValue?.split(separator: "\n") ?? []
    if paths.isEmpty {
      let alert = NSAlert()
      alert.messageText = "Annotate could not ask Finder which file is selected"
      alert.informativeText = "Allow it in System Settings, Privacy & Security, Automation."
      alert.runModal()
      if editors.isEmpty { NSApp.terminate(nil) }
      return
    }
    paths.forEach { open(URL(fileURLWithPath: String($0))) }
  }

  func edit(_ link: URL) {
    var query: [String: String] = [:]
    URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.forEach { query[$0.name] = $0.value }
    guard let name = query["board"], let type = query["type"], let file = query["name"] else { return }
    let board = NSPasteboard(name: .init(name))
    guard let data = board.data(forType: .init(type)) else { return }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent((file as NSString).lastPathComponent)
    guard (try? data.write(to: url)) != nil, let editor = open(url) else {
      board.declareTypes([finderResult], owner: nil)
      board.setString("cancel", forType: finderResult)
      return
    }
    editor.finderBoard = board
    editor.finderType = type
  }

  @discardableResult
  func open(_ url: URL) -> Editor? {
    guard let editor = Editor(url: url) else {
      let alert = NSAlert()
      alert.messageText = "Could not open \(url.lastPathComponent)"
      alert.runModal()
      return nil
    }
    editor.onClose = { [weak self, weak editor] in self?.editors.removeAll { $0 === editor } }
    editors.append(editor)
    let screen = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
    let size = editor.window.frame.size
    editor.window.setFrameOrigin(NSPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2))
    editor.window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    return editor
  }

  @objc func openDocument(_ sender: Any?) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.allowsMultipleSelection = true
    if panel.runModal() == .OK {
      panel.urls.forEach { open($0) }
    } else if editors.isEmpty {
      NSApp.terminate(nil)
    }
  }

  func buildMenu() {
    let main = NSMenu()
    func submenu(_ title: String, _ items: [NSMenuItem]) {
      let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      let menu = NSMenu(title: title)
      items.forEach(menu.addItem)
      item.submenu = menu
      main.addItem(item)
    }
    func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
      let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
      i.keyEquivalentModifierMask = mods
      return i
    }
    let open = item("Open…", #selector(openDocument), "o")
    open.target = self
    submenu("Annotate", [item("Quit Annotate", #selector(NSApplication.terminate), "q")])
    submenu("File", [open, item("Close", #selector(Editor.closePressed), "w"),
                     item("Save", #selector(Canvas.saveImage), "s")])
    submenu("Edit", [item("Undo", #selector(Canvas.undoEdit), "z"),
                     item("Redo", #selector(Canvas.redoEdit), "z", [.command, .shift]),
                     .separator(),
                     item("Copy Image", #selector(Canvas.copy(_:)), "c"),
                     item("Duplicate", #selector(Canvas.duplicate), "d"),
                     item("Delete", #selector(Canvas.delete(_:)), "")])
    NSApp.mainMenu = main
  }
}

MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = App()
  app.delegate = delegate
  app.setActivationPolicy(.regular)
  app.run()
}
