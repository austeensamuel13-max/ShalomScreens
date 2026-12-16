// The Churchfront Screens mark: an S drawn in the Churchfront icon's language.
// Same proportions as the CF icon's top piece: outer radius 220, band 150,
// inner counter 70, terminals cut on the brand's 12 degree slant.
// Usage: swift Tools/make_logo.swift <out dir>
import AppKit

// The Churchfront icon's own paths, from "Churchfront Icon - Grey.eps"
// (Brand Kit), in its 452.9 x 420.3 artboard, y down.
func churchfrontTop() -> CGMutablePath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 452.738, y: 0.155932))
    p.addLine(to: CGPoint(x: 424.208, y: 128.126))
    p.addLine(to: CGPoint(x: 180.694, y: 128.126))
    p.addCurve(to: CGPoint(x: 139.939, y: 145.041), control1: CGPoint(x: 164.8, y: 128.126), control2: CGPoint(x: 150.332, y: 134.648))
    p.addCurve(to: CGPoint(x: 123.026, y: 185.797), control1: CGPoint(x: 129.343, y: 155.434), control2: CGPoint(x: 123.026, y: 169.901))
    p.addCurve(to: CGPoint(x: 176.008, y: 243.263), control1: CGPoint(x: 123.026, y: 215.955), control2: CGPoint(x: 146.256, y: 240.815))
    p.addLine(to: CGPoint(x: 149.517, y: 367.768))
    p.addCurve(to: CGPoint(x: 0.148132, y: 185.797), control1: CGPoint(x: 64.3384, y: 351.06), control2: CGPoint(x: 0.148132, y: 275.865))
    p.addCurve(to: CGPoint(x: 185.789, y: 0.155932), control1: CGPoint(x: 0.148132, y: 83.2961), control2: CGPoint(x: 83.2896, y: 0.155932))
    p.closeSubpath()
    return p
}

/// The icon's lower piece as drawn. `s` is false for the original Churchfront icon.
func churchfrontBottom(continuingIntoS s: Bool) -> CGMutablePath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 398.532, y: 243.669))
    if !s {
        p.addLine(to: CGPoint(x: 370.92, y: 367.981))
        p.addLine(to: CGPoint(x: 367.355, y: 367.972))
    } else {
        // Instead of ending in its slanted cut, the band carries on round the
        // right as the S's lower bowl and back along the bottom to the icon's
        // own cut. The turn starts where the lower piece's curve ends (341.067,
        // tangent and level) and is fast enough that the bowl's far right lines
        // up with the top bar's far right (452.738). Outer and inner edges are
        // ellipses; vertically the band stays the lower piece's 124.3.
        let band: CGFloat = 367.98 - 243.669
        let top: CGFloat = 243.669, ry: CGFloat = 185.64
        let c = CGPoint(x: 341.067, y: top + ry)
        let rx = 452.738 - c.x
        let ryIn = ry - band, rxIn = innerWidth
        let slant: CGFloat = 28.53 / 127.97                 // the icon's own cut, about 12.6 degrees
        let bottom = c.y + ry, barTop = c.y + ryIn
        let leftBottom = CGPoint(x: 0.148132, y: bottom)      // lines up with the top piece's far left
        let leftTop = CGPoint(x: leftBottom.x + band * slant, y: barTop)
        p.addLine(to: CGPoint(x: c.x, y: top))
        halfEllipse(p, c, rx, ry, clockwise: true)            // round the right, down
        p.addLine(to: leftBottom)                             // the bottom bar
        p.addLine(to: leftTop)                                // the cut
        p.addLine(to: CGPoint(x: c.x, y: barTop))
        if rxIn > 0.5 { halfEllipse(p, c, rxIn, ryIn, clockwise: false) }   // the counter, up
        else { p.addLine(to: CGPoint(x: c.x, y: c.y - ryIn)) }
        p.addLine(to: CGPoint(x: 367.355, y: 367.972))
    }
    p.addCurve(to: CGPoint(x: 303.777, y: 420.14), control1: CGPoint(x: 336.584, y: 368.176), control2: CGPoint(x: 310.094, y: 389.982))
    p.addLine(to: CGPoint(x: 180.49, y: 420.14))
    p.addLine(to: CGPoint(x: 191.699, y: 364.918))
    p.addCurve(to: CGPoint(x: 341.067, y: 243.669), control1: CGPoint(x: 206.575, y: 294.207), control2: CGPoint(x: 268.93, y: 243.669))
    p.closeSubpath()
    return p
}

/// Width of the lower bowl's counter at its right end (0 is a hard cut).
var innerWidth: CGFloat = 30

