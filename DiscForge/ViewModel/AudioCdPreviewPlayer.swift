import AVFoundation
import Foundation

/// Streams raw CD-DA sectors (44.1 kHz, 16-bit, stereo, little-endian) to the speaker.
final class AudioCdPreviewPlayer: @unchecked Sendable {

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let lock = NSLock()
    private var inFlight = 0
    private let maxInFlight = 8

    init() {
        format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)
            ?? AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        engine.prepare()
        try engine.start()
        node.play()
    }

    private func currentInFlight() -> Int {
        lock.withLock { inFlight }
    }

    private func adjustInFlight(by delta: Int) {
        lock.withLock { inFlight += delta }
    }

    /// Converts `byteCount` bytes of interleaved little-endian 16-bit PCM and queues them for playback.
    /// Waits while too many buffers are already queued (back-pressure).
    func enqueue(pcm: [UInt8], byteCount: Int) async throws {
        while currentInFlight() >= maxInFlight {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        let frames = byteCount / 4
        if frames <= 0 { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channels = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        let channelCount = Int(format.channelCount)
        for i in 0..<frames {
            let base = i * 4
            let left = Int16(bitPattern: UInt16(pcm[base]) | (UInt16(pcm[base + 1]) << 8))
            let right = Int16(bitPattern: UInt16(pcm[base + 2]) | (UInt16(pcm[base + 3]) << 8))
            channels[0][i] = Float(left) / 32768.0
            if channelCount > 1 { channels[1][i] = Float(right) / 32768.0 }
        }
        schedule(buffer)
    }

    /// Synchronous on purpose: the completion-handler form of `scheduleBuffer` must not be
    /// called from an async context (the async overload would wait until playback finishes).
    private func schedule(_ buffer: AVAudioPCMBuffer) {
        adjustInFlight(by: 1)
        node.scheduleBuffer(buffer) { [weak self] in
            self?.adjustInFlight(by: -1)
        }
    }

    /// Waits until everything queued has been played.
    func drain() async throws {
        while currentInFlight() > 0 {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    func stop() {
        node.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
