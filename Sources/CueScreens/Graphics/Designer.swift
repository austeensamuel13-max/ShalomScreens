import AppKit
import AVFoundation
import CoreText

/// Graphics drawn on this Mac, no image service needed: seamless motion loops for songs, and still graphics for the
/// message, the stream and announcements. Everything is 1920 by 1080 and
/// lands in the library's Media folder.
enum Designer {
    static let W: CGFloat = 1920, H: CGFloat = 1080
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // MARK: Palettes

    /// Colors for a loop or a set of graphics: the backdrop's top and bottom,
    /// three lights (the third also the rays and the soft accent), the motes,
    /// and the accent used for rules, eyebrows and lower third edges.
    struct Palette {
        var name: String
        var top: Int, bottom: Int
        var lights: [Int]
        var particle: Int
        var rays: Bool
        var accent: Int
        var text: Int = 0xFFFFFF
    }

    static let palettes: [Palette] = [
        Palette(name: "Golden Hour", top: 0x1A0F08, bottom: 0x050302, lights: [0xF2A541, 0xE8743B, 0xFFD58A], particle: 0xFFE2A8, rays: false, accent: 0xF2A541),
        Palette(name: "Holy Light", top: 0x0B1030, bottom: 0x03040C, lights: [0x5C6BFF, 0x9A7BFF, 0xCFE3FF], particle: 0xE6EEFF, rays: true, accent: 0xCFE3FF),
        Palette(name: "Sunrise", top: 0x220E14, bottom: 0x070305, lights: [0xF07A6A, 0xF6B26B, 0xFFD7B5], particle: 0xFFE9D6, rays: false, accent: 0xF6B26B),
        Palette(name: "Solid Ground", top: 0x08181A, bottom: 0x020607, lights: [0x2E8C86, 0x8FB8A8, 0xD9C9A3], particle: 0xE8F2EC, rays: true, accent: 0x8FB8A8),
        Palette(name: "Deep Water", top: 0x041726, bottom: 0x010509, lights: [0x1F7FB8, 0x3BB3C9, 0xA8DDF0], particle: 0xD8F2FF, rays: false, accent: 0x3BB3C9),
        Palette(name: "Embers", top: 0x1C0A06, bottom: 0x060201, lights: [0xC2412D, 0xE88A3A, 0xF5C16C], particle: 0xFFC98A, rays: false, accent: 0xE88A3A),
        Palette(name: "Mary and Martha", top: 0x1E1610, bottom: 0x080604, lights: [0xC98B4E, 0x8C5A3C, 0xE9CFA4], particle: 0xF4E3C6, rays: true, accent: 0xC98B4E, text: 0xF4E3C6),
    ]

