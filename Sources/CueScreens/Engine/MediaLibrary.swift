import AVFoundation
import AppKit
import CryptoKit
import Foundation
import ImageIO
import Observation

/// A folder on this Mac that the media and audio browser shows in place (a shared
/// Computer Graphics Media folder, for example). Its files are read from disk each time it's opened,
/// so new files appear without importing anything; a file joins the media bin only when it's put in
/// a collection or edited.
struct MediaFolder: Codable, Hashable, Identifiable {
    var id = UUID()
    var path: String
    var name: String

    init(id: UUID = UUID(), path: String, name: String? = nil) {
        self.id = id; self.path = path; self.name = name ?? (path as NSString).lastPathComponent
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        path = (try? c.decode(String.self, forKey: .path)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? (path as NSString).lastPathComponent
    }
}

/// Reading folders, and the pictures and lengths the browser shows, off the main thread.
@MainActor
@Observable
final class MediaLibrary {
    static let shared = MediaLibrary()

    struct Listing: Equatable {
        var folders: [String] = []       // subfolder paths, by name
        var files: [MediaRef] = []       // images, videos and sounds, by name
    }

    private(set) var listings: [String: Listing] = [:]
    private(set) var thumbs: [String: NSImage] = [:]
    private(set) var stills: [String: NSImage] = [:]
    private(set) var durations: [String: Double] = [:]
    @ObservationIgnored private var pending = Set<String>()
    @ObservationIgnored private let work = DispatchQueue(label: "cuescreens.media.library", qos: .userInitiated, attributes: .concurrent)

    private init() {}

    /// A file in a folder as media, with an id made from its path, so the same file is the same item
    /// every time (thumbnails, the live outline, collections) without being in the bin. A file
    /// already in the bin is that item, adjustments and all.
    static func ref(_ path: String) -> MediaRef? {
        if let m = Store.shared.show.media.first(where: { $0.path == path }) { return m }
        guard var m = MediaRef.from(url: URL(fileURLWithPath: path)) else { return nil }
        m.id = stableID(path)
        return m
    }

    nonisolated static func stableID(_ s: String) -> UUID {
        var b = Array(Insecure.MD5.hash(data: Data(s.utf8)))
        b[6] = (b[6] & 0x0F) | 0x30; b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// What's in a folder (read again when asked; the last reading shows meanwhile).
    func listing(_ path: String) -> Listing {
        if listings[path] == nil { refresh(path) }
        return listings[path] ?? Listing()
    }

    func refresh(_ path: String) {
        work.async {
            let fm = FileManager.default
            let url = URL(fileURLWithPath: path)
            let items = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey], options: [.skipsHiddenFiles])) ?? []
            var dirs: [String] = [], files: [String] = []
            for u in items {
                let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir { if u.pathExtension != "app" && u.pathExtension != "bundle" { dirs.append(u.path) } }
                else if MediaRef.from(url: u) != nil { files.append(u.path) }
            }
            let byName: (String, String) -> Bool = { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
            dirs.sort(by: byName); files.sort(by: byName)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let l = Listing(folders: dirs, files: files.compactMap { MediaLibrary.ref($0) })
                    if MediaLibrary.shared.listings[path] != l { MediaLibrary.shared.listings[path] = l }
                }
            }
        }
    }

    /// The thumbnail for a file, made in the background the first time it's asked for.
    func thumb(_ m: MediaRef) -> NSImage? {
        if let t = thumbs[m.path] { return t }
        guard m.kind == .image || m.kind == .video, !pending.contains("t" + m.path) else { return nil }
        pending.insert("t" + m.path)
        let path = m.path, kind = m.kind
        work.async {
            var cg: CGImage?
            let url = URL(fileURLWithPath: path)
            if kind == .image {
                if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                    cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: 480,
                                                                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
                }
            } else {
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 480, height: 270)
                cg = try? gen.copyCGImage(at: CMTime(seconds: 1, preferredTimescale: 600), actualTime: nil)
            }
            let img = cg.map { NSImage(cgImage: $0, size: .zero) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if let img { MediaLibrary.shared.thumbs[path] = img } }
            }
        }
        return nil
    }

    /// A larger still of a picture or a video's frame, for the stage display's slide previews.
    func still(_ m: MediaRef) -> NSImage? {
        let key = "s" + m.path
        if let t = stills[m.path] { return t }
        guard m.kind == .image || m.kind == .video, !pending.contains(key) else { return nil }
        pending.insert(key)
        let path = m.path, kind = m.kind
        work.async {
            var cg: CGImage?
            let url = URL(fileURLWithPath: path)
            if kind == .image {
                if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                    cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: 1600,
                                                                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
                }
            } else {
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 1600, height: 900)
                cg = try? gen.copyCGImage(at: CMTime(seconds: 1, preferredTimescale: 600), actualTime: nil)
            }
            let img = cg.map { NSImage(cgImage: $0, size: .zero) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if let img { MediaLibrary.shared.stills[path] = img } }
            }
        }
        return nil
    }

    /// A video's or sound's length in seconds, read in the background the first time it's asked for.
    func duration(_ m: MediaRef) -> Double? {
        if let d = durations[m.path] { return d }
        guard m.kind == .video || m.kind == .audio, !pending.contains("d" + m.path) else { return nil }
        pending.insert("d" + m.path)
        let path = m.path
        Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            if let d = try? await asset.load(.duration), d.isNumeric {
                let s = d.seconds
                await MainActor.run { MediaLibrary.shared.durations[path] = s }
            }
        }
        return nil
    }

    static func time(_ s: Double) -> String {
        let t = max(0, Int(s.rounded()))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}
