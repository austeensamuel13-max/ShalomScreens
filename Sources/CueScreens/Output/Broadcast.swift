import AVFoundation
import CoreVideo
import Foundation
import Observation

/// Record and stream a screen: what any screen shows
/// (usually the Stream screen, lower thirds and all), at 1920 by 1080 and 30
/// frames a second, with sound from an audio input (the console's USB, Dante
/// Virtual Soundcard, a capture card).
///
/// Recording is built in (H.264 and AAC in a .mov, in ~/Movies/CueScreens).
/// Streaming sends the same picture to YouTube, Facebook, Resi or any RTMP
/// address through ffmpeg (Homebrew's, or one placed beside the app). Stream
/// keys live in the keychain.
@MainActor
@Observable
final class Broadcast {
    static let shared = Broadcast()

    enum Destination: String, CaseIterable, Identifiable {
        case youtube = "YouTube", facebook = "Facebook", custom = "Custom RTMP"
        var id: String { rawValue }
        var server: String {
            switch self {
            case .youtube: "rtmp://a.rtmp.youtube.com/live2"
            case .facebook: "rtmps://live-api-s.facebook.com:443/rtmp"
            case .custom: ""
            }
        }
    }

    // which screen to send; nil = the Stream screen, else the first audience screen. Kept on this Mac.
    var screenID: UUID? = UserDefaults.standard.string(forKey: "broadcastScreen").flatMap(UUID.init) {
        didSet { UserDefaults.standard.set(screenID?.uuidString, forKey: "broadcastScreen") }
    }
    // nil = no sound. Kept on this Mac since it moved to Settings, Audio.
    var audioDeviceID: String? = UserDefaults.standard.string(forKey: "recordAudioDevice") {
        didSet { UserDefaults.standard.set(audioDeviceID, forKey: "recordAudioDevice") }
    }
    var destination: Destination = .youtube
    var customServer = UserDefaults.standard.string(forKey: "broadcastCustomServer") ?? "" {
        didSet { UserDefaults.standard.set(customServer, forKey: "broadcastCustomServer") }
    }

    // MARK: Broadcast mode