    static func palette(_ name: String?) -> Palette? {
        guard let name else { return nil }
        return palettes.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// A palette from three colors: backdrop, accent, light ("#1E1610").
    static func palette(name: String, base: Int, accent: Int, light: Int) -> Palette {
        Palette(name: name, top: base, bottom: darken(base, 0.3), lights: [accent, mix(accent, base, 0.45), light],
                particle: light, rays: true, accent: accent, text: light)
    }

    static func hex(_ s: String?) -> Int? {
        guard var t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        if t.hasPrefix("#") { t.removeFirst() }
        return t.count == 6 ? Int(t, radix: 16) : nil
    }

    private static func rgb(_ h: Int) -> (CGFloat, CGFloat, CGFloat) {
        (CGFloat((h >> 16) & 255) / 255, CGFloat((h >> 8) & 255) / 255, CGFloat(h & 255) / 255)
    }
    private static func pack(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> Int {
        (Int(r * 255) << 16) | (Int(g * 255) << 8) | Int(b * 255)
    }
    private static func darken(_ h: Int, _ f: CGFloat) -> Int { let c = rgb(h); return pack(c.0 * f, c.1 * f, c.2 * f) }
    private static func mix(_ a: Int, _ b: Int, _ t: CGFloat) -> Int {
        let x = rgb(a), y = rgb(b)
        return pack(x.0 + (y.0 - x.0) * t, x.1 + (y.1 - x.1) * t, x.2 + (y.2 - x.2) * t)
    }
    static func color(_ h: Int, _ a: CGFloat = 1) -> CGColor { let c = rgb(h); return CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: a) }

    // MARK: Where files go

    static var motionDir: URL { Store.shared.mediaDir.appendingPathComponent("Motion") }
    static var graphicsDir: URL { Store.shared.mediaDir.appendingPathComponent("Graphics") }

    static func safeName(_ s: String) -> String {
        s.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: Drawing helpers

    private static func canvas(_ draw: (CGContext) -> Void) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(NSGraphicsContext.current!.cgContext)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private static func save(_ rep: NSBitmapImageRep, _ name: String) throws -> URL {
        try FileManager.default.createDirectory(at: graphicsDir, withIntermediateDirectories: true)
        let url = graphicsDir.appendingPathComponent(safeName(name) + ".png")
        guard let data = rep.representation(using: .png, properties: [:]) else { throw DesignError("Couldn't make the image.") }
        try data.write(to: url)
        return url
    }

    struct DesignError: LocalizedError { var message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }

    /// The first face found, so a Mac without Figtree still draws cleanly.
    private static func font(_ names: [String], _ size: CGFloat) -> NSFont {
        for n in names { if let f = NSFont(name: n, size: size) { return f } }
        return NSFont.systemFont(ofSize: size, weight: .bold)
    }
    static func black(_ s: CGFloat) -> NSFont { font(["Figtree-Black", "Figtree-ExtraBold", "HelveticaNeue-Bold"], s) }
    static func bold(_ s: CGFloat) -> NSFont { font(["Figtree-Bold", "HelveticaNeue-Bold"], s) }
    static func semibold(_ s: CGFloat) -> NSFont { font(["Figtree-SemiBold", "HelveticaNeue-Medium"], s) }
    static func regular(_ s: CGFloat) -> NSFont { font(["Figtree-Regular", "HelveticaNeue"], s) }
    static func serif(_ s: CGFloat) -> NSFont { font(["Didot", "Georgia"], s) }

    /// Width of a line of text.
    private static func width(_ s: String, _ f: NSFont, tracking: CGFloat) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: f, .kern: tracking]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// One line, centered on x (or from it when `left`), baseline at y (y up).
    /// Shrinks to `maxWidth` rather than running off the canvas.
    private static func text(_ ctx: CGContext, _ s: String, _ f: NSFont, tracking: CGFloat = 0, _ c: CGColor,
                             x: CGFloat, y: CGFloat, left: Bool = false, maxWidth: CGFloat = 1700) {
        var f = f
        let w = width(s, f, tracking: tracking)
        if w > maxWidth { f = NSFont(descriptor: f.fontDescriptor, size: f.pointSize * maxWidth / w) ?? f }
        let attr = NSAttributedString(string: s, attributes: [.font: f, .kern: tracking, .foregroundColor: NSColor(cgColor: c)!])
        let line = CTLineCreateWithAttributedString(attr)
        let lw = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        ctx.textPosition = CGPoint(x: left ? x : x - lw / 2, y: y)
        CTLineDraw(line, ctx)
    }

    /// Words broken into lines no wider than `maxWidth`.
    private static func wrap(_ s: String, _ f: NSFont, tracking: CGFloat, maxWidth: CGFloat) -> [String] {
        var lines: [String] = []
        var cur = ""
        for word in s.split(separator: " ").map(String.init) {
            let next = cur.isEmpty ? word : cur + " " + word
            if width(next, f, tracking: tracking) > maxWidth, !cur.isEmpty { lines.append(cur); cur = word } else { cur = next }
        }
        if !cur.isEmpty { lines.append(cur) }
        return lines
    }

    private static func glow(_ ctx: CGContext, _ h: Int, alpha: CGFloat, at p: CGPoint, radius: CGFloat) {
        let g = CGGradient(colorsSpace: space, colors: [color(h, alpha), color(h, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: radius, options: [])
    }

    private static func vignette(_ ctx: CGContext, _ strength: CGFloat) {
        let v = CGGradient(colorsSpace: space, colors: [color(0, 0), color(0, strength)] as CFArray, locations: [0.4, 1])!
        let c = CGPoint(x: W / 2, y: H / 2)
        ctx.drawRadialGradient(v, startCenter: c, startRadius: 0, endCenter: c, endRadius: W * 0.62, options: [.drawsAfterEndLocation])
    }

    /// A calm still in the palette's colors: what a message sits on,
    /// and what cards are drawn over when there is no loop to take a frame from.
    private static func stillBackdrop(_ ctx: CGContext, _ p: Palette) {
        let bg = CGGradient(colorsSpace: space, colors: [color(p.top), color(p.bottom)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: 0), options: [])
        ctx.setBlendMode(.screen)
        glow(ctx, p.lights[0], alpha: 0.30, at: CGPoint(x: W * 0.78, y: H * 0.95), radius: 900)
        glow(ctx, p.lights[1], alpha: 0.22, at: CGPoint(x: W * 0.12, y: H * 0.10), radius: 800)
        glow(ctx, p.lights[2], alpha: 0.06, at: CGPoint(x: W * 0.5, y: H * 0.55), radius: 700)
        ctx.setBlendMode(.normal)
    }

    /// A frame of the palette's loop when one has been made, else the still.
    private static func backdrop(_ ctx: CGContext, _ p: Palette, at seconds: Double = 8, dim: CGFloat = 0.32) {
        let loop = motionDir.appendingPathComponent(safeName(p.name) + ".mov")
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: loop))
        gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
        if FileManager.default.fileExists(atPath: loop.path),
           let frame = try? gen.copyCGImage(at: CMTime(seconds: seconds, preferredTimescale: 600), actualTime: nil) {
            ctx.draw(frame, in: CGRect(x: 0, y: 0, width: W, height: H))
            ctx.setFillColor(color(0, dim)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        } else {
            stillBackdrop(ctx, p)
        }
        vignette(ctx, 0.35)
    }

    // MARK: Still graphics

    /// The message's still background: the series' colors, no motion,
    /// calm in the middle where the words go, the series name small and low.
    static func background(series: String, name: String? = nil, palette p: Palette) throws -> URL {
        try save(canvas { ctx in
            stillBackdrop(ctx, p)
            ctx.setFillColor(color(p.accent, 0.55)); ctx.fill(CGRect(x: 120, y: 96, width: 120, height: 3))
            text(ctx, series.uppercased(), semibold(18), tracking: 6, color(p.text, 0.45), x: 262, y: 90, left: true)
            vignette(ctx, 0.45)
        }, name ?? "\(series) - Background")
    }

    /// A series title card: eyebrow, title, a rule, subtitle, reference.
    /// `title` is the big line (a sermon's title, test report); the series then reads as the subtitle
    /// unless one is given. Without a title the series is the big line, as before.
    static func title(series: String, title heading: String? = nil, name: String? = nil, eyebrow: String?, subtitle: String?,
                      reference: String?, palette p: Palette) throws -> URL {
        let big = (heading?.isEmpty == false ? heading : nil) ?? series
        var subtitle = subtitle
        if subtitle?.isEmpty != false, big.caseInsensitiveCompare(series) != .orderedSame { subtitle = series }
        if subtitle?.caseInsensitiveCompare(big) == .orderedSame { subtitle = nil }
        return try save(canvas { ctx in
            backdrop(ctx, p, at: 6, dim: 0.35)
            let cx = W / 2
            if let e = eyebrow, !e.isEmpty { text(ctx, e.uppercased(), semibold(26), tracking: 9, color(p.accent), x: cx, y: 690) }
            text(ctx, big, serif(170), tracking: 2, color(p.text), x: cx, y: 480, maxWidth: 1600)
            ctx.setFillColor(color(p.accent, 0.9)); ctx.fill(CGRect(x: cx - 90, y: 430, width: 180, height: 3))
            if let s = subtitle, !s.isEmpty { text(ctx, s.uppercased(), semibold(34), tracking: 10, color(p.text, 0.92), x: cx, y: 360) }
            if let r = reference, !r.isEmpty { text(ctx, r.uppercased(), semibold(24), tracking: 6, color(p.text, 0.6), x: cx, y: 300) }
        }, name ?? "\(big) - Title")
    }

    /// A transparent lower third bar for the stream: fades out to the
    /// right, an accent edge, an optional label.
    static func lowerThird(name: String, label: String?, palette p: Palette) throws -> URL {
        try save(canvas { ctx in
            ctx.clear(CGRect(x: 0, y: 0, width: W, height: H))
            let bar = CGRect(x: 120, y: 70, width: 1680, height: 180)
            let base = p.top
            let g = CGGradient(colorsSpace: space, colors: [color(base, 0.88), color(base, 0.82), color(base, 0)] as CFArray, locations: [0, 0.7, 1])!
            ctx.saveGState(); ctx.clip(to: bar)
            ctx.drawLinearGradient(g, start: CGPoint(x: bar.minX, y: 0), end: CGPoint(x: bar.maxX, y: 0), options: [])
            ctx.restoreGState()
            ctx.setFillColor(color(p.accent)); ctx.fill(CGRect(x: bar.minX, y: bar.minY, width: 8, height: bar.height))
            if let l = label, !l.isEmpty { text(ctx, l.uppercased(), bold(20), tracking: 6, color(p.accent), x: bar.minX + 40, y: bar.maxY - 40, left: true) }
        }, name)
    }

    /// An announcement card: eyebrow, big title, accent rule, one or
    /// two lines of details, left aligned over a frame of the palette's loop.
    static func card(name: String, eyebrow: String?, title: String, lines: [String], palette p: Palette) throws -> URL {
        try save(canvas { ctx in
            backdrop(ctx, p)
            let x: CGFloat = 160
            if let e = eyebrow, !e.isEmpty { text(ctx, e.uppercased(), bold(28), tracking: 9, color(p.accent), x: x, y: 700, left: true) }
            text(ctx, title, black(150), tracking: -1, color(p.text), x: x - 6, y: 540, left: true, maxWidth: W - 2 * x)
            ctx.setFillColor(color(p.accent)); ctx.fill(CGRect(x: x, y: 490, width: 140, height: 5))
            var y: CGFloat = 400
            for (i, l) in lines.prefix(3).enumerated() {
                text(ctx, l, i == 0 ? semibold(52) : regular(40), color(p.text, i == 0 ? 0.95 : 0.75), x: x, y: y, left: true, maxWidth: W - 2 * x)
                y -= i == 0 ? 74 : 60
            }
        }, name)
    }

    /// A verse card (the offering): the verse centered and broken into lines,
    /// the reference under an accent rule.
    static func verse(name: String, eyebrow: String?, verse: String, reference: String, palette p: Palette) throws -> URL {
        try save(canvas { ctx in
            backdrop(ctx, p, at: 14, dim: 0.36)
            let cx = W / 2
            var size: CGFloat = 104
            var lines = wrap(verse, black(size), tracking: -1, maxWidth: 1500)
            while lines.count > 4, size > 60 { size -= 8; lines = wrap(verse, black(size), tracking: -1, maxWidth: 1500) }
            // Even lines: narrow the measure while the line count holds, so no word sits alone.
            var measure: CGFloat = 1460
            while measure > 700 {
                let t = wrap(verse, black(size), tracking: -1, maxWidth: measure)
                if t.count > lines.count { break }
                lines = t; measure -= 40
            }
            let lead = size * 1.15
            let top = 540 + CGFloat(lines.count - 2) * lead / 2
            if let e = eyebrow, !e.isEmpty { text(ctx, e.uppercased(), bold(30), tracking: 12, color(p.accent), x: cx, y: top + 150) }
            for (i, l) in lines.enumerated() { text(ctx, l, black(size), tracking: -1, color(p.text), x: cx, y: top - CGFloat(i) * lead) }
            let below = top - CGFloat(lines.count - 1) * lead
            ctx.setFillColor(color(p.accent)); ctx.fill(CGRect(x: cx - 70, y: below - 60, width: 140, height: 4))
            text(ctx, reference.uppercased(), semibold(28), tracking: 7, color(p.text, 0.75), x: cx, y: below - 120)
        }, name)
    }

    // MARK: Motion loops

    /// A seamless 20 s 1080p loop: drifting light, rising motes, soft
    /// rays, a vignette. Every motion is periodic over the clip. Runs off the
    /// main thread; about a minute on an M-series Mac.
    static func motion(_ pal: Palette) async throws -> URL {
        try FileManager.default.createDirectory(at: motionDir, withIntermediateDirectories: true)
        let url = motionDir.appendingPathComponent(safeName(pal.name) + ".mov")
        try await Task.detached(priority: .userInitiated) { try renderMotion(pal, to: url) }.value
        return url
    }

    private struct Light { var cx, cy, ax, ay: CGFloat; var kx, ky: Int; var px, py: CGFloat; var r: CGFloat; var color: Int; var alpha: CGFloat }
    private struct Mote { var x, y0, size, alpha: CGFloat; var rise: Int; var sway, phase: CGFloat; var twinkle: Int }

    nonisolated private static func renderMotion(_ pal: Palette, to url: URL) throws {
        let W = 1920, H = 1080, fps = 30, frames = fps * 20
        let tau = CGFloat.pi * 2
        func rnd(_ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat.random(in: a...b) }
        func c3(_ h: Int) -> [CGFloat] { [CGFloat((h >> 16) & 255) / 255, CGFloat((h >> 8) & 255) / 255, CGFloat(h & 255) / 255] }
        let lights = (0..<7).map { i in
            Light(cx: rnd(0.1, 0.9) * CGFloat(W), cy: rnd(0.15, 0.85) * CGFloat(H), ax: rnd(80, 260), ay: rnd(50, 160),
                  kx: Int.random(in: 1...2), ky: Int.random(in: 1...2), px: rnd(0, tau), py: rnd(0, tau),
                  r: rnd(380, 820), color: i % pal.lights.count, alpha: rnd(0.16, 0.34))
        }
        let motes = (0..<70).map { _ in
            Mote(x: rnd(0, CGFloat(W)), y0: rnd(0, CGFloat(H)), size: rnd(3, 16), alpha: rnd(0.10, 0.55),
                 rise: Int.random(in: 1...2), sway: rnd(6, 30), phase: rnd(0, tau), twinkle: Int.random(in: 1...4))
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func cg(_ c: [CGFloat], _ a: CGFloat) -> CGColor { CGColor(colorSpace: space, components: [c[0], c[1], c[2], a])! }

        try? FileManager.default.removeItem(at: url)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mov)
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
        let top = c3(pal.top), bottom = c3(pal.bottom), pc = c3(pal.particle)

        for f in 0..<frames {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
            var pb: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool else { throw DesignError("The video writer didn't start.") }
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let buf = pb else { continue }
            CVPixelBufferLockBaseAddress(buf, [])
            let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buf), width: W, height: H, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(buf), space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            let t = CGFloat(f) / CGFloat(frames)
            let bg = CGGradient(colorsSpace: space, colors: [cg(top, 1), cg(bottom, 1)] as CFArray, locations: [0, 1])!
            ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: 0), options: [])

            ctx.setBlendMode(.screen)
            for l in lights {
                let x = l.cx + l.ax * sin(tau * CGFloat(l.kx) * t + l.px)
                let y = l.cy + l.ay * cos(tau * CGFloat(l.ky) * t + l.py)
                let breathe = 1 + 0.08 * sin(tau * t + l.px)
                let c = c3(pal.lights[l.color])
                let g = CGGradient(colorsSpace: space, colors: [cg(c, l.alpha), cg(c, 0)] as CFArray, locations: [0, 1])!
                ctx.drawRadialGradient(g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: l.r * breathe, options: [])
            }

            // Rays drawn at an eighth of the size and scaled up, so every edge is soft.
            if pal.rays {
                let c = c3(pal.lights[2])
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
                    let g = CGGradient(colorsSpace: space, colors: [cg(c, alpha), cg(c, 0)] as CFArray, locations: [0, 1])!
                    small.drawRadialGradient(g, startCenter: origin, startRadius: 0, endCenter: origin, endRadius: len, options: [])
                    small.restoreGState()
                }
                if let img = small.makeImage() {
                    ctx.interpolationQuality = .high
                    ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
                }
            }

