// Draws the app icon: a front view of the 8BitDo Ultimate C (lavender shell, purple d-pad, sticks
// and A/B/X/Y buttons, three small centre buttons, round Home button) and writes it as an .icns.
// Shapes and positions are traced from a product photo (1640 px wide; the controller spans
// x 330…1240, y 150…800 in it), so all coordinates below are in that photo's pixels.
//
//   swift Tools/make-icon.swift <shell hex> <accent hex> <output.icns>
//   e.g. swift Tools/make-icon.swift C8C0DE 7F6CA2 HostApp/AppIcon.icns

import AppKit

let args = CommandLine.arguments
func color(_ hex: String) -> NSColor? {
    guard let rgb = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) else { return nil }
    return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
                   blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
}
guard args.count == 4, let shell = color(args[1]), let accent = color(args[2]) else {
    print("usage: make-icon.swift <shell hex> <accent hex> <output.icns>")
    exit(2)
}

func lighter(_ c: NSColor, _ f: CGFloat) -> NSColor { c.blended(withFraction: f, of: .white) ?? c }
func darker(_ c: NSColor, _ f: CGFloat) -> NSColor { c.blended(withFraction: f, of: .black) ?? c }

func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
}

func fill(_ path: NSBezierPath, _ top: NSColor, _ bottom: NSColor, shadow: CGFloat = 0, stroke: NSColor? = nil, width: CGFloat = 2) {
    NSGraphicsContext.saveGraphicsState()
    if shadow > 0 {
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(0.28)
        s.shadowOffset = NSSize(width: 0, height: -shadow * 0.5)   // flipped context: positive y is down
        s.shadowBlurRadius = shadow
        s.set()
        top.setFill()
        path.fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: top, ending: bottom)?.draw(in: path, angle: 90)   // flipped: 90° runs top to bottom
    if let stroke {
        stroke.setStroke()
        path.lineWidth = width
        path.stroke()
    }
}

// Controller outline, traced from the photo.
func bodyPath() -> NSBezierPath {
    let p = NSBezierPath()
    p.move(to: NSPoint(x: 500, y: 165))
    p.line(to: NSPoint(x: 1080, y: 165))
    p.curve(to: NSPoint(x: 1215, y: 330), controlPoint1: NSPoint(x: 1160, y: 165), controlPoint2: NSPoint(x: 1200, y: 230))
    p.curve(to: NSPoint(x: 1235, y: 600), controlPoint1: NSPoint(x: 1235, y: 420), controlPoint2: NSPoint(x: 1240, y: 520))
    p.curve(to: NSPoint(x: 1150, y: 800), controlPoint1: NSPoint(x: 1232, y: 720), controlPoint2: NSPoint(x: 1210, y: 800))
    p.curve(to: NSPoint(x: 1050, y: 700), controlPoint1: NSPoint(x: 1100, y: 800), controlPoint2: NSPoint(x: 1080, y: 760))
    p.curve(to: NSPoint(x: 960, y: 625), controlPoint1: NSPoint(x: 1020, y: 650), controlPoint2: NSPoint(x: 1000, y: 625))
    p.line(to: NSPoint(x: 680, y: 625))
    p.curve(to: NSPoint(x: 590, y: 700), controlPoint1: NSPoint(x: 640, y: 625), controlPoint2: NSPoint(x: 620, y: 650))
    p.curve(to: NSPoint(x: 430, y: 800), controlPoint1: NSPoint(x: 560, y: 760), controlPoint2: NSPoint(x: 490, y: 800))
    p.curve(to: NSPoint(x: 345, y: 600), controlPoint1: NSPoint(x: 370, y: 800), controlPoint2: NSPoint(x: 348, y: 720))
    p.curve(to: NSPoint(x: 365, y: 330), controlPoint1: NSPoint(x: 342, y: 520), controlPoint2: NSPoint(x: 345, y: 420))
    p.curve(to: NSPoint(x: 500, y: 165), controlPoint1: NSPoint(x: 385, y: 230), controlPoint2: NSPoint(x: 420, y: 165))
    p.close()
    return p
}

func dpad(_ cx: CGFloat, _ cy: CGFloat) -> NSBezierPath {
    let arm: CGFloat = 27, len: CGFloat = 82, r: CGFloat = 9
    let p = NSBezierPath(roundedRect: NSRect(x: cx - arm, y: cy - len, width: 2 * arm, height: 2 * len), xRadius: r, yRadius: r)
    p.append(NSBezierPath(roundedRect: NSRect(x: cx - len, y: cy - arm, width: 2 * len, height: 2 * arm), xRadius: r, yRadius: r))
    p.windingRule = .nonZero
    return p
}

