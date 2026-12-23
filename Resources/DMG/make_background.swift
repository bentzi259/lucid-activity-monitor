// Draws the disk-image window background, 1x and 2x (background.png, background@2x.png; release.sh joins them
// into one HiDPI TIFF). Run: swift Resources/DMG/make_background.swift Resources/DMG
import AppKit
for (scale, name) in [(1, "background.png"), (2, "background@2x.png")] {
    let w = 640, h = 400
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w * scale, pixelsHigh: h * scale, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: w, height: h)
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let r = NSRect(x: 0, y: 0, width: w, height: h)
    NSGradient(colors: [NSColor(red: 0.97, green: 0.97, blue: 1.0, alpha: 1), NSColor(red: 0.89, green: 0.89, blue: 0.97, alpha: 1)])!.draw(in: r, angle: -90)
    // arrow from the app (x 170) to Applications (x 470), icons centred at y 200 (Finder y from top = 200)
    let a = NSBezierPath(); a.lineWidth = 6; a.lineCapStyle = .round; a.lineJoinStyle = .round
    a.move(to: NSPoint(x: 262, y: 200)); a.line(to: NSPoint(x: 372, y: 200))
    a.move(to: NSPoint(x: 352, y: 220)); a.line(to: NSPoint(x: 376, y: 200)); a.line(to: NSPoint(x: 352, y: 180))
    NSColor(red: 0.42, green: 0.36, blue: 0.85, alpha: 0.9).setStroke(); a.stroke()
    let p = NSMutableParagraphStyle(); p.alignment = .center
    let title: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: NSColor(red: 0.12, green: 0.11, blue: 0.25, alpha: 1), .paragraphStyle: p]
    ("Drag Lucid to Applications" as NSString).draw(in: NSRect(x: 0, y: 330, width: w, height: 30), withAttributes: title)
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] + "/" + name : name))
}
