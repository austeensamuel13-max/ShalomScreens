import Foundation
import AVFoundation
import Accelerate

/// How loud the band plays, once a second in the song's track time, measured from the same audio a song is timed
/// from. CueLights reads it with the slides (`loudness` in /api/presentation) to light each section
/// for its energy, so a church on MultiTracks Playback, with no CueTracks, still gets lighting that follows the
/// music. Kept by part ("drums#0", "bass#1"), named as CueTracks names its tracks, so CueLights can tell when the
/// drums are in and how full the band is; an original recording is one part, "mix#0".
enum SongLoudness {
    private static let audioTypes = ["wav", "aif", "aiff", "mp3", "m4a", "caf", "flac"]
    /// What part a stem plays, from its file name, in CueTracks' words.
    static func role(_ url: URL) -> String {
        // Whole words, or the start of a longer one ("drums", "keyboard"); two-letter ones only whole ("EG", "AG").
        let words = url.deletingPathExtension().lastPathComponent.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        let n = words.joined(separator: " ")
        func has(_ list: [String]) -> Bool { words.contains { w in list.contains { w == $0 || ($0.count > 2 && w.hasPrefix($0)) } } }
        if has(["perc", "shaker", "tamb", "conga", "loop"]) { return "percussion" }
        if has(["drum", "kick", "snare", "tom", "overhead", "kit", "cymbal", "hat"]) { return "drums" }
        if has(["bass", "sub"]) { return "bass" }
        if has(["acoustic", "ag"]) && !n.contains("pad") { return "acoustic" }
        if has(["electric", "eg", "gtr", "guitar"]) { return "electric" }
        if has(["pad", "ambient", "swell"]) { return "pads" }
        if has(["key", "piano", "rhodes", "organ", "synth", "wurli"]) { return "keys" }
        if has(["string", "violin", "cello", "orch", "brass", "horn"]) { return "strings" }
        if has(["vox", "vocal", "bgv", "choir", "alto", "tenor", "soprano", "harmon", "lead", "sing"]) { return "vocals" }
        if has(["mix", "master", "full", "stereo", "track"]) { return "mix" }
        return "other"
    }

    /// Mean power of each second, by part, in track time. Stem folders give every stem but click, cues and the guide
    /// (a full mix beside the stems is left out: it would count the band twice). A recording chosen on its own counts
    /// only when there are no stems, moved by `offset` (track time = its time + offset) when it was lined up.
    static func measure(_ picked: [URL], offset: Double?) -> [String: [Float]]? {
        var stems: [URL] = [], recordings: [URL] = []
        for u in picked {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let files = ((try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? [])
                    .filter { audioTypes.contains($0.pathExtension.lowercased()) && LyricTiming.kind($0) != .skip }
                let parts = files.filter { role($0) != "mix" }       // a stem with an unusual name (DULCIMER) still counts
                stems += parts.isEmpty ? files : parts
            } else if audioTypes.contains(u.pathExtension.lowercased()), LyricTiming.kind(u) != .skip {
                // A file on its own is the recording, unless its name says what part it is ("Bass.wav").
                if ["other", "mix"].contains(role(u)) { recordings.append(u) } else { stems.append(u) }
            }
        }
        let files: [(URL, String, Double)] = stems.isEmpty
            ? recordings.prefix(1).map { ($0, "mix", offset ?? 0) }
            : stems.map { ($0, role($0), 0) }
        guard !files.isEmpty else { return nil }
        var out: [String: [Float]] = [:]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: files.count) { k in
            let (url, role, shift) = files[k]
            guard var a = perSecond(url) else { return }
            let s = Int(shift.rounded())
            if s > 0 { a = [Float](repeating: 0, count: s) + a } else if s < 0 { a = Array(a.dropFirst(min(a.count, -s))) }
            lock.lock(); out["\(role)#\(k)"] = a; lock.unlock()
        }
        return out.isEmpty ? nil : out
    }

    /// Mean power of each second of a file, all channels together (as CueLights measures CueTracks' stems).
    static func perSecond(_ url: URL) -> [Float]? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let fmt = f.processingFormat, rate = AVAudioFrameCount(fmt.sampleRate)
        guard rate > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: rate) else { return nil }
        var out: [Float] = []
        while true {
            do { try f.read(into: buf, frameCount: rate) } catch { break }
            let n = Int(buf.frameLength)
            guard n > 0, let ch = buf.floatChannelData else { break }
            var sum: Float = 0
            for c in 0..<Int(fmt.channelCount) { var ms: Float = 0; vDSP_measqv(ch[c], 1, &ms, vDSP_Length(n)); sum += ms }
            out.append(sum / Float(fmt.channelCount))
            if n < Int(rate) { break }
        }
        return out
    }
}
