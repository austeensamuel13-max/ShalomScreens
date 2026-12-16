import AppKit
import ImageIO
import PDFKit

/// Pictures as slides: images dropped together, a folder of them, a
/// zip of them (Canva's download of a multi page design) or a PDF become one
/// presentation, one slide per picture in name order (so 10 follows 9). Each
/// picture is copied into the library's Media folder, in a folder of its own,
/// so the deck no longer depends on Downloads; a PDF's pages are drawn to PNGs
/// there. The pictures sit on the slide layer, fitted to the canvas.
enum ImageImport {
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "tif", "tiff", "gif", "bmp", "webp"]

    static func isImage(_ url: URL) -> Bool { imageExtensions.contains(url.pathExtension.lowercased()) }

    static func ordered(_ urls: [URL]) -> [URL] {
        urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Every picture in a folder and its subfolders, leaving out a zip's __MACOSX copies.
    static func images(in folder: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [URL] = []
        for case let u as URL in e where isImage(u) && !u.path.contains("/__MACOSX/") { out.append(u) }
        return ordered(out)
    }

    /// True when a folder holds ProPresenter files, so it is a library, not a deck of pictures.
    static func hasPresentations(_ folder: URL) -> Bool {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return false }
        for case let u as URL in e where ["pro", "pro6"].contains(u.pathExtension.lowercased()) { return true }
        return false
    }

    /// A name for pictures dropped on their own: what their names share
    /// ("Easter 1.png", "Easter 2.png" make "Easter"), or "Pictures".
    static func name(for urls: [URL]) -> String {
        let stems = urls.map { $0.deletingPathExtension().lastPathComponent }
        guard var common = stems.first else { return "Pictures" }
        for s in stems.dropFirst() { common = String(common.commonPrefix(with: s)) }
        if urls.count == 1 { return common }
        let trimmed = common.trimmingCharacters(in: CharacterSet.decimalDigits.union(.whitespaces).union(CharacterSet(charactersIn: "-_.(")))
        return trimmed.isEmpty ? "Pictures" : trimmed
    }

    /// A folder in `media` named for the deck, numbered when the name is taken.
    static func folder(_ name: String, in media: URL) throws -> URL {
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var dir = media.appendingPathComponent(clean.isEmpty ? "Pictures" : clean)
        var n = 2
        while FileManager.default.fileExists(atPath: dir.path) {
            dir = media.appendingPathComponent("\(clean) \(n)"); n += 1
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Copies the pictures into the library and makes the deck.
    static func presentation(named name: String, images: [URL], media: URL) throws -> Presentation {
        guard !images.isEmpty else { throw ImportError.unreadable(name) }
        let dir = try folder(name, in: media)
        var copies: [URL] = []
        for src in images {
            var dest = dir.appendingPathComponent(src.lastPathComponent)
            var n = 2
            while FileManager.default.fileExists(atPath: dest.path) {
                dest = dir.appendingPathComponent("\(src.deletingPathExtension().lastPathComponent) \(n).\(src.pathExtension)"); n += 1
            }
            try FileManager.default.copyItem(at: src, to: dest)
            copies.append(dest)
        }
        return deck(name, copies)
    }

    /// Each page of a PDF drawn to a PNG in the library, then the deck.
    static func pdf(_ url: URL, media: URL) throws -> Presentation {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { throw ImportError.unreadable(url.lastPathComponent) }
        let name = url.deletingPathExtension().lastPathComponent
        let dir = try folder(name, in: media)
        var pages: [URL] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i), let png = render(page) else { continue }
            let dest = dir.appendingPathComponent(String(format: "Page %03d.png", i + 1))
            try png.write(to: dest)
            pages.append(dest)
        }
        guard !pages.isEmpty else { throw ImportError.unreadable(url.lastPathComponent) }
        return deck(name, pages)
    }

    /// A page fitted inside twice the canvas, so 4K outputs stay sharp.
    static func render(_ page: PDFPage) -> Data? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(canvasSize.width * 2 / bounds.width, canvasSize.height * 2 / bounds.height)
        let w = Int((bounds.width * scale).rounded()), h = Int((bounds.height * scale).rounded())
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
        page.draw(with: .mediaBox, to: ctx)
        guard let img = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
    }

    /// One slide per picture, each fitted to the canvas and centred.
    static func deck(_ name: String, _ pictures: [URL]) -> Presentation {
        var group = SlideGroup(name: "Slides", color: SlideGroup.defaultColor(for: "Slides"))
        for u in pictures {
            var aspect = canvasSize.width / canvasSize.height
            if let size = pixelSize(u), size.height > 0 { aspect = size.width / size.height }
            var w = canvasSize.width, h = w / aspect
            if h > canvasSize.height { h = canvasSize.height; w = h * aspect }
            let box = Box(x: (canvasSize.width - w) / 2, y: (canvasSize.height - h) / 2, w: w, h: h)
            var el = SlideElement(kind: .media, box: box, media: MediaRef(path: u.path, kind: .image, loop: false))
            el.name = u.deletingPathExtension().lastPathComponent
            var slide = Slide(elements: [el])
            slide.label = u.deletingPathExtension().lastPathComponent
            group.slides.append(slide)
        }
        var p = Presentation(name: name, kind: .other, groups: [group])
        p.themeID = nil
        return p
    }

    static func pixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double else { return nil }
        // Orientations 5 to 8 are turned a quarter: width and height swap.
        if let o = props[kCGImagePropertyOrientation] as? Int, o >= 5 { return CGSize(width: h, height: w) }
        return CGSize(width: w, height: h)
    }

    /// Unzips into a fresh temporary folder, which the caller removes.
    static func unzip(_ url: URL) throws -> URL {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cuescreens-zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", url.path, tmp.path]
        p.standardOutput = Pipe(); p.standardError = Pipe()
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw ImportError.unreadable(url.lastPathComponent)
        }
        return tmp
    }
}
