import Accelerate
import AVFoundation

final class PCM16AudioPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let queue = DispatchQueue(label: "dictatrio.audio.playback", qos: .userInteractive)
    nonisolated(unsafe) private var isPrepared = false
    nonisolated(unsafe) private var isAttached = false
    nonisolated(unsafe) private var currentVolume: Float = 1.0
    nonisolated(unsafe) private var cachedFormat: AVAudioFormat?
    nonisolated(unsafe) private var cachedSampleRate: Double = 0

    nonisolated func playPCM16(_ data: Data, sampleRate: Double) {
        // Discard empty or tiny <=4-byte all-zero leading PCM frames per Gemini Live API guidance.
        guard !data.isEmpty else { return }
        if data.count <= 4 && data.allSatisfy({ $0 == 0 }) { return }
        queue.async { [weak self] in
            self?.enqueue(data, sampleRate: sampleRate)
        }
    }

    /// Immediately clears queued audio buffers on model barge-in/interruption without tearing down the engine.
    nonisolated func interrupt() {
        queue.async { [weak self] in
            guard let self, self.isPrepared else { return }
            self.player.stop()
        }
    }

    nonisolated func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.player.stop()
            self.engine.stop()
            self.isPrepared = false
        }
    }

    nonisolated func setVolume(_ volume: Float) {
        let clamped = min(max(volume, 0.0), 1.0)
        queue.async { [weak self] in
            guard let self else { return }
            self.currentVolume = clamped
            self.player.volume = clamped
        }
    }

    private nonisolated func format(for sampleRate: Double) -> AVAudioFormat? {
        if let cached = cachedFormat, abs(cachedSampleRate - sampleRate) < 0.5 {
            return cached
        }
        guard let created = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else {
            return nil
        }
        cachedFormat = created
        cachedSampleRate = sampleRate
        return created
    }

    private nonisolated func enqueue(_ data: Data, sampleRate: Double) {
        do {
            try prepare(sampleRate: sampleRate)
        } catch {
            return
        }

        guard let format = format(for: sampleRate) else { return }
        let frameCount = AVAudioFrameCount(data.count / MemoryLayout<Int16>.size)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return }
        buffer.frameLength = frameCount
        guard let output = buffer.floatChannelData?[0] else { return }

        data.withUnsafeBytes { rawBuffer in
            guard let samples = rawBuffer.bindMemory(to: Int16.self).baseAddress else { return }
            let count = vDSP_Length(frameCount)
            vDSP_vflt16(samples, 1, output, 1, count)
            var scale: Float = 1.0 / Float(Int16.max)
            vDSP_vsmul(output, 1, &scale, output, 1, count)
        }

        player.volume = currentVolume
        player.scheduleBuffer(buffer)
        if !player.isPlaying {
            player.play()
        }
    }

    private nonisolated func prepare(sampleRate: Double) throws {
        guard !isPrepared else { return }
        if !isAttached {
            engine.attach(player)
            isAttached = true
        }
        guard let format = format(for: sampleRate) else { return }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        player.volume = currentVolume
        try engine.start()
        isPrepared = true
    }
}
