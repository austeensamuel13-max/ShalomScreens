import AppKit
import CoreImage
import SwiftUI

/// Screen masks and edge blending. A screen can show
/// only part of the 1920 by 1080 canvas (two projectors sharing one wide
/// picture), soften its edges where projectors overlap, round its corners,
/// and take the shape of an LED wall from a mask image. All of it becomes one
/// grey mask per screen, used by the display windows and the frame outputs
/// (Blackmagic, NDI) alike.
struct ScreenShape: Codable, Hashable {
    var region: Box? = nil               // the part of the canvas this screen shows; nil is all of it
    var cornerRadius: Double = 0         // in this screen's 1920 by 1080 picture
    var maskPath: String? = nil          // a PNG: white or opaque shows, black or clear hides
    var blendLeft: Double = 0            // edge blend widths, in the screen's picture
    var blendRight: Double = 0
    var blendTop: Double = 0
    var blendBottom: Double = 0
    var gamma: Double = 2.2              // the projectors' gamma, so the overlap adds up to even light

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ScreenShape()
        region = try? c.decode(Box.self, forKey: .region)
        cornerRadius = (try? c.decode(Double.self, forKey: .cornerRadius)) ?? d.cornerRadius
        maskPath = try? c.decode(String.self, forKey: .maskPath)
        blendLeft = (try? c.decode(Double.self, forKey: .blendLeft)) ?? 0
        blendRight = (try? c.decode(Double.self, forKey: .blendRight)) ?? 0
        blendTop = (try? c.decode(Double.self, forKey: .blendTop)) ?? 0
        blendBottom = (try? c.decode(Double.self, forKey: .blendBottom)) ?? 0
        gamma = (try? c.decode(Double.self, forKey: .gamma)) ?? d.gamma
    }

    /// True when it changes nothing, so screens without a shape cost nothing.
    var isPlain: Bool {
        region == nil && cornerRadius <= 0 && maskPath == nil && blendLeft <= 0 && blendRight <= 0 && blendTop <= 0 && blendBottom <= 0
    }
    var needsMask: Bool { cornerRadius > 0 || maskPath != nil || blendLeft > 0 || blendRight > 0 || blendTop > 0 || blendBottom > 0 }
}

enum ScreenShaping {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [ScreenShape: CGImage] = [:]

