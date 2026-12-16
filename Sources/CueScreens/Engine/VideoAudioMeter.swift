import AVFoundation
import MediaToolbox

/// The level of the sound in videos on the media layer, for the same
/// meter as the audio bin. A video plays through AVPlayer, not the audio
/// bin's engine, so its sound is read with an audio processing tap on the
/// player item: each buffer's peak, per channel, collected here and taken by
/// the meter twenty times a second. The sound itself passes through untouched.
final class VideoAudioMeter: @unchecked Sendable {
    static let shared = VideoAudioMeter()
    private let lock = NSLock()
    private var peak: (Float, Float) = (0, 0)

    fileprivate func add(_ l: Float, _ r: Float) {
        lock.lock()
        peak = (max(peak.0, l), max(peak.1, r))
        lock.unlock()
    }

    func takePeak() -> (Float, Float) {
        lock.lock(); defer { peak = (0, 0); lock.unlock() }
        return peak
    }

    /// Taps the item's first audio track, once its tracks are known. A video
    /// with no sound is left as it is.
    func attach(to item: AVPlayerItem, asset: AVAsset) {
        Task {
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  let tap = Self.makeTap() else { return }
            let params = AVMutableAudioMixInputParameters(track: track)
            params.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [params]
            await MainActor.run { item.audioMix = mix }
        }
    }

    private static func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: nil,
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: nil, prepare: nil, unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                let list = UnsafeMutableAudioBufferListPointer(buffers)
                var p: [Float] = [0, 0]
                for (i, b) in list.enumerated() where i < 2 {
                    guard let d = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let n = Int(b.mDataByteSize) / MemoryLayout<Float>.size
                    var m: Float = 0
                    for j in stride(from: 0, to: n, by: 2) { m = max(m, abs(d[j])) }
                    p[i] = m
                }
                if list.count == 1 { p[1] = p[0] }      // interleaved: one buffer holds both
                VideoAudioMeter.shared.add(p[0], p[1])
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr else { return nil }
        return tap
    }
}

/// The one meter the operator sees: the audio bin and the videos together.
@MainActor
enum AudioMeter {
    static var levels: (Float, Float) { AudioDeck.shared.levels }
}

/// An input's level for the mixer: each buffer's peak, taken twenty times a second.
final class InputMeter: @unchecked Sendable {
    static let guide = InputMeter()
    static let vocal = InputMeter()      // the singer's channel, for the mixer
    /// One channel's peak (0 to 1), on both sides.
    func add(peak p: Float) { lock.lock(); peak = (max(peak.0, p), max(peak.1, p)); lock.unlock() }
    private let lock = NSLock()
    private var peak: (Float, Float) = (0, 0)

    func add(_ buffer: AVAudioPCMBuffer) {
        guard let d = buffer.floatChannelData else { return }
        let n = Int(buffer.frameLength), ch = Int(buffer.format.channelCount)
        var p: [Float] = [0, 0]
        for c in 0..<min(ch, 2) {
            var m: Float = 0
            for i in stride(from: 0, to: n, by: 2) { m = max(m, abs(d[c][i])) }
            p[c] = m
        }
        if ch == 1 { p[1] = p[0] }
        lock.lock(); peak = (max(peak.0, p[0]), max(peak.1, p[1])); lock.unlock()
    }

    func takePeak() -> (Float, Float) { lock.lock(); defer { peak = (0, 0); lock.unlock() }; return peak }
}
