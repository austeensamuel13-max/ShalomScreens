import AVFoundation
import SwiftUI

/// Edit how a picture or video is shown: fit, zoom and position (drag
/// the preview), flip, color and blur, and for video the in and out points,
/// speed, volume and what happens at the end. Changes apply on Done.
struct MediaEditorSheet: View {
    @Binding var media: MediaRef
    /// The box size when the media is placed on a slide; nil is full screen.
    var placedSize: CGSize? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var draft = MediaAdjust()
    @State private var muted = false
    @State private var preview = PreviewPlayer()
    @State private var dragStart: CGPoint?

    private var frameSize: CGSize { placedSize ?? canvasSize }
    private var isVideo: Bool { media.kind == .video }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Edit media").font(Signal.sans(18, .bold))
                    Text(media.name).font(Signal.sans(12)).foregroundStyle(Signal.inkMuted)
                }
                Spacer()
                Button("Reset all") { draft = MediaAdjust(); if isVideo { draft.end = media.loop ? .loop : .hold } }
            }
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    previewPane
                    if isVideo { transport }
                }
                .frame(width: 520)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        pictureControls
                        colorControls
                        if isVideo { playbackControls }
                    }
                    .padding(.trailing, 6)
                }
                .frame(width: 330)
            }
            HStack {
                Text("Drag the picture to move it.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Done") {
                    var m = media
                    m.adjust = draft.isPlain ? nil : draft
                    m.muted = muted
                    if isVideo { m.loop = (draft.end ?? (media.loop ? .loop : .hold)) == .loop }
                    media = m
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 900, height: 620)
        .onAppear {
            draft = media.adjust ?? MediaAdjust()
            muted = media.muted
            if isVideo { preview.load(media, draft, size: frameSize) }
        }
        .onChange(of: draft) { _, d in if isVideo { preview.update(d, size: frameSize) } }
        .onDisappear { preview.stop() }
    }

    // MARK: Preview

    private var previewPane: some View {
        let aspect = frameSize.width / max(1, frameSize.height)
        return GeometryReader { geo in
            let scale = geo.size.width / frameSize.width
            ZStack {
                Checkerboard()
                if isVideo {
                    PlayerView(player: preview.player)
                } else if let img = AdjustedImages.shared.image(MediaRef(path: media.path, kind: media.kind, adjust: draft),
                                                                size: frameSize, scale: min(1, 700 / frameSize.width)) {
                    Image(nsImage: img).resizable()
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture().onChanged { v in
                if dragStart == nil { dragStart = CGPoint(x: draft.offsetX, y: draft.offsetY) }
                draft.offsetX = (dragStart?.x ?? 0) + v.translation.width / scale
                draft.offsetY = (dragStart?.y ?? 0) + v.translation.height / scale
            }.onEnded { _ in dragStart = nil })
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Signal.rSM))
        .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(Signal.line))
    }

    private var transport: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button { preview.toggle() } label: { Image(systemName: preview.playing ? "pause.fill" : "play.fill") }
                    .buttonStyle(.plain).frame(width: 20)
                Slider(value: Binding(get: { preview.time }, set: { preview.seek($0) }), in: 0...max(0.1, preview.duration))
                Text(time(preview.time) + " / " + time(preview.duration)).font(Signal.mono(11)).foregroundStyle(Signal.inkMuted)
            }
            HStack(spacing: 10) {
                Button("Set in here") { draft.inPoint = preview.time; if let o = draft.outPoint, o <= draft.inPoint { draft.outPoint = nil } }
                Button("Set out here") { if preview.time > draft.inPoint + 0.1 { draft.outPoint = preview.time } }
                Text("Plays " + time(draft.inPoint) + " to " + time(draft.outPoint ?? preview.duration))
                    .font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle)
                Spacer()
                if draft.inPoint > 0.01 || draft.outPoint != nil {
                    Button("Clear trim") { draft.inPoint = 0; draft.outPoint = nil }.buttonStyle(.link)
                }
            }
            .font(Signal.sans(11))
        }
    }

    // MARK: Controls

    private var pictureControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps("Picture")
            Picker("", selection: $draft.scaling) {
                ForEach(MediaAdjust.Scaling.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            row("Zoom", $draft.zoom, 0.5...4, "%.2f×")
            row("Left / right", $draft.offsetX, -frameSize.width...frameSize.width, "%.0f")
            row("Up / down", $draft.offsetY, -frameSize.height...frameSize.height, "%.0f")
            HStack {
                Toggle("Flip across", isOn: $draft.flipH).toggleStyle(.checkbox)
                Toggle("Flip upside down", isOn: $draft.flipV).toggleStyle(.checkbox)
                Spacer()
                Button("Centre") { draft.offsetX = 0; draft.offsetY = 0; draft.zoom = 1 }.buttonStyle(.link)
            }
            .font(Signal.sans(11))
        }
    }

    private var colorControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps("Color")
            row("Brightness", $draft.brightness, -0.5...0.5, "%+.2f")
            row("Contrast", $draft.contrast, 0.5...1.5, "%.2f")
            row("Saturation", $draft.saturation, 0...2, "%.2f")
            row("Blur", $draft.blur, 0...40, "%.0f")
            Text("Blur and darken a busy background so the words read.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
        }
    }

    private var playbackControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caps("Playback")
            row("Speed", $draft.speed, 0.25...2, "%.2f×")
            Toggle("Muted", isOn: $muted).toggleStyle(.checkbox).font(Signal.sans(12))
            if !muted { row("Volume", $draft.volume, 0...1, "%.0f%%", percent: true) }
            HStack {
                Text("At the end").font(Signal.sans(12))
                Picker("", selection: Binding(get: { draft.end ?? (media.loop ? .loop : .hold) }, set: { draft.end = $0 })) {
                    ForEach(MediaAdjust.End.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            }
        }
    }

    private func row(_ title: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, _ fmt: String, percent: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(title).font(Signal.sans(12)).frame(width: 82, alignment: .leading)
            Slider(value: v, in: range).controlSize(.small)
            Text(String(format: fmt, percent ? v.wrappedValue * 100 : v.wrappedValue)).font(Signal.mono(11))
                .foregroundStyle(Signal.inkMuted).frame(width: 52, alignment: .trailing)
        }
    }

    private func time(_ t: Double) -> String {
        guard t.isFinite else { return "0:00" }
        let s = max(0, t)
        return String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
    }
}

