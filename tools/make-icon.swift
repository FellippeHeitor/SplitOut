// Draws Resources/AppIcon.icns. Run from the repository root: swift tools/make-icon.swift
import AppKit

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(srgbRed: 0.09, green: 0.11, blue: 0.16, alpha: 1),
               ending: NSColor(srgbRed: 0.20, green: 0.24, blue: 0.33, alpha: 1))!.draw(in: plate, angle: 60)

    let start = CGPoint(x: 290, y: 512)
    let ends: [(CGPoint, NSColor)] = [
        (CGPoint(x: 734, y: 734), NSColor(srgbRed: 0.75, green: 0.40, blue: 1.00, alpha: 1)),
        (CGPoint(x: 734, y: 512), NSColor(srgbRed: 0.16, green: 0.80, blue: 0.85, alpha: 1)),
        (CGPoint(x: 734, y: 290), NSColor(srgbRed: 1.00, green: 0.60, blue: 0.20, alpha: 1)),
    ]
    for (end, color) in ends {
        let path = CGMutablePath()
        path.move(to: start)
        path.addCurve(to: end, control1: CGPoint(x: 530, y: start.y), control2: CGPoint(x: 480, y: end.y))
        c.saveGState()
        c.setShadow(offset: .zero, blur: 40 * CGFloat(pixels) / 1024, color: color.withAlphaComponent(0.8).cgColor)
        c.setStrokeColor(color.cgColor)
        c.setLineWidth(46)
        c.setLineCap(.round)
        c.addPath(path)
        c.strokePath()
        c.restoreGState()
    }
    func jack(_ p: CGPoint, _ color: NSColor, _ r: CGFloat) {
        c.setFillColor(color.cgColor)
        c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        c.setFillColor(NSColor(srgbRed: 0.09, green: 0.11, blue: 0.16, alpha: 1).cgColor)
        c.fillEllipse(in: CGRect(x: p.x - r * 0.45, y: p.y - r * 0.45, width: r * 0.9, height: r * 0.9))
    }
    for (end, color) in ends { jack(end, color, 72) }
    jack(start, .white, 92)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try p.run()
p.waitUntilExit()
try? FileManager.default.removeItem(at: set)
exit(p.terminationStatus)