    /// This Mac encodes the live stream. Off: no capture or encoder runs and Broadcast isn't in the mode switch.
    var enabled: Bool = UserDefaults.standard.bool(forKey: "broadcastEnabled") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "broadcastEnabled")
            if !enabled { if streaming { stopStreaming() }; detachInput() }
            else { applyInput() }
        }
    }
    /// The destinations that go live together. One encode, sent to each (ffmpeg's tee).
    var destinations: Set<Destination> = Set((UserDefaults.standard.stringArray(forKey: "broadcastDestinations") ?? ["YouTube"]).compactMap(Destination.init)) {
        didSet { UserDefaults.standard.set(destinations.map(\.rawValue), forKey: "broadcastDestinations") }
    }
    enum Preset: String, CaseIterable, Identifiable {
        case hd720 = "720p30", hd1080 = "1080p30", hd1080p60 = "1080p60"
        var id: String { rawValue }
        var fps: Int { self == .hd1080p60 ? 60 : 30 }
        var scale: String? { self == .hd720 ? "1280:720" : nil }
        var kbps: Int { switch self { case .hd720: 3000; case .hd1080: 6000; case .hd1080p60: 9000 } }
    }
    var preset: Preset = Preset(rawValue: UserDefaults.standard.string(forKey: "broadcastPreset") ?? "") ?? .hd1080 {
        didSet { UserDefaults.standard.set(preset.rawValue, forKey: "broadcastPreset"); bitrateKbps = preset.kbps }
    }
    var bitrateKbps: Int = (UserDefaults.standard.object(forKey: "broadcastKbps") as? Int) ?? 6000 {
        didSet { UserDefaults.standard.set(bitrateKbps, forKey: "broadcastKbps") }
    }
    /// The camera, capture card or NDI source under the stream's graphics. It plays as the stream screen's
    /// own media (a canvas just for that screen), so the screen's look puts lower thirds and overlays over it.
    var input: MediaRef? = UserDefaults.standard.data(forKey: "broadcastInput").flatMap { try? JSONDecoder().decode(MediaRef.self, from: $0) } {
        didSet { UserDefaults.standard.set(input.flatMap { try? JSONEncoder().encode($0) }, forKey: "broadcastInput") }
    }
    /// What ffmpeg reports while streaming: the bitrate going out and frames it dropped; and frames the app dropped
    /// rather than fall behind.
    private(set) var outKbps: Double = 0
    private(set) var encoderDrops = 0
    private(set) var framesDropped = 0
    private static let canvasKey = "broadcastCanvas"

    var hasKey: (Destination) -> Bool { { d in d == .custom ? !Broadcast.shared.customServer.isEmpty : Keychain.get(Broadcast.keyAccount + "." + d.rawValue) != nil } }
    func setKey(_ key: String, for d: Destination) { Keychain.set(Self.keyAccount + "." + d.rawValue, key) }

    /// The stream screen picked in Broadcast setup; nil until one is picked, so nothing is ever put on a room screen by accident.
    var streamScreen: ScreenConfig? { screenID.flatMap { id in Store.shared.show.screens.first { $0.id == id } } }

    /// Makes a Stream screen with no output of its own, for the encoder only.
    func makeStreamScreen() {
        let s = ScreenConfig(name: "Stream")
        Store.shared.editShow { $0.screens.append(s) }
        screenID = s.id
        applyInput()
    }

    func setInput(_ m: MediaRef?) { input = m; applyInput() }

    /// Puts the input on the stream screen: a canvas just for it, playing the input.
    func applyInput() {
        guard enabled, let s = streamScreen else { return }
        let store = Store.shared
        guard let m = input else { detachInput(); return }
        var canvasID = UserDefaults.standard.string(forKey: Self.canvasKey).flatMap(UUID.init)
        if canvasID == nil || store.canvas(canvasID) == nil {
            var c = MediaCanvas(name: "Stream input", width: s.width, height: s.height)
            c.followsMain = false
            store.editShow { $0.canvases.append(c) }
            canvasID = c.id
            UserDefaults.standard.set(c.id.uuidString, forKey: Self.canvasKey)
        }
        guard let cid = canvasID else { return }
        store.editShow { sh in
            if let i = sh.screens.firstIndex(where: { $0.id == s.id }) { sh.screens[i].canvasID = cid; sh.screens[i].canvasPart = nil }
        }
        Live.shared.perform(.canvasMedia(canvas: cid, media: m), source: "broadcast")
    }

    private func detachInput() {
        guard let cid = UserDefaults.standard.string(forKey: Self.canvasKey).flatMap(UUID.init) else { return }
        Live.shared.perform(.canvasMedia(canvas: cid, media: nil), source: "broadcast")
    }

    static func isStreamAddress(_ s: String) -> Bool {
        let l = s.lowercased()
        guard l.hasPrefix("rtmp://") || l.hasPrefix("rtmps://") else { return false }
        return isSafeKey(s)
    }
    static func isSafeKey(_ s: String) -> Bool {
        !s.contains { "|[]".contains($0) || $0.isWhitespace || $0.isNewline }
    }

    /// The RTMP address for each destination that is on and has what it needs.
    func targets() throws -> [(Destination, String)] {
        try destinations.sorted { $0.rawValue < $1.rawValue }.map { d in
            let server = (d == .custom ? customServer : d.server).trimmingCharacters(in: .whitespaces)
            guard !server.isEmpty else { throw Problem("Give the RTMP address for the custom destination.") }
            // ffmpeg would also write to files or extra outputs given another kind of address (security review).
            guard Self.isStreamAddress(server) else { throw Problem("The stream address has to start with rtmp:// or rtmps://.") }
            let key = Keychain.get(Self.keyAccount + "." + d.rawValue)
            if d != .custom && (key ?? "").isEmpty { throw Problem("Add the \(d.rawValue) stream key first.") }
            if let key, !Self.isSafeKey(key) { throw Problem("The \(d.rawValue) stream key has characters a stream key can't have.") }
            return (d, key.map { server.hasSuffix("/") ? server + $0 : server + "/" + $0 } ?? server)
        }
    }

    private(set) var recording = false
    private(set) var recordingURL: URL?
    private(set) var recordStarted: Date?
    private(set) var streaming = false
    private(set) var streamStarted: Date?
    private(set) var lastError: String?
    private(set) var framesSent = 0
    /// The sound input's peak in dB, both channels, while recording or streaming.
    private(set) var inputLevels: (Float, Float) = (-80, -80)
    @ObservationIgnored private var levelSink: LevelSink?
    @ObservationIgnored private var levelTimer: Timer?

    @ObservationIgnored private var compositor: FrameCompositor?
    @ObservationIgnored private var recorder: Recorder?
    @ObservationIgnored private var streamer: Streamer?
    @ObservationIgnored private var audio: AudioCapture?

    static let keyAccount = "broadcast.streamkey"
    var hasStreamKey: Bool { Keychain.get(Self.keyAccount + "." + destination.rawValue) != nil }
    func setStreamKey(_ key: String) { Keychain.set(Self.keyAccount + "." + destination.rawValue, key) }

    static var audioDevices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }

    static var ffmpeg: String? {
        let beside = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("ffmpeg").path
        let inside = Bundle.main.resourceURL?.appendingPathComponent("ffmpeg").path ?? ""
        return [inside, beside, "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var screen: ScreenConfig? {
        let screens = Store.shared.show.screens
        return screens.first { $0.id == screenID } ?? screens.first { $0.name.lowercased().contains("stream") }
            ?? screens.first { $0.role == .audience }
    }

    // MARK: Starting and stopping

    private func ensurePipeline() throws {
        guard compositor == nil else { return }
        guard let s = screen else { throw Problem("There's no screen to send. Add one in Screen Setup.") }
        let c = FrameCompositor(screenID: s.id, width: 1920, height: 1080, frameRate: Double(enabled ? preset.fps : 30), keying: false)
        c.start()
        compositor = c
        if let id = audioDeviceID, let dev = AVCaptureDevice(uniqueID: id) {
            let a = AudioCapture(device: dev)
            try a.start()
            audio = a
            let ls = LevelSink()
            a.add(ls)
            levelSink = ls
            levelTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let b = Broadcast.shared
                    guard let p = b.levelSink?.take() else { return }
                    func db(_ v: Float) -> Float { v > 0 ? max(-80, 20 * log10(v)) : -80 }
                    b.inputLevels = (max(db(p.0), b.inputLevels.0 - 1.5), max(db(p.1), b.inputLevels.1 - 1.5))
                }
            }
        }
    }

    private func teardownIfIdle() {
        guard !recording && !streaming else { return }
        compositor?.stop(); compositor = nil
        audio?.stop(); audio = nil
        levelTimer?.invalidate(); levelTimer = nil; levelSink = nil
        inputLevels = (-80, -80)
    }

    func startRecording() throws {
        guard !recording else { return }
        try ensurePipeline()
        let dir = LibraryLocation.recordingsFolder
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let url = dir.appendingPathComponent("\(screen?.name ?? "Program") \(f.string(from: Date())).mov")
        let r = try Recorder(url: url, withAudio: audio != nil)
        recorder = r
        compositor?.add(r)
        audio?.add(r)
        recording = true
        recordingURL = url
        recordStarted = Date()
        lastError = nil
        Live.shared.log("Recording \(screen?.name ?? "the program") to \(url.lastPathComponent)")
    }

    func stopRecording() {
        guard recording, let r = recorder else { return }
        compositor?.remove(r)
        audio?.remove(r)
        recorder = nil
        recording = false
        r.finish { url in
            Task { @MainActor in Live.shared.log("Saved \(url.lastPathComponent)") }
        }
        teardownIfIdle()
    }

    func startStreaming(key given: String? = nil) throws {
        guard !streaming else { return }
        guard let ff = Self.ffmpeg else {
            throw Problem("Streaming needs ffmpeg on this Mac (brew install ffmpeg), or ffmpeg placed beside Churchfront Screens.")
        }
        var urls: [String]
        if enabled {
            // Broadcast mode sends to every destination that's on, from one encode.
            guard streamScreen != nil else { throw Problem("Pick the stream screen in Stream, Setup first.") }
            let t = try targets()
            guard !t.isEmpty else { throw Problem("Turn on at least one destination.") }
            urls = t.map(\.1)
        } else {
            let key = given ?? Keychain.get(Self.keyAccount + "." + destination.rawValue)
            let server = destination == .custom ? customServer : destination.server
            guard !server.isEmpty else { throw Problem("Give the RTMP address for a custom destination.") }
            if destination != .custom && key == nil { throw Problem("Add the \(destination.rawValue) stream key first.") }
            urls = [key.map { server.hasSuffix("/") ? server + $0 : server + "/" + $0 } ?? server]
        }
        try ensurePipeline()
        outKbps = 0; encoderDrops = 0; framesDropped = 0
        let opts = Streamer.Options(fps: enabled ? preset.fps : 30, kbps: enabled ? bitrateKbps : 6000, scale: enabled ? preset.scale : nil)
        let s = try Streamer(ffmpeg: ff, targets: urls, options: opts, audioDevice: audioDeviceID.flatMap { AVCaptureDevice(uniqueID: $0)?.localizedName },
                             onProgress: { kbps, drops, local in
                                 Task { @MainActor in let b = Broadcast.shared; b.outKbps = kbps; b.encoderDrops = drops; b.framesDropped = local }
                             }) { [weak self] message in
            Task { @MainActor in
                guard let self, self.streaming else { return }
                self.lastError = message
                Live.shared.log("Stream: \(message)")
                self.stopStreaming()
            }
        }
        streamer = s
        compositor?.add(s)
        streaming = true
        streamStarted = Date()
        lastError = nil
        Live.shared.log("Streaming \(screen?.name ?? "the program") to " + (enabled ? destinations.map(\.rawValue).sorted().joined(separator: ", ") : destination.rawValue))
    }

    func stopStreaming() {
        guard streaming, let s = streamer else { return }
        compositor?.remove(s)
        s.stop()
        streamer = nil
        streaming = false
        teardownIfIdle()
    }

    struct Problem: LocalizedError { var message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }
}