            for m in motes {
                let span = CGFloat(H) + 80
                var y = (m.y0 + CGFloat(m.rise) * span * t).truncatingRemainder(dividingBy: span) - 40
                if y < -40 { y += span }
                let x = m.x + m.sway * sin(tau * t + m.phase)
                let a = m.alpha * (0.55 + 0.45 * sin(tau * CGFloat(m.twinkle) * t + m.phase))
                let g = CGGradient(colorsSpace: space, colors: [cg(pc, a), cg(pc, 0)] as CFArray, locations: [0, 1])!
                ctx.drawRadialGradient(g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: m.size * 2.2, options: [])
            }

            ctx.setBlendMode(.normal)
            let v = CGGradient(colorsSpace: space, colors: [cg([0, 0, 0], 0), cg([0, 0, 0], 0.55)] as CFArray, locations: [0.45, 1])!
            let center = CGPoint(x: W / 2, y: H / 2)
            ctx.drawRadialGradient(v, startCenter: center, startRadius: 0, endCenter: center, endRadius: CGFloat(W) * 0.62, options: [.drawsAfterEndLocation])

            CVPixelBufferUnlockBaseAddress(buf, [])
            adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? DesignError("The loop didn't finish.") }
        try FileManager.default.moveItem(at: tmp, to: url)
    }
}
