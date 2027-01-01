// Draws the app icon: a blue folder with a padlock on it. Usage: swift make-icon.swift out.iconset
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
    }
    func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
    c(38, 120, 200).setFill()
    rr(92, 560, 380, 290, 60).fill()
    rr(92, 190, 840, 580, 70).fill()
    NSGradient(starting: c(122, 200, 250), ending: c(62, 152, 232))!.draw(in: rr(92, 150, 840, 540, 70), angle: -90)
    NSColor.white.setStroke()
    let shackle = NSBezierPath()
    shackle.lineWidth = 46
    shackle.move(to: NSPoint(x: 422, y: 420)); shackle.line(to: NSPoint(x: 422, y: 500))
    shackle.appendArc(withCenter: NSPoint(x: 512, y: 500), radius: 90, startAngle: 180, endAngle: 0, clockwise: true)
    shackle.line(to: NSPoint(x: 602, y: 420)); shackle.stroke()
    NSColor.white.setFill()
    rr(372, 230, 280, 220, 44).fill()
    c(52, 138, 218).setFill()
    NSBezierPath(ovalIn: NSRect(x: 484, y: 335, width: 56, height: 56)).fill()
    rr(499, 280, 26, 80, 13).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