func stick(_ cx: CGFloat, _ cy: CGFloat, ring: CGFloat, cap: CGFloat) {
    // Recessed well in the shell, the stick's base ring, then the concave purple cap.
    fill(circle(cx, cy, ring + 10), darker(shell, 0.12), lighter(shell, 0.25))
    fill(circle(cx, cy, ring), lighter(shell, 0.30), shell, stroke: darker(shell, 0.12), width: 2)
    fill(circle(cx, cy, cap), lighter(accent, 0.08), darker(accent, 0.10), shadow: 10)
    fill(circle(cx, cy, cap * 0.68), darker(accent, 0.10), lighter(accent, 0.10))
}

func faceButton(_ cx: CGFloat, _ cy: CGFloat, _ letter: String) {
    fill(circle(cx, cy, 34), lighter(accent, 0.10), darker(accent, 0.08), shadow: 8)
    let font = NSFont.systemFont(ofSize: 40, weight: .semibold)
    let text = NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: lighter(shell, 0.45)])
    let size = text.size()
    text.draw(at: NSPoint(x: cx - size.width / 2, y: cy - size.height / 2))
}

func drawController() {
    // Shoulder buttons peeking out behind the top edge.
    for x in [CGFloat(440), 1010] {
        fill(NSBezierPath(roundedRect: NSRect(x: x, y: 148, width: 130, height: 60), xRadius: 26, yRadius: 26),
             lighter(shell, 0.35), shell, stroke: darker(shell, 0.10))
    }
    let body = bodyPath()
    fill(body, lighter(shell, 0.22), darker(shell, 0.06), shadow: 26, stroke: darker(shell, 0.12), width: 3)

    stick(520, 332, ring: 58, cap: 46)          // left stick
    fill(circle(655, 490, 92), darker(shell, 0.06), lighter(shell, 0.20))   // d-pad well
    fill(dpad(655, 490), lighter(accent, 0.06), darker(accent, 0.12), shadow: 8)
    fill(circle(655, 490, 14), darker(accent, 0.12), lighter(accent, 0.06))
    stick(918, 495, ring: 66, cap: 50)          // right stick

    // Home button: grey ring with a lighter centre.
    fill(circle(787, 258, 31), NSColor(srgbRed: 0.62, green: 0.60, blue: 0.67, alpha: 1),
         NSColor(srgbRed: 0.50, green: 0.48, blue: 0.56, alpha: 1), shadow: 4)
    fill(circle(787, 258, 20), lighter(shell, 0.40), lighter(shell, 0.15))

    // Three small centre buttons (−, ★, +).
    for x in [CGFloat(713), 787, 860] {
        fill(circle(x, 340, 23), lighter(shell, 0.45), shell, shadow: 5, stroke: darker(shell, 0.12))
    }

    faceButton(1065, 270, "Y")
    faceButton(993, 342, "X")
    faceButton(1137, 342, "B")
    faceButton(1065, 412, "A")
}

func render(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let base = NSGraphicsContext(bitmapImageRep: rep)!
    let cg = base.cgContext
    let s = CGFloat(size)
    // Dark purple macOS-style tile (Apple's grid: 824/1024 square, ~185/1024 corner radius), so the
    // lavender controller stands out against it.
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = base
    let inset = s * 100 / 1024, side = s * 824 / 1024, radius = s * 185 / 1024
    let tile = NSBezierPath(roundedRect: NSRect(x: inset, y: inset, width: side, height: side), xRadius: radius, yRadius: radius)
    let tileShadow = NSShadow()
    tileShadow.shadowColor = NSColor(white: 0, alpha: 0.35)
    tileShadow.shadowBlurRadius = s * 14 / 1024
    tileShadow.shadowOffset = NSSize(width: 0, height: -s * 6 / 1024)
    tileShadow.set()
    darker(accent, 0.35).setFill()
    tile.fill()
    NSShadow().set()
    NSGradient(starting: darker(accent, 0.05), ending: darker(accent, 0.45))!.draw(in: tile, angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // Top-down coordinates (like the photo), then map the controller's box onto the tile.
    cg.translateBy(x: 0, y: s)
    cg.scaleBy(x: 1, y: -1)
    let k = side * 0.88 / 910                    // controller is 910 photo-px wide
    let height = 660 * k
    cg.translateBy(x: (s - 910 * k) / 2 - 330 * k, y: (s - height) / 2 - 145 * k)
    cg.scaleBy(x: k, y: k)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    drawController()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon-\(getpid()).iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", args[3]]
try! task.run()
task.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
exit(task.terminationStatus)