// MARK: - Recorder

/// H.264 video (and AAC sound when there is an input) into a .mov, timed by
/// the host clock so picture and sound line up.
final class Recorder: FrameSink, AudioSink, @unchecked Sendable {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audioIn: AVAssetWriterInput?
    private let lock = NSLock()
    private var started = false
    private var finished = false
    private var lastTime: CMTime = .invalid
    let url: URL

    init(url: URL, withAudio: Bool) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000, AVVideoExpectedSourceFrameRateKey: 30,
                                              AVVideoMaxKeyFrameIntervalKey: 60],
        ])
        video.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        if withAudio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
            ])
            a.expectsMediaDataInRealTime = true
            writer.add(a)
            audioIn = a
        } else {
            audioIn = nil
        }
        guard writer.startWriting() else { throw writer.error ?? Broadcast.Problem("Couldn't start the recording.") }
    }

    private func now() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    func deliver(_ buffer: CVPixelBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        let t = now()
        if !started { writer.startSession(atSourceTime: t); started = true }
        guard video.isReadyForMoreMediaData, t > lastTime || !lastTime.isValid else { return }
        if adaptor.append(buffer, withPresentationTime: t) { lastTime = t }
    }

    func deliver(audio sample: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, started, let a = audioIn, a.isReadyForMoreMediaData else { return }
        a.append(sample)
    }

    func finish(_ done: @escaping @Sendable (URL) -> Void) {
        lock.lock()
        finished = true
        lock.unlock()
        video.markAsFinished()
        audioIn?.markAsFinished()
        let url = self.url
        writer.finishWriting { done(url) }
    }
}

