import Foundation
import Speech
import AVFoundation
import CoreAudio

/// Hears the guide track: Apple's on-device speech recognition (macOS 26), the same as Time from audio, run
/// continuously on one channel of an audio input. Words go out as they are heard, the recogniser's quick guesses
/// first and its settled words after, so a call is known within a moment of being spoken. Nothing here knows about
/// songs or slides: see `GuideCalls` for the words and `GuideInput` for what CueScreens does with a call.
@available(macOS 26, *)
final class GuideHearing: @unchecked Sendable {
    typealias Heard = @Sendable (_ words: [GuideCalls.Word], _ final: Bool) -> Void

    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var results: Task<Void, Error>?
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var analyzerFormat: AVAudioFormat?
    private let lock = NSLock()
    private var frames: Int64 = 0
    /// Likely words for the recogniser (the section calls by default; a song's lyrics for the vocal follower).
    var contextWords: [String] = GuideHearing.vocabulary
    /// The recogniser's quick guesses (volatile results), as text with the end of the audio they cover. They
    /// come within a second or so of the words; the settled words, which carry each word's time, come seconds later.
    /// When set, a guess goes here instead of to `heard` (which skipped them anyway: a guess has no word times).
    var onGuess: (@Sendable (_ text: String, _ audioEnd: Double) -> Void)?
    /// The chosen channel's peak in each buffer, 0 to 1, as it is heard (the vocal follower's "has the singing stopped").
    var onLevel: (@Sendable (Float) -> Void)?
    /// The guide meter takes this input (the vocal follower meters its own channel instead).
    var metersGuide = true

    /// Seconds of guide audio fed so far: the recogniser's word times are in this clock.
    var heardSeconds: Double {
        lock.withLock { analyzerFormat.map { Double(frames) / $0.sampleRate } ?? 0 }
    }

    /// The section words, given to the recogniser as likely words.
    static let vocabulary = ["Intro", "Verse", "Pre-Chorus", "Chorus", "Bridge", "Tag", "Turnaround", "Interlude",
                             "Instrumental", "Refrain", "Outro", "Ending", "Vamp", "Breakdown", "Post-Chorus"]

    static func transcriber(live: Bool) -> SpeechTranscriber {
        SpeechTranscriber(locale: Locale(identifier: "en-US"), transcriptionOptions: [],
                          reportingOptions: live ? [.volatileResults, .fastResults] : [], attributeOptions: [.audioTimeRange])
    }

    static func words(_ r: SpeechTranscriber.Result) -> [GuideCalls.Word] {
        var out: [GuideCalls.Word] = []
        for run in r.text.runs {
            guard let tr = run.audioTimeRange else { continue }
            let w = String(r.text[run.range].characters).trimmingCharacters(in: .whitespaces)
            if !w.isEmpty { out.append(.init(start: tr.start.seconds, end: tr.end.seconds, text: w)) }
        }
        return out
    }

    // MARK: A whole file at once (tests, and checking a guide before a service)

