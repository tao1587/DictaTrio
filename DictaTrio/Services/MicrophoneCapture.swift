import AVFoundation
import AudioToolbox
import CoreAudio

final class MicrophoneCapture {
    private var engine = AVAudioEngine()
    private let downsampler = PCM16Downsampler()
    private var chunker: PCM16Chunker
    private let chunkSize: Int
    private var hasInputTap = false
    private var isPrepared = false
    private var preparedDeviceUID: String?
    private let sinkLock = NSLock()
    nonisolated(unsafe) private var activeAudioSink: @Sendable (Data) -> Void
    nonisolated(unsafe) private var activeRawBufferSink: (@Sendable (AVAudioPCMBuffer) -> Void)?

    init(
        chunkSize: Int = 1_280,
        onAudioChunk: @escaping @Sendable (Data) -> Void,
        onRawBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil
    ) {
        self.chunkSize = chunkSize
        self.activeAudioSink = onAudioChunk
        self.activeRawBufferSink = onRawBuffer
        let box = SinkForwarder()
        self.sinkForwarder = box
        self.chunker = PCM16Chunker(chunkSize: chunkSize) { data in
            box.forwardAudio(data)
        }
        box.setAudioSink(onAudioChunk)
    }

    private let sinkForwarder: SinkForwarder

    private final class SinkForwarder: @unchecked Sendable {
        private let lock = NSLock()
        private var sink: (@Sendable (Data) -> Void)?
        func setAudioSink(_ newSink: @escaping @Sendable (Data) -> Void) {
            lock.lock(); sink = newSink; lock.unlock()
        }
        func forwardAudio(_ data: Data) {
            lock.lock(); let fn = sink; lock.unlock()
            fn?(data)
        }
    }

    func updateSinks(
        onAudioChunk: @escaping @Sendable (Data) -> Void,
        onRawBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil
    ) {
        sinkForwarder.setAudioSink(onAudioChunk)
        sinkLock.lock()
        activeAudioSink = onAudioChunk
        activeRawBufferSink = onRawBuffer
        sinkLock.unlock()
    }

    /// Initializes the AVAudioEngine HAL graph without starting audio capture (keeps system mic privacy indicator OFF).
    /// Eliminates 73–147 ms cold HAL init latency on hotkey press.
    func prepareIfAuthorized(selectedDeviceUID: String?) {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        guard !isPrepared || preparedDeviceUID != selectedDeviceUID else { return }
        if hasInputTap {
            engine.inputNode.removeTap(onBus: 0)
            hasInputTap = false
        }
        if engine.isRunning { engine.stop() }
        engine.reset()
        configureInputDeviceIfNeeded(selectedDeviceUID: selectedDeviceUID)
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { return }
        engine.prepare()
        preparedDeviceUID = selectedDeviceUID
        isPrepared = true
    }

    func invalidatePreparedEngine() {
        if hasInputTap {
            engine.inputNode.removeTap(onBus: 0)
            hasInputTap = false
        }
        if engine.isRunning { engine.stop() }
        engine = AVAudioEngine()
        isPrepared = false
        preparedDeviceUID = nil
    }

    func start(selectedDeviceUID: String?) async throws {
        try await requestPermissionIfNeeded()
        try Task.checkCancellation()

        if isPrepared && preparedDeviceUID != selectedDeviceUID {
            invalidatePreparedEngine()
        }

        do {
            try startInternal(selectedDeviceUID: selectedDeviceUID)
        } catch {
            // Hardware route change can stale a prepared graph; rebuild cleanly once.
            invalidatePreparedEngine()
            try startInternal(selectedDeviceUID: selectedDeviceUID)
        }
    }

    private func startInternal(selectedDeviceUID: String?) throws {
        let input = engine.inputNode
        if !isPrepared || preparedDeviceUID != selectedDeviceUID {
            configureInputDeviceIfNeeded(selectedDeviceUID: selectedDeviceUID)
        }

        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw MicrophoneCaptureError.audioUnitUnavailable
        }
        downsampler.resetFilterState()
        if hasInputTap { input.removeTap(onBus: 0) }
        input.installTap(onBus: 0, bufferSize: 2_048, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.sinkLock.lock()
            let rawSink = self.activeRawBufferSink
            self.sinkLock.unlock()
            rawSink?(buffer)
            let pcm = self.downsampler.convert(buffer: buffer)
            self.chunker.append(pcm)
        }
        hasInputTap = true
        do {
            if !isPrepared {
                engine.prepare()
                isPrepared = true
                preparedDeviceUID = selectedDeviceUID
            }
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    private func configureInputDeviceIfNeeded(selectedDeviceUID: String?) {
        guard let uid = selectedDeviceUID, let deviceID = AudioDeviceManager.getDeviceID(for: uid),
              let inputAudioUnit = engine.inputNode.audioUnit else { return }
        var mutableDeviceID = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitSetProperty(
            inputAudioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableDeviceID,
            size
        )
        if status != noErr {
            print("Failed to set audio input device status: \(status)")
        }
    }

    func stop(flush: Bool = false) {
        if hasInputTap {
            engine.inputNode.removeTap(onBus: 0)
            hasInputTap = false
        }
        if engine.isRunning {
            engine.stop()
        }
        sinkLock.lock()
        activeRawBufferSink = nil
        sinkLock.unlock()
        chunker.reset(flush: flush)
    }

    func routeDictation(to sink: (@Sendable (Data) -> Void)?, flush: Bool = false) {
        chunker.routeDictation(to: sink, flush: flush)
    }

    private func requestPermissionIfNeeded() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return
        case .notDetermined:
            let granted = await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
            if granted {
                return
            }
            throw MicrophoneCaptureError.permissionDenied
        case .denied, .restricted:
            throw MicrophoneCaptureError.permissionDenied
        @unknown default:
            throw MicrophoneCaptureError.permissionDenied
        }
    }
}

enum MicrophoneCaptureError: LocalizedError {
    case permissionDenied
    case audioUnitUnavailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied: "Microphone permission is required. Enable it in System Settings > Privacy & Security > Microphone."
        case .audioUnitUnavailable: "Audio unit is unavailable for the selected microphone."
        }
    }
}