// MARK: - Streamer

/// Raw frames into ffmpeg's stdin; ffmpeg encodes with the Mac's hardware
/// encoder and sends RTMP. Sound comes from ffmpeg's own capture of the
/// input device, so the two stay on one clock inside ffmpeg.
final class Streamer: FrameSink, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let lock = NSLock()
    private var open = true
    private let queue = DispatchQueue(label: "cuescreens.stream", qos: .userInitiated)
    private var pending = 0

    struct Options { var fps = 30; var kbps = 6000; var scale: String? = nil }
    private var localDrops = 0
    private let onProgress: (@Sendable (Double, Int, Int) -> Void)?

    init(ffmpeg: String, targets: [String], options: Options = Options(), audioDevice: String?,
         onProgress: (@Sendable (Double, Int, Int) -> Void)? = nil, onFail: @escaping @Sendable (String) -> Void) throws {
        self.onProgress = onProgress
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        var args = ["-hide_banner", "-loglevel", "error", "-nostats", "-progress", "pipe:1",
                    "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "1920x1080", "-r", "\(options.fps)", "-thread_queue_size", "64", "-i", "pipe:0"]
        if let audioDevice {
            args += ["-f", "avfoundation", "-thread_queue_size", "1024", "-i", ":" + audioDevice]
        } else {
            args += ["-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000"]   // platforms want an audio track
        }
        let k = options.kbps
        args += ["-map", "0:v", "-map", "1:a"]
        if let scale = options.scale { args += ["-vf", "scale=" + scale] }
        args += ["-c:v", "h264_videotoolbox", "-b:v", "\(k)k", "-maxrate", "\(k)k", "-bufsize", "\(k * 2)k", "-g", "\(options.fps * 2)", "-pix_fmt", "yuv420p",
                 "-c:a", "aac", "-b:a", "160k", "-ar", "48000"]
        if targets.count == 1, let target = targets.first {
            args += ["-f", target.hasPrefix("rtmp") ? "flv" : "mpegts", target]
        } else {
            // One encode, sent to each destination; one that fails doesn't stop the others.
            args += ["-flags", "+global_header", "-f", "tee",
                     targets.map { "[f=\($0.hasPrefix("rtmp") ? "flv" : "mpegts"):onfail=ignore]\($0)" }.joined(separator: "|")]
        }
        process.arguments = args
        process.standardInput = input
        let out = Pipe()
        process.standardOutput = out
        var buffer = ""
        var kbps = 0.0
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            guard let self else { return }
            buffer += String(data: h.availableData, encoding: .utf8) ?? ""
            while let r = buffer.range(of: "\n") {
                let line = String(buffer[..<r.lowerBound]); buffer.removeSubrange(..<r.upperBound)
                if line.hasPrefix("bitrate="), let v = Double(line.dropFirst(8).replacingOccurrences(of: "kbits/s", with: "")) { kbps = v }
                if line.hasPrefix("drop_frames="), let d = Int(line.dropFirst(12)) {
                    self.lock.lock(); let local = self.localDrops; self.lock.unlock()
                    self.onProgress?(kbps, d, local)
                }
            }
        }
        let err = Pipe()
        process.standardError = err
        process.terminationHandler = { p in
            let msg = String(data: err.fileHandleForReading.availableData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if p.terminationStatus != 0 { onFail(msg.isEmpty ? "ffmpeg stopped (\(p.terminationStatus))" : String(msg.suffix(300))) }
        }
        try process.run()
    }

    func deliver(_ buffer: CVPixelBuffer) {
        lock.lock()
        guard open, pending < 3 else { if open { localDrops += 1 }; lock.unlock(); return }     // drop a frame rather than fall behind
        pending += 1
        lock.unlock()
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var data = Data(count: w * h * 4)
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            data.withUnsafeMutableBytes { dst in
                for y in 0..<h { memcpy(dst.baseAddress! + y * w * 4, base + y * stride, w * 4) }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        queue.async { [weak self] in
            guard let self else { return }
            try? self.input.fileHandleForWriting.write(contentsOf: data)
            self.lock.lock(); self.pending -= 1; self.lock.unlock()
        }
    }

    func stop() {
        lock.lock(); open = false; lock.unlock()
        queue.async { [process, input] in
            try? input.fileHandleForWriting.close()
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if process.isRunning { process.terminate() } }
        }
    }
}