    static func hear(file url: URL) async throws -> [GuideCalls.Word] {
        let t = transcriber(live: false)
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await req.downloadAndInstall() }
        let analyzer = SpeechAnalyzer(modules: [t])
        let ctx = AnalysisContext(); ctx.contextualStrings[.general] = vocabulary
        try? await analyzer.setContext(ctx)
        let file = try AVAudioFile(forReading: url)
        let collect = Task { () -> [GuideCalls.Word] in
            var out: [GuideCalls.Word] = []
            for try await r in t.results { out += words(r) }
            return out
        }
        try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
        return try await collect.value
    }

    // MARK: A stream of buffers (the live input, or a file played in real time by a test)

    func start(_ heard: @escaping Heard) async throws {
        let t = Self.transcriber(live: true)
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await req.downloadAndInstall() }
        guard let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else {
            throw NSError(domain: "CueScreens", code: 1, userInfo: [NSLocalizedDescriptionKey: "Speech recognition has no audio format on this Mac"])
        }
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        let a = SpeechAnalyzer(modules: [t])
        let ctx = AnalysisContext(); ctx.contextualStrings[.general] = contextWords
        try? await a.setContext(ctx)
        lock.withLock { analyzerFormat = fmt; frames = 0; continuation = cont; analyzer = a }
        let guess = onGuess
        results = Task {
            for try await r in t.results {
                if !r.isFinal, let guess {
                    let end = r.range.end
                    guess(String(r.text.characters), end.isNumeric ? end.seconds : 0)
                } else {
                    heard(Self.words(r), r.isFinal)
                }
            }
        }
        // Load the model before the first buffer, so the first words aren't spent waking it.
        try? await a.prepareToAnalyze(in: fmt)
        try await a.start(inputSequence: stream)
    }

    /// One buffer of guide audio in any format: the chosen channel (1 based; 0 mixes them all) is taken,
    /// converted to what the recogniser wants, and fed to it.
    func push(_ buffer: AVAudioPCMBuffer, channel: Int) {
        let (fmt, cont) = lock.withLock { (analyzerFormat, continuation) }
        guard let fmt, let cont, let src = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let chans = Int(buffer.format.channelCount)
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let m = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength) else { return }
        m.frameLength = buffer.frameLength
        let out = m.floatChannelData![0], n = Int(buffer.frameLength)
        if channel >= 1 && channel <= chans {
            out.update(from: src[channel - 1], count: n)
        } else {
            for i in 0..<n { var s: Float = 0; for c in 0..<chans { s += src[c][i] }; out[i] = s / Float(max(1, chans)) }
        }
        if let onLevel { var pk: Float = 0; for i in 0..<n { pk = max(pk, abs(out[i])) }; onLevel(pk) }
        if converter == nil || converter?.inputFormat != mono { converter = AVAudioConverter(from: mono, to: fmt) }
        guard let conv = converter else { return }
        let cap = AVAudioFrameCount(Double(n) * fmt.sampleRate / mono.sampleRate) + 32
        guard let dst = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: cap) else { return }
        var given = false
        var err: NSError?
        conv.convert(to: dst, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return m
        }
        guard err == nil, dst.frameLength > 0 else { return }
        lock.withLock { frames += Int64(dst.frameLength) }
        cont.yield(AnalyzerInput(buffer: dst))
    }

    /// New likely words while listening (the next song's lyrics).
    func setVocabulary(_ words: [String]) async {
        contextWords = words
        guard let a = lock.withLock({ analyzer }) else { return }
        let ctx = AnalysisContext(); ctx.contextualStrings[.general] = Array(words.prefix(400))
        try? await a.setContext(ctx)
    }

    func finish() async {
        let (cont, a) = lock.withLock { (continuation, analyzer) }
        cont?.finish()
        try? await a?.finalizeAndFinishThroughEndOfInput()
        _ = try? await results?.value
    }

    func cancel() async {
        stopInput()
        let (cont, a) = lock.withLock { () -> (AsyncStream<AnalyzerInput>.Continuation?, SpeechAnalyzer?) in defer { continuation = nil; analyzer = nil }; return (continuation, analyzer) }
        cont?.finish()
        await a?.cancelAndFinishNow()
        results?.cancel()
    }

    // MARK: The live input

    /// Listens to an input device (its UID; empty is the Mac's default input) and feeds one channel of it.
    func startInput(deviceUID: String, channel: Int) throws {
        let e = AVAudioEngine()
        let input = e.inputNode
        if !deviceUID.isEmpty {
            guard var id = AudioInputs.deviceID(uid: deviceUID) else {
                throw NSError(domain: "CueScreens", code: 2, userInfo: [NSLocalizedDescriptionKey: "The guide's audio input isn't connected"])
            }
            if let unit = input.audioUnit {
                let st = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
                if st != noErr { throw NSError(domain: "CueScreens", code: Int(st), userInfo: [NSLocalizedDescriptionKey: "Couldn't open the guide's audio input (\(st))"]) }
            }
        }
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.channelCount > 0, fmt.sampleRate > 0 else {
            throw NSError(domain: "CueScreens", code: 3, userInfo: [NSLocalizedDescriptionKey: "The guide's audio input has no channels (is microphone access allowed?)"])
        }
        let meter = metersGuide
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in if meter { InputMeter.guide.add(buf) }; self?.push(buf, channel: channel) }
        try e.start()
        engine = e
    }

    func stopInput() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }
}

/// Audio devices with inputs, for choosing where the guide comes in.
enum AudioInputs {
    // MARK: Audio inputs on this Mac

    struct Device: Hashable, Identifiable { var id: String { uid }; var uid: String; var name: String; var channels: Int }

    /// Every audio device with input channels.
    static func inputs() -> [Device] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let ch = inputChannels(id)
            guard ch > 0, let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return Device(uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid, channels: ch)
        }
    }

    static func deviceID(uid: String) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    static func string(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &cf) == noErr, let cf else { return nil }
        return cf.takeRetainedValue() as String
    }

    private static func inputChannels(_ id: AudioObjectID) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
