// Generic worship motion backgrounds, rendered on this Mac: soft drifting
// light, slow rising particles and gentle light rays, dark enough for white
// lyrics. Every motion is periodic over the clip, so each loop is seamless.
//
// Usage: swift Tools/make_motion.swift <out dir> [name ...]
import AVFoundation
import AppKit
import CoreGraphics

struct Palette {
    var name: String
    var base: [CGFloat]          // top and bottom of the backdrop, RGB pairs
    var lights: [[CGFloat]]      // drifting light colors, RGB
    var particle: [CGFloat]
    var rays: Bool
}

func rgb(_ hex: Int) -> [CGFloat] { [CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255] }

let palettes: [Palette] = [
    Palette(name: "Golden Hour", base: rgb(0x1A0F08) + rgb(0x050302),
            lights: [rgb(0xF2A541), rgb(0xE8743B), rgb(0xFFD58A)], particle: rgb(0xFFE2A8), rays: false),
    Palette(name: "Holy Light", base: rgb(0x0B1030) + rgb(0x03040C),
            lights: [rgb(0x5C6BFF), rgb(0x9A7BFF), rgb(0xCFE3FF)], particle: rgb(0xE6EEFF), rays: true),
    Palette(name: "Sunrise", base: rgb(0x220E14) + rgb(0x070305),
            lights: [rgb(0xF07A6A), rgb(0xF6B26B), rgb(0xFFD7B5)], particle: rgb(0xFFE9D6), rays: false),
    Palette(name: "Solid Ground", base: rgb(0x08181A) + rgb(0x020607),
            lights: [rgb(0x2E8C86), rgb(0x8FB8A8), rgb(0xD9C9A3)], particle: rgb(0xE8F2EC), rays: true),
    Palette(name: "Deep Water", base: rgb(0x041726) + rgb(0x010509),
            lights: [rgb(0x1F7FB8), rgb(0x3BB3C9), rgb(0xA8DDF0)], particle: rgb(0xD8F2FF), rays: false),
    Palette(name: "Embers", base: rgb(0x1C0A06) + rgb(0x060201),
            lights: [rgb(0xC2412D), rgb(0xE88A3A), rgb(0xF5C16C)], particle: rgb(0xFFC98A), rays: false),
    // The Mary and Martha sermon: warm and quiet, like late afternoon in a home.
    Palette(name: "Mary and Martha", base: rgb(0x1E1610) + rgb(0x080604),
            lights: [rgb(0xC98B4E), rgb(0x8C5A3C), rgb(0xE9CFA4)], particle: rgb(0xF4E3C6), rays: true),
]

let W = 1920, H = 1080, fps = 30, seconds = 20
let frames = fps * seconds
let tau = CGFloat.pi * 2

/// A light that drifts on closed paths: whole numbers of cycles per clip.
struct Light { var cx, cy, ax, ay: CGFloat; var kx, ky: Int; var px, py: CGFloat; var r: CGFloat; var color: Int; var alpha: CGFloat }
struct Mote { var x, y0, size, alpha: CGFloat; var rise: Int; var sway, phase: CGFloat; var twinkle: Int }