    /// The mask as a 1920 by 1080 grey image: white shows, black hides.
    static func mask(_ s: ScreenShape) -> CGImage? {
        guard s.needsMask else { return nil }
        lock.lock(); if let m = cache[s] { lock.unlock(); return m }; lock.unlock()
        let W = 1920, H = 1080
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        // Rounded corners (or the full frame).
        let r = min(s.cornerRadius, Double(H) / 2)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: W, height: H), cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fillPath()
        // An LED wall's shape: multiply by the image's brightness times its alpha.
        if let p = s.maskPath, let src = NSImage(contentsOfFile: p)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            ctx.saveGState()
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.draw(src, in: CGRect(x: 0, y: 0, width: W, height: H))
            ctx.restoreGState()
            // Clear parts of the PNG are hidden too: draw black where it is clear.
            if src.alphaInfo != .none && src.alphaInfo != .noneSkipFirst && src.alphaInfo != .noneSkipLast {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: 0, width: W, height: H), mask: invertedAlpha(src, W, H) ?? src)
                ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
                ctx.restoreGState()
            }
        }
        // Edge blends: light falls off linearly across the overlap, so the
        // signal falls off by 1/gamma.
        func ramp(_ rect: CGRect, horizontal: Bool, rising: Bool) {
            let steps = Int(max(rect.width, rect.height))
            guard steps > 0 else { return }
            ctx.saveGState()
            ctx.setBlendMode(.multiply)
            for i in 0..<steps {
                let t = (Double(i) + 0.5) / Double(steps)
                let light = rising ? t : 1 - t
                ctx.setFillColor(gray: pow(light, 1 / max(0.1, s.gamma)), alpha: 1)
                if horizontal { ctx.fill(CGRect(x: rect.minX + CGFloat(i), y: rect.minY, width: 1, height: rect.height)) }
                else { ctx.fill(CGRect(x: rect.minX, y: rect.minY + CGFloat(i), width: rect.width, height: 1)) }
            }
            ctx.restoreGState()
        }
        // Core Graphics is y up: the top edge is at y = H.
        if s.blendLeft > 0 { ramp(CGRect(x: 0, y: 0, width: s.blendLeft, height: Double(H)), horizontal: true, rising: true) }
        if s.blendRight > 0 { ramp(CGRect(x: Double(W) - s.blendRight, y: 0, width: s.blendRight, height: Double(H)), horizontal: true, rising: false) }
        if s.blendBottom > 0 { ramp(CGRect(x: 0, y: 0, width: Double(W), height: s.blendBottom), horizontal: false, rising: true) }
        if s.blendTop > 0 { ramp(CGRect(x: 0, y: Double(H) - s.blendTop, width: Double(W), height: s.blendTop), horizontal: false, rising: false) }
        guard let img = ctx.makeImage() else { return nil }
        lock.lock(); cache[s] = img; lock.unlock()
        return img
    }

    nonisolated(unsafe) private static var alphaCache: [ScreenShape: CGImage] = [:]

    /// The mask as white with alpha (for SwiftUI's .mask, which reads alpha).
    static func alphaMask(_ s: ScreenShape) -> CGImage? {
        lock.lock(); if let m = alphaCache[s] { lock.unlock(); return m }; lock.unlock()
        guard let g = mask(s) else { return nil }
        let W = g.width, H = g.height
        guard let gray = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let out = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        gray.draw(g, in: CGRect(x: 0, y: 0, width: W, height: H))
        guard let gp = gray.data, let op = out.data else { return nil }
        let a = gp.assumingMemoryBound(to: UInt8.self), o = op.assumingMemoryBound(to: UInt8.self)
        for i in 0..<(W * H) { let v = a[i]; o[i * 4] = v; o[i * 4 + 1] = v; o[i * 4 + 2] = v; o[i * 4 + 3] = v }
        guard let img = out.makeImage() else { return nil }
        lock.lock(); alphaCache[s] = img; lock.unlock()
        return img
    }

    /// An image mask that is opaque where the PNG is clear.
    private static func invertedAlpha(_ src: CGImage, _ W: Int, _ H: Int) -> CGImage? {
        guard let a = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let rgba = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        rgba.draw(src, in: CGRect(x: 0, y: 0, width: W, height: H))
        guard let px = rgba.data, let out = a.data else { return nil }
        let p = px.assumingMemoryBound(to: UInt8.self), o = out.assumingMemoryBound(to: UInt8.self)
        // Image masks show where the mask is black, so write alpha straight in: clear (0) shows the black fill.
        for i in 0..<(W * H) { o[i] = p[i * 4 + 3] }
        return a.makeImage()
    }

    // MARK: Frames (Core Image)

    /// The shape applied to a rendered frame of `size`: the region cropped
    /// and scaled to fill, then the mask. Keyed outputs lose alpha where the
    /// mask hides; filled ones go black there.
    static func apply(_ s: ScreenShape, to image: CIImage, size: CGSize, keying: Bool) -> CIImage {
        var img = image
        if let r = s.region, r.w > 0, r.h > 0 {
            let sx = size.width / 1920, sy = size.height / 1080
            // Canvas boxes are y down; Core Image is y up.
            let rect = CGRect(x: r.x * sx, y: size.height - (r.y + r.h) * sy, width: r.w * sx, height: r.h * sy)
            // Even scaling, centred: a part with another shape than the output gets black bars, never a stretch.
            let k = min(size.width / rect.width, size.height / rect.height)
            let dx = (size.width - rect.width * k) / 2, dy = (size.height - rect.height * k) / 2
            img = img.cropped(to: rect)
                .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                .transformed(by: CGAffineTransform(scaleX: k, y: k))
                .transformed(by: CGAffineTransform(translationX: dx, y: dy))
        }
        if let m = mask(s) {
            let mi = CIImage(cgImage: m).transformed(by: CGAffineTransform(scaleX: size.width / 1920, y: size.height / 1080))
            let bg = keying ? CIImage(color: .clear) : CIImage(color: .black)
            let f = CIFilter(name: "CIBlendWithMask")!
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(bg.cropped(to: CGRect(origin: .zero, size: size)), forKey: kCIInputBackgroundImageKey)
            f.setValue(mi, forKey: kCIInputMaskImageKey)
            img = f.outputImage ?? img
        }
        return img.cropped(to: CGRect(origin: .zero, size: size))
    }
}

/// A screen as its display shows it: the region of the canvas it covers,
/// filling the window, and its mask.
struct ShapedScreen: View {
    var screenID: UUID
    var store = Store.shared

    var body: some View {
        let shape = store.show.screens.first { $0.id == screenID }?.shape
        if let s = shape, !s.isPlain {
            GeometryReader { g in
                let r = s.region.flatMap { $0.w > 0 && $0.h > 0 ? $0 : nil } ?? Box(x: 0, y: 0, w: 1920, h: 1080)
                // The output's picture is 16:9 (a 1920 by 1080 frame inside the window), so
                // the part is scaled evenly into that, centred, never stretched.
                let frameScale = min(g.size.width / 1920, g.size.height / 1080)
                let fw: CGFloat = 1920 * frameScale, fh: CGFloat = 1080 * frameScale
                let k: CGFloat = min(fw / CGFloat(r.w), fh / CGFloat(r.h))
                let rx = CGFloat(r.x), ry = CGFloat(r.y), rw = CGFloat(r.w), rh = CGFloat(r.h)
                let ox: CGFloat = (g.size.width - rw * k) / 2 - rx * k, oy: CGFloat = (g.size.height - rh * k) / 2 - ry * k
                ZStack(alignment: .topLeading) {
                    Color.black
                    ScreenComposite(screenID: screenID)
                        .frame(width: 1920 * k, height: 1080 * k)
                        .offset(x: ox, y: oy)
                }
                .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
                .clipped()
                .mask {
                    if let m = ScreenShaping.alphaMask(s) {
                        let frameScale = min(g.size.width / 1920, g.size.height / 1080)
                        Image(decorative: m, scale: 1).resizable()
                            .frame(width: 1920 * frameScale, height: 1080 * frameScale)
                            .frame(width: g.size.width, height: g.size.height)
                    } else {
                        Color.white
                    }
                }
                .background(Color.black)
            }
        } else {
            ScreenComposite(screenID: screenID)
        }
    }
}
