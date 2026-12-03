import AppKit

let canvas = NSRect(x: 0, y: 0, width: 1024, height: 1024)
let image = NSImage(size: canvas.size, flipped: false) { _ in
    let tile = NSBezierPath(roundedRect: canvas.insetBy(dx: 72, dy: 72), xRadius: 192, yRadius: 192)
    let start = NSColor(srgbRed: 0.06, green: 0.19, blue: 0.32, alpha: 1)
    let end = NSColor(srgbRed: 0.05, green: 0.43, blue: 0.57, alpha: 1)
    NSGradient(starting: start, ending: end)?.draw(in: tile, angle: 65)
    let trace = NSBezierPath()
    trace.lineWidth = 40
    trace.lineCapStyle = .round
    trace.lineJoinStyle = .round
    let points = [(220, 512), (348, 512), (422, 650), (525, 365), (615, 512), (804, 512)]
        .map { NSPoint(x: $0.0, y: $0.1) }
    trace.move(to: points[0])
    for point in points.dropFirst() { trace.line(to: point) }
    NSColor.white.setStroke()
    trace.stroke()
    NSColor(srgbRed: 0.46, green: 0.94, blue: 0.92, alpha: 1).setFill()
    for point in [points[0], points[points.count - 1]] {
        NSBezierPath(ovalIn: NSRect(x: point.x - 34, y: point.y - 34, width: 68, height: 68)).fill()
    }
    return true
}
let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