/// Half an ellipse on the right of `c`: from the top down (clockwise in y
/// down) or from the bottom up.
func halfEllipse(_ p: CGMutablePath, _ c: CGPoint, _ rx: CGFloat, _ ry: CGFloat, clockwise: Bool) {
    let k: CGFloat = 0.5522847498
    if clockwise {   // top -> right -> bottom
        p.addCurve(to: CGPoint(x: c.x + rx, y: c.y), control1: CGPoint(x: c.x + rx * k, y: c.y - ry), control2: CGPoint(x: c.x + rx, y: c.y - ry * k))
        p.addCurve(to: CGPoint(x: c.x, y: c.y + ry), control1: CGPoint(x: c.x + rx, y: c.y + ry * k), control2: CGPoint(x: c.x + rx * k, y: c.y + ry))
    } else {         // bottom -> right -> top
        p.addCurve(to: CGPoint(x: c.x + rx, y: c.y), control1: CGPoint(x: c.x + rx * k, y: c.y + ry), control2: CGPoint(x: c.x + rx, y: c.y + ry * k))
        p.addCurve(to: CGPoint(x: c.x, y: c.y - ry), control1: CGPoint(x: c.x + rx, y: c.y - ry * k), control2: CGPoint(x: c.x + rx * k, y: c.y - ry))
    }
}

/// The lower bowl: one stroke weight (the lower piece's band, 124.3) on all
/// three sides. The turn starts where the lower piece's curve ends (341.067)
/// and its outside reaches the top bar's far right (452.738); the bottom bar
/// runs to the top piece's far left (0.148) and ends in the icon's own cut.
/// The inside sits one band in from the outside, so it closes where the turn
/// is tighter than the band.
func lowerBowl() -> CGMutablePath {
    let band: CGFloat = 367.98 - 243.669, top: CGFloat = 243.669
    let left: CGFloat = 0.148132, right: CGFloat = 452.738, start: CGFloat = 341.067
    let r = right - start                                  // the turn, 111.67
    let bottom = top + band + 122.67 + band                // counter as tall as before
    let slant: CGFloat = 28.53 / 127.97
    let inner = right - band
    let p = CGMutablePath()
    p.move(to: CGPoint(x: start, y: top))
    p.addArc(center: CGPoint(x: start, y: top + r), radius: r, startAngle: -.pi / 2, endAngle: 0, clockwise: false)
    p.addLine(to: CGPoint(x: right, y: bottom - r))
    p.addArc(center: CGPoint(x: start, y: bottom - r), radius: r, startAngle: 0, endAngle: .pi / 2, clockwise: false)
    p.addLine(to: CGPoint(x: left, y: bottom))                           // the bottom bar
    p.addLine(to: CGPoint(x: left + band * slant, y: bottom - band))     // the cut
    p.addLine(to: CGPoint(x: inner, y: bottom - band))
    p.addLine(to: CGPoint(x: inner, y: top + band))
    p.addLine(to: CGPoint(x: start, y: top + band))
    p.closeSubpath()
    return p
}

/// The S: the Churchfront top piece as drawn, the lower piece as drawn from
/// the split up to where its curve ends, and the lower bowl carrying it on.
func sPath(split: Bool) -> CGMutablePath {
    let keepLeft = CGPath(rect: CGRect(x: -100, y: -100, width: 341.067 + 100, height: 1000), transform: nil)
    let middle = churchfrontBottom(continuingIntoS: false).intersection(keepLeft)
    let out = CGMutablePath()
    out.addPath(churchfrontTop())
    out.addPath(middle.union(lowerBowl()))
    return out
}

let variant = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "twin"
var closeGap: CGFloat = 12
var W: CGFloat { 452.886 }
var H: CGFloat { 243.669 + 367.768 - (variant == "twin-close" ? 115.5 - closeGap : 0) }

