import Foundation
import AVFoundation
import CoreVideo

/// The latest frame of a player's item, shared by every compositor (one
/// feed per player: the media deck's two, and each video placed on a slide).
/// `hasNewPixelBuffer` is true once per new frame, so the frame is copied
/// here once and handed to each caller, instead of each output competing
/// for it.
final class VideoFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var output: AVPlayerItemVideoOutput?
    private var last: CVPixelBuffer?

    /// Gives `item` a frame output and reads this feed from it.
    func attach(to item: AVPlayerItem) {
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        item.add(output)
        set(output)
    }

    func set(_ output: AVPlayerItemVideoOutput?) {
        lock.lock(); defer { lock.unlock() }
        self.output = output
        last = nil
    }

    /// The frame due at `hostTime` (CACurrentMediaTime), or the last one if
    /// nothing newer has decoded (paused, or between frames).
    func frame(hostTime: CFTimeInterval) -> CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        guard let output else { return nil }
        let t = output.itemTime(forHostTime: hostTime)
        if output.hasNewPixelBuffer(forItemTime: t),
           let pb = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
            last = pb
        }
        return last
    }
}