func render(_ pal: Palette, to url: URL) throws {
    var gen = SystemRandomNumberGenerator()
    func rnd(_ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat.random(in: a...b, using: &gen) }
    let lights = (0..<7).map { i in
        Light(cx: rnd(0.1, 0.9) * CGFloat(W), cy: rnd(0.15, 0.85) * CGFloat(H), ax: rnd(80, 260), ay: rnd(50, 160),
              kx: Int.random(in: 1...2), ky: Int.random(in: 1...2), px: rnd(0, tau), py: rnd(0, tau),
              r: rnd(380, 820), color: i % pal.lights.count, alpha: rnd(0.16, 0.34))
    }
    let motes = (0..<70).map { _ in
        Mote(x: rnd(0, CGFloat(W)), y0: rnd(0, CGFloat(H)), size: rnd(3, 16), alpha: rnd(0.10, 0.55),
             rise: Int.random(in: 1...2), sway: rnd(6, 30), phase: rnd(0, tau), twinkle: Int.random(in: 1...4))
    }

    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 10_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    for f in 0..<frames {
        while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        guard let buf = pb else { continue }
        CVPixelBufferLockBaseAddress(buf, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buf), width: W, height: H, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buf), space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let t = CGFloat(f) / CGFloat(frames)            // 0 to 1 over the loop

        // Backdrop
        let b = pal.base
        let bg = CGGradient(colorsSpace: space, colors: [CGColor(red: b[0], green: b[1], blue: b[2], alpha: 1),
                                                          CGColor(red: b[3], green: b[4], blue: b[5], alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: 0), options: [])

        // Drifting light
        ctx.setBlendMode(.screen)
        for l in lights {
            let x = l.cx + l.ax * sin(tau * CGFloat(l.kx) * t + l.px)
            let y = l.cy + l.ay * cos(tau * CGFloat(l.ky) * t + l.py)
            let breathe = 1 + 0.08 * sin(tau * t + l.px)
            let c = pal.lights[l.color]
            let g = CGGradient(colorsSpace: space, colors: [CGColor(red: c[0], green: c[1], blue: c[2], alpha: l.alpha),
                                                             CGColor(red: c[0], green: c[1], blue: c[2], alpha: 0)] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: l.r * breathe, options: [])
        }

        // Light rays from above, swaying slowly. Drawn at an eighth of the size and
        // scaled up, which softens every edge into a beam.
        if pal.rays {
            let c = pal.lights[2]
            let sw = W / 8, sh = H / 8
            let small = CGContext(data: nil, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let origin = CGPoint(x: CGFloat(sw) * 0.62, y: CGFloat(sh) + 14)
            for i in 0..<4 {
                let angle = -0.30 + CGFloat(i) * 0.2 + 0.05 * sin(tau * t + CGFloat(i))
                let alpha = 0.05 + 0.04 * (1 + sin(tau * CGFloat(1 + i % 2) * t + CGFloat(i) * 1.7)) / 2
                let len: CGFloat = 240, spread: CGFloat = 0.05
                let ray = CGMutablePath()
                ray.move(to: origin)
                ray.addLine(to: CGPoint(x: origin.x + len * sin(angle - spread), y: origin.y - len * cos(angle - spread)))
                ray.addLine(to: CGPoint(x: origin.x + len * sin(angle + spread), y: origin.y - len * cos(angle + spread)))
                ray.closeSubpath()
                small.saveGState()
                small.addPath(ray); small.clip()
                let g = CGGradient(colorsSpace: space, colors: [CGColor(red: c[0], green: c[1], blue: c[2], alpha: alpha),
                                                                 CGColor(red: c[0], green: c[1], blue: c[2], alpha: 0)] as CFArray, locations: [0, 1])!
                small.drawRadialGradient(g, startCenter: origin, startRadius: 0, endCenter: origin, endRadius: len, options: [])
                small.restoreGState()
            }
            if let img = small.makeImage() {
                ctx.interpolationQuality = .high
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
            }
        }

        // Rising motes: they climb whole screen heights per loop, so they wrap seamlessly
        let pc = pal.particle
        for m in motes {
            let span = CGFloat(H) + 80
            var y = (m.y0 + CGFloat(m.rise) * span * t).truncatingRemainder(dividingBy: span) - 40
            if y < -40 { y += span }
            let x = m.x + m.sway * sin(tau * t + m.phase)
            let a = m.alpha * (0.55 + 0.45 * sin(tau * CGFloat(m.twinkle) * t + m.phase))
            let g = CGGradient(colorsSpace: space, colors: [CGColor(red: pc[0], green: pc[1], blue: pc[2], alpha: a),
                                                             CGColor(red: pc[0], green: pc[1], blue: pc[2], alpha: 0)] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: m.size * 2.2, options: [])
        }

        // Vignette keeps the edges and the text area calm
        ctx.setBlendMode(.normal)
        let v = CGGradient(colorsSpace: space, colors: [CGColor(red: 0, green: 0, blue: 0, alpha: 0),
                                                         CGColor(red: 0, green: 0, blue: 0, alpha: 0.55)] as CFArray, locations: [0.45, 1])!
        let center = CGPoint(x: W / 2, y: H / 2)
        ctx.drawRadialGradient(v, startCenter: center, startRadius: 0, endCenter: center, endRadius: CGFloat(W) * 0.62, options: [.drawsAfterEndLocation])

        CVPixelBufferUnlockBaseAddress(buf, [])
        adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    if writer.status != .completed { throw writer.error ?? NSError(domain: "motion", code: 1) }
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let wanted = Set(CommandLine.arguments.dropFirst(2))
for p in palettes where wanted.isEmpty || wanted.contains(p.name) {
    let url = out.appendingPathComponent("\(p.name).mov")
    let start = Date()
    try render(p, to: url)
    print("wrote \(url.lastPathComponent) in \(Int(Date().timeIntervalSince(start))) s")
}