func render(_ path: CGPath, size: Int, fg: NSColor, bg: NSColor?, inset: CGFloat, corner: CGFloat,
            lower: CGPath? = nil, lowerFg: NSColor? = nil) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(size)
    if let bg {
        ctx.setFillColor(bg.cgColor)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: s, height: s), cornerWidth: corner * s, cornerHeight: corner * s, transform: nil))
        ctx.fillPath()
    }
    let box = s * (1 - 2 * inset)
    let scale = box / max(W, H)
    ctx.translateBy(x: (s - W * scale) / 2, y: (s + H * scale) / 2)
    ctx.scaleBy(x: scale, y: -scale)                    // y down
    ctx.addPath(path)
    ctx.setFillColor(fg.cgColor)
    ctx.fillPath()
    if let lower, let lowerFg {
        ctx.addPath(lower)
        ctx.setFillColor(lowerFg.cgColor)
        ctx.fillPath()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func svg(_ path: CGPath, fill: String) -> String {
    var d = ""
    path.applyWithBlock { el in
        let e = el.pointee
        let pts = e.points
        func f(_ p: CGPoint) -> String { String(format: "%.2f %.2f", p.x, p.y) }
        switch e.type {
        case .moveToPoint: d += "M\(f(pts[0])) "
        case .addLineToPoint: d += "L\(f(pts[0])) "
        case .addQuadCurveToPoint: d += "Q\(f(pts[0])) \(f(pts[1])) "
        case .addCurveToPoint: d += "C\(f(pts[0])) \(f(pts[1])) \(f(pts[2])) "
        case .closeSubpath: d += "Z "
        @unknown default: break
        }
    }
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(Int(W)) \(Int(H))"><path fill="\(fill)" d="\(d)"/></svg>
    """
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let midnight = NSColor(srgbRed: 9/255, green: 14/255, blue: 20/255, alpha: 1)
let grey = NSColor(srgbRed: 230/255, green: 231/255, blue: 232/255, alpha: 1)
let refresh = NSColor(srgbRed: 202/255, green: 231/255, blue: 249/255, alpha: 1)
// The S's lower half takes the middle bar of the CueStack mark.
let deep = NSColor(srgbRed: 42/255, green: 143/255, blue: 212/255, alpha: 1)  // #2A8FD4
if CommandLine.arguments.count > 3, let w = Double(CommandLine.arguments[3]) { innerWidth = CGFloat(w) }
let mark: CGPath = {
    if variant == "twin-reach" {
        // The spaced twin, with both slanted ends carried toward each other
        // along their own bands until the cuts are `closeGap` apart: one
        // middle stroke, one hairline split on the icon's angle.
        let top = churchfrontTop()
        var spin = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 452.886, ty: 243.669 + 367.768)
        // The top piece's end: its cut runs from (176.008, 243.263) to (149.517, 367.768).
        let cutTop = CGPoint(x: 176.008, y: 243.263), cutBottom = CGPoint(x: 149.517, y: 367.768)
        let copyCutTop = CGPoint(x: 452.886 - cutBottom.x, y: 611.437 - cutBottom.y)   // (303.369, 243.669)
        // Horizontal distance between the two parallel cuts, at the top edge.
        let slope = (cutTop.x - cutBottom.x) / (cutBottom.y - cutTop.y)               // x per unit y up the cut
        let copyAtTop = copyCutTop.x + (copyCutTop.y - cutTop.y) * slope
        let reach = (copyAtTop - cutTop.x - closeGap) / 2
        let ext = CGMutablePath()
        ext.move(to: cutTop)
        ext.addLine(to: CGPoint(x: cutTop.x + reach, y: cutTop.y))
        ext.addLine(to: CGPoint(x: cutBottom.x + reach, y: cutBottom.y))
        ext.addLine(to: cutBottom)
        ext.closeSubpath()
        let piece = top.union(ext)
        let p = CGMutablePath()
        p.addPath(piece)
        p.addPath(piece.copy(using: &spin)!)
        return p
    }
    if variant == "twin" || variant == "twin-close" {
        // The top piece and a copy turned 180 degrees below it. The copy's
        // upturned end sits level with the top piece's lower end.
        let p = CGMutablePath()
        let top = churchfrontTop()
        // Spaced: the open space between the pieces is 115.5 units. Close: the
        // copy slides up until only `closeGap` remains, in both places at once.
        let lift: CGFloat = variant == "twin-close" ? 115.5 - closeGap : 0
        var spin = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 452.886, ty: 243.669 + 367.768 - lift)
        p.addPath(top)
        p.addPath(top.copy(using: &spin)!)
        return p
    }
    if variant == "churchfront" {
        let p = CGMutablePath(); p.addPath(churchfrontTop()); p.addPath(churchfrontBottom(continuingIntoS: false)); return p
    }
    return sPath(split: true)
}()

/// The twin S in two pieces, for the two-tone app icon.
let twinTop: CGPath = churchfrontTop()
let twinLower: CGPath = {
    let lift: CGFloat = variant == "twin-close" ? 115.5 - closeGap : 0
    var spin = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 452.886, ty: 243.669 + 367.768 - lift)
    return churchfrontTop().copy(using: &spin)!
}()
let twoTone = variant == "twin" || variant == "twin-close"
func icon(_ size: Int) -> NSBitmapImageRep {
    twoTone ? render(twinTop, size: size, fg: refresh, bg: midnight, inset: 0.2, corner: 0.225, lower: twinLower, lowerFg: deep)
            : render(mark, size: size, fg: refresh, bg: midnight, inset: 0.2, corner: 0.225)
}

func png(_ rep: NSBitmapImageRep, _ name: String) { try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name)) }
png(icon(1024), "mark-icon-1024.png")
png(render(mark, size: 512, fg: grey, bg: nil, inset: 0.02, corner: 0), "screens-mark-grey.png")
png(render(mark, size: 512, fg: refresh, bg: nil, inset: 0.02, corner: 0), "screens-mark-refresh.png")
png(render(mark, size: 512, fg: midnight, bg: nil, inset: 0.02, corner: 0), "screens-mark-midnight.png")
for (name, hex) in [("grey", "#E6E7E8"), ("refresh", "#CAE7F9"), ("midnight", "#090E14")] {
    try! svg(mark, fill: hex).write(to: out.appendingPathComponent("screens-mark-\(name).svg"), atomically: true, encoding: .utf8)
}
// The app icon set.
if variant != "preview" {
    let set = out.appendingPathComponent("AppIcon.iconset")
    try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for s in [16, 32, 128, 256, 512] {
        png(icon(s), "AppIcon.iconset/icon_\(s)x\(s).png")
        png(icon(s * 2), "AppIcon.iconset/icon_\(s)x\(s)@2x.png")
    }
}
print("wrote \(out.path)")