// MARK: - Audio

protocol AudioSink: AnyObject { func deliver(audio: CMSampleBuffer) }

/// Sound from an input device, for recordings.
final class AudioCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "cuescreens.audio")
    private let lock = NSLock()
    private var sinks: [AudioSink] = []
    let device: AVCaptureDevice

    init(device: AVCaptureDevice) { self.device = device }

    func start() throws {
        let input = try AVCaptureDeviceInput(device: device)
        let out = AVCaptureAudioDataOutput()
        out.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(out) { session.addOutput(out) }
        session.commitConfiguration()
        session.startRunning()
    }

    func stop() { session.stopRunning() }
    func add(_ s: AudioSink) { lock.lock(); sinks.append(s); lock.unlock() }
    func remove(_ s: AudioSink) { lock.lock(); sinks.removeAll { $0 === s }; lock.unlock() }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock(); let targets = sinks; lock.unlock()
        for s in targets { s.deliver(audio: sampleBuffer) }
    }
}

/// Peaks of the incoming sound, for the meter.
final class LevelSink: AudioSink, @unchecked Sendable {
    private let lock = NSLock()
    private var peak: (Float, Float) = (0, 0)

    func deliver(audio sample: CMSampleBuffer) {
        var list = AudioBufferList()
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: nil, bufferListOut: &list,
                bufferListSize: MemoryLayout<AudioBufferList>.size, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                flags: 0, blockBufferOut: &block) == noErr,
              let fmt = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee,
              let data = list.mBuffers.mData else { return }
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        var p: [Float] = [0, 0]
        if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 {
            let n = Int(list.mBuffers.mDataByteSize) / 4
            let f = data.assumingMemoryBound(to: Float.self)
            for i in 0..<n { let c = min(1, i % channels); p[c] = max(p[c], abs(f[i])) }
        } else if asbd.mBitsPerChannel == 16 {
            let n = Int(list.mBuffers.mDataByteSize) / 2
            let s = data.assumingMemoryBound(to: Int16.self)
            for i in 0..<n { let c = min(1, i % channels); p[c] = max(p[c], abs(Float(s[i]) / 32768)) }
        } else if asbd.mBitsPerChannel == 32 {
            let n = Int(list.mBuffers.mDataByteSize) / 4
            let s = data.assumingMemoryBound(to: Int32.self)
            for i in 0..<n { let c = min(1, i % channels); p[c] = max(p[c], abs(Float(s[i]) / 2147483648)) }
        }
        if channels == 1 { p[1] = p[0] }
        lock.lock(); peak = (max(peak.0, p[0]), max(peak.1, p[1])); lock.unlock()
    }

    func take() -> (Float, Float) { lock.lock(); defer { peak = (0, 0); lock.unlock() }; return peak }
}
