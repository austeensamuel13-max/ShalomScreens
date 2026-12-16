// The app icon (a screen in Churchfront's colours), drawn as shapes so it is sharp at every size. The `lights`
// variant is the matching icon for the lights app.
// Drawn as shapes so they are sharp at every size. Coordinates are in the artwork's 648 point tile (y down).
// Usage: swift Tools/make_icons.swift display <out dir>   (writes display-icon-1024.png and AppIcon.icns; copy AppIcon.icns to Resources/)
import AppKit

let midnight = NSColor(srgbRed: 0x09/255, green: 0x10/255, blue: 0x18/255, alpha: 1)
let edge = NSColor(srgbRed: 0x4B/255, green: 0x50/255, blue: 0x55/255, alpha: 1)
let light = NSColor(srgbRed: 0xDA/255, green: 0xED/255, blue: 0xFA/255, alpha: 1)
let mid = NSColor(srgbRed: 0x5C/255, green: 0xA2/255, blue: 0xD9/255, alpha: 1)
let dark = NSColor(srgbRed: 0x2F/255, green: 0x5F/255, blue: 0x87/255, alpha: 1)
let pillRim = NSColor(srgbRed: 0x37/255, green: 0x3D/255, blue: 0x47/255, alpha: 1)

let which = CommandLine.arguments[1]
let outDir = URL(fileURLWithPath: CommandLine.arguments[2])

func draw(_ size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let k = size / 1024
    // Artwork tile 12...636 maps to the macOS icon tile 100...924 (of 1024).
    func P(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: (100 + (x - 12) * 824 / 624) * k, y: (1024 - (100 + (y - 12) * 824 / 624)) * k) }
    func L(_ v: CGFloat) -> CGFloat { v * 824 / 624 * k }
    // A bar: round on the left, cut on the brand's slant on the right (top right further out than bottom right).
    func bar(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ c: NSColor) {
        let h = y1 - y0, slant = h * 0.2, r = h / 2
        let p = NSBezierPath()
        p.move(to: P(x0 + r, y0)); p.line(to: P(x1, y0)); p.line(to: P(x1 - slant, y1)); p.line(to: P(x0 + r, y1))
        p.appendArc(withCenter: P(x0 + r, y0 + r), radius: L(r), startAngle: 270, endAngle: 90, clockwise: true)
        p.close(); c.setFill(); p.fill()
    }
    // The tile.
    let tile = NSBezierPath(roundedRect: NSRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k), xRadius: 180 * k, yRadius: 180 * k)
    midnight.setFill(); tile.fill()
    edge.setStroke(); tile.lineWidth = max(1, 5 * k); tile.stroke()

    if which == "lights" {
        // A light on top of a stack of cues.
        let rim = NSBezierPath(roundedRect: NSRect(x: P(228, 155).x, y: P(228, 155).y, width: L(188), height: L(58)), xRadius: L(29), yRadius: L(29))
        pillRim.setFill(); rim.fill()
        let pill = NSBezierPath(roundedRect: NSRect(x: P(247, 144).x, y: P(247, 144).y, width: L(150), height: L(36)), xRadius: L(18), yRadius: L(18))
        light.setFill(); pill.fill()
        bar(218, 191, 445, 281, light)
        bar(160, 303, 488, 400, mid)
        bar(102, 422, 528, 522, dark)
    } else {
        // A screen on its stand, showing a stack of cues.
        func frame(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ r: CGFloat) -> NSBezierPath {
            let slant = (y1 - y0) * 0.124
            let p = NSBezierPath()
            p.move(to: P(x0 + r, y0)); p.line(to: P(x1, y0)); p.line(to: P(x1 - slant, y1)); p.line(to: P(x0 + r, y1))
            p.appendArc(withCenter: P(x0 + r, y1 - r), radius: L(r), startAngle: 270, endAngle: 180, clockwise: true)
            p.line(to: P(x0, y0 + r))
            p.appendArc(withCenter: P(x0 + r, y0 + r), radius: L(r), startAngle: 180, endAngle: 90, clockwise: true)
            p.close(); return p
        }
        // The stand under the screen.
        let neck = NSBezierPath()
        neck.move(to: P(292, 405)); neck.line(to: P(360, 405)); neck.line(to: P(352, 458)); neck.line(to: P(284, 458)); neck.close()
        dark.setFill(); neck.fill()
        bar(177, 452, 465, 520, dark)
        let outer = frame(108, 112, 557, 413, 46), inner = frame(130, 133, 531, 391, 28)
        light.setFill(); outer.fill()
        midnight.setFill(); inner.fill()
        bar(177, 184, 465, 247, mid)
        bar(165, 274, 385, 338, dark)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
try! draw(1024).representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent("\(which)-icon-1024.png"))
let set = outDir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for (px, name) in [(16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"), (128, "128x128"), (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"), (512, "512x512"), (1024, "512x512@2x")] {
    try! draw(CGFloat(px)).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent("icon_\(name).png"))
}
let p = Process(); p.launchPath = "/usr/bin/iconutil"; p.arguments = ["-c", "icns", set.path, "-o", outDir.appendingPathComponent("AppIcon.icns").path]
p.launch(); p.waitUntilExit()
try? FileManager.default.removeItem(at: set)
print("wrote \(outDir.path)/AppIcon.icns")
