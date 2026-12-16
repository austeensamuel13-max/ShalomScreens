import AVFoundation
import CryptoKit
import Foundation

/// Soft loops, for footage that has no loop built into its edit, which usually needs a 2 second fade between
/// the end and the beginning of the clip. A file with soft loop on (`ShowConfig.softLoops`, right-click it in the media bin) plays, wherever it
/// loops, from a copy whose last 2 s crossfade into its start, so the jump back is invisible. The copy is made once,
/// in the background, and kept in Application Support/CueScreens/Soft Loops (keyed on the file, its size and date, so
/// an edited file is made again). Until it is ready the file plays as it is. The copy has no sound and is 2 s shorter.
final class SoftLoop: @unchecked Sendable {
    static let shared = SoftLoop()
    static let fade: Double = 2

    private let lock = NSLock()
    private var enabled: Set<String> = []          // canonical paths
    private var rendering: Set<String> = []
    private var ready: [String: String] = [:]
    private var waiting: [(String, URL)] = []      // copies to make, one at a time
    private var working = false
    private var canonicalCache: [String: String] = [:]

    /// The file a path really names (symlinks resolved), so a folder reached through a link (to "Computer
    /// Graphics Media") and the media bin's own path are the same clip.
    static func canonical(_ path: String) -> String {
        shared.lock.lock()
        if let c = shared.canonicalCache[path] { shared.lock.unlock(); return c }
        shared.lock.unlock()
        let c = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        shared.lock.lock(); shared.canonicalCache[path] = c; shared.lock.unlock()
        return c
    }

    /// The files with soft loop on; the store calls this when the show loads or changes. Copies not made yet start.
    func setEnabled(_ paths: [String]) {
        let all = Set(paths.map(Self.canonical))
        lock.lock(); enabled = all; lock.unlock()
        for p in all { _ = playablePath(p) }
    }

    func isOn(_ path: String) -> Bool { let c = Self.canonical(path); lock.lock(); defer { lock.unlock() }; return enabled.contains(c) }

    /// Whether the soft-looped copy of a file is made and in use.
    func isReady(_ path: String) -> Bool { let c = Self.canonical(path); lock.lock(); defer { lock.unlock() }; return ready[c] != nil }

    func playableURL(_ path: String) -> URL { URL(fileURLWithPath: playablePath(path)) }

    /// The file a media ref plays: its soft-looped copy only when it loops from its start, untrimmed (an in or out
    /// point means times in the original file).
    func url(for m: MediaRef) -> URL {
        guard m.kind == .video, m.endBehavior == .loop, (m.adjust?.inPoint ?? 0) < 0.01, m.adjust?.outPoint == nil else { return m.url }
        return playableURL(m.path)
    }

    /// The file to play for `path`: its soft-looped copy when soft loop is on and the copy is ready, else the file.
    func playablePath(_ asked: String) -> String {
        let path = Self.canonical(asked)
        lock.lock()
        guard enabled.contains(path) else { lock.unlock(); return asked }
        if let r = ready[path], FileManager.default.fileExists(atPath: r) { lock.unlock(); return r }
        guard let out = Self.cacheURL(for: path) else { lock.unlock(); return asked }
        if FileManager.default.fileExists(atPath: out.path) { ready[path] = out.path; lock.unlock(); return out.path }
        if rendering.contains(path) { lock.unlock(); return asked }
        rendering.insert(path)
        // One copy at a time, so turning soft loop on for a whole folder of 4K footage doesn't load the Mac
        // with every export at once.
        waiting.append((path, out))
        let start = !working
        working = true
        lock.unlock()
        if start { Task.detached(priority: .utility) { await self.work() } }
        return asked
    }

    private func work() async {
        while true {
            lock.lock()
            guard !waiting.isEmpty else { working = false; lock.unlock(); return }
            let (path, out) = waiting.removeFirst()
            lock.unlock()
            await render(path, to: out)
        }
    }

    private func render(_ path: String, to out: URL) async {
        let ok = await Self.makeSoftLoop(src: URL(fileURLWithPath: path), out: out, fade: Self.fade)
        lock.lock(); rendering.remove(path); if ok { ready[path] = out.path }; lock.unlock()
        let name = (path as NSString).lastPathComponent
        await MainActor.run {
            Live.shared.log(ok ? "Soft loop ready: \(name) (used from its next start)" : "Soft loop: couldn't make \(name); it plays as it is")
        }
    }

    static func cacheDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CueScreens/Soft Loops", isDirectory: true)
    }

    static func cacheURL(for path: String) -> URL? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let date = Int((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        let digest = SHA256.hash(data: Data("\(path)|\(size)|\(date)|\(fade)".utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let dir = cacheDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return dir.appendingPathComponent("\(base) (soft loop \(digest)).mp4")
    }

    /// Makes the soft-looped copy: output(t) = source(fade + t); over its last `fade` seconds source(0...fade) fades in
    /// on top, so its last frame leads into its first. Same size and frame rate, no sound, `fade` seconds shorter.
    static func makeSoftLoop(src: URL, out: URL, fade: Double) async -> Bool {
        do {
            let asset = AVURLAsset(url: src)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return false }
            let duration = try await asset.load(.duration)
            guard duration.seconds > fade * 2 + 1 else { return false }
            let natural = try await track.load(.naturalSize)
            let pref = try await track.load(.preferredTransform)
            let fps = try await track.load(.nominalFrameRate)
            let rect = CGRect(origin: .zero, size: natural).applying(pref)
            let size = CGSize(width: abs(rect.width), height: abs(rect.height))
            let transform = pref.concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))

            let F = CMTime(seconds: fade, preferredTimescale: 600)
            let L = CMTimeSubtract(duration, F)
            let blendStart = CMTimeSubtract(L, F)
            let comp = AVMutableComposition()
            guard let a = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                  let b = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return false }
            try a.insertTimeRange(CMTimeRange(start: F, duration: L), of: track, at: .zero)
            try b.insertTimeRange(CMTimeRange(start: .zero, duration: F), of: track, at: blendStart)

            let main = AVMutableVideoCompositionInstruction()
            main.timeRange = CMTimeRange(start: .zero, duration: blendStart)
            let la = AVMutableVideoCompositionLayerInstruction(assetTrack: a)
            la.setTransform(transform, at: .zero)
            main.layerInstructions = [la]
            let blend = AVMutableVideoCompositionInstruction()
            blend.timeRange = CMTimeRange(start: blendStart, duration: F)
            let lb = AVMutableVideoCompositionLayerInstruction(assetTrack: b)
            lb.setTransform(transform, at: blendStart)
            lb.setOpacityRamp(fromStartOpacity: 0, toEndOpacity: 1, timeRange: blend.timeRange)
            let la2 = AVMutableVideoCompositionLayerInstruction(assetTrack: a)
            la2.setTransform(transform, at: blendStart)
            blend.layerInstructions = [lb, la2]

            let vc = AVMutableVideoComposition()
            vc.instructions = [main, blend]
            vc.renderSize = size
            let rate = fps > 0 ? Double(fps) : 29.97
            vc.frameDuration = CMTime(value: 1001, timescale: CMTimeScale(rate * 1001 + 0.5))

            let tmp = out.deletingLastPathComponent().appendingPathComponent(".making-" + out.lastPathComponent)
            try? FileManager.default.removeItem(at: tmp)
            guard let ex = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else { return false }
            ex.videoComposition = vc
            try await ex.export(to: tmp, as: .mp4)
            try? FileManager.default.removeItem(at: out)
            try FileManager.default.moveItem(at: tmp, to: out)
            return true
        } catch {
            return false
        }
    }
}