/// The preview's own player, so editing never touches what's live.
@MainActor
@Observable
final class PreviewPlayer {
    let player = AVPlayer()
    private(set) var time: Double = 0
    private(set) var duration: Double = 0
    private(set) var playing = false
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var asset: AVURLAsset?

    func load(_ m: MediaRef, _ a: MediaAdjust, size: CGSize) {
        let asset = AVURLAsset(url: m.url)
        self.asset = asset
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = MediaFilter.composition(for: asset, a, renderSize: Self.previewSize(size))
        player.replaceCurrentItem(with: item)
        player.isMuted = true
        Task { @MainActor in
            if let d = try? await asset.load(.duration) { self.duration = d.seconds.isFinite ? d.seconds : 0 }
        }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = t.seconds
                self.playing = self.player.rate != 0
            }
        }
        if a.inPoint > 0.01 { seek(a.inPoint) }
    }

    /// Smaller than the output, so dragging stays smooth.
    static func previewSize(_ s: CGSize) -> CGSize {
        let k = min(1, 960 / max(1, s.width))
        return CGSize(width: (s.width * k).rounded(), height: (s.height * k).rounded())
    }

    func update(_ a: MediaAdjust, size: CGSize) {
        guard let asset, let item = player.currentItem else { return }
        // A composition with nothing to do still has to be cleared, or the old look stays.
        item.videoComposition = MediaFilter.composition(for: asset, a.changesPicture ? a : nil, renderSize: Self.previewSize(size))
        player.rate = playing ? Float(a.speed) : 0
    }

    func toggle() { if player.rate != 0 { player.pause() } else { player.play() } }
    func seek(_ t: Double) { player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero); time = t }
    func stop() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.replaceCurrentItem(with: nil)
    }
}
