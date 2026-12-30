import AudioToolbox
import AVFoundation
import CoreAudio
import CoreGraphics
import CoreImage
import CoreMedia
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import VideoToolbox

final class ScreenAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private let downsampler = PCM16Downsampler()
    private let chunker: PCM16Chunker
    private let onVideoFrame: (@Sendable (Data) -> Void)?
    private let onStatus: (@Sendable (String) -> Void)?
    private var stream: SCStream?
    private let audioQueue = DispatchQueue(label: "dictatrio.screen.audio", qos: .userInteractive)
    private let videoQueue = DispatchQueue(label: "dictatrio.screen.video", qos: .utility)
    nonisolated(unsafe) private var lastFormatStatusAt = Date.distantPast
    nonisolated(unsafe) private var lastVideoFrameAt = Date.distantPast
    nonisolated(unsafe) private var capturesVideoFrames = false
    /// Lazy fallback CIContext only allocated if VTCreateCGImageFromCVPixelBuffer fails on an exotic pixel format.
    nonisolated(unsafe) private var fallbackCIContext: CIContext?

    // CoreAudio Process Tap handles (used for audio-only capture on macOS 14.2+ to avoid WindowServer GPU overhead)
    private var processTapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?

    init(
        onAudioChunk: @escaping @Sendable (Data) -> Void,
        onVideoFrame: (@Sendable (Data) -> Void)? = nil,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) {
        self.onVideoFrame = onVideoFrame
        self.onStatus = onStatus
        chunker = PCM16Chunker(chunkSize: 1_280, onChunk: onAudioChunk)
    }

    func start(
        captureAudio: Bool = true,
        captureVideoFrames: Bool = false
    ) async throws {
        self.capturesVideoFrames = captureVideoFrames
        downsampler.resetFilterState()

        // Audio-only fast path: CoreAudio Process Tap bypasses WindowServer GPU frame capture completely.
        if captureAudio && !captureVideoFrames {
            do {
                try startCoreAudioProcessTap()
                return
            } catch {
                stopCoreAudioProcessTap()
                // Transparent fallback to ScreenCaptureKit if CoreAudio Process Tap is unavailable/denied.
            }
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw ScreenAudioCaptureError.noDisplay
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = captureAudio
        configuration.excludesCurrentProcessAudio = true
        if captureAudio {
            configuration.sampleRate = 48_000
            configuration.channelCount = 2
        }

        if captureVideoFrames {
            configuration.width = 960
            configuration.height = 540
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            configuration.scalesToFit = true
            configuration.showsCursor = false
        } else {
            configuration.width = 16
            configuration.height = 16
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 2)
        }

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        if captureAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        chunker.reset()
        capturesVideoFrames = false
        stopCoreAudioProcessTap()
        guard let stream else { return }
        try? await stream.stopCapture()
        self.stream = nil
    }

    // MARK: - CoreAudio Process Tap (macOS 14.2+)

    private func startCoreAudioProcessTap() throws {
        var excludeProcesses: [AudioObjectID] = []
        if let selfObj = Self.audioProcessObjectID(for: getpid()) {
            excludeProcesses.append(selfObj)
        }

        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: excludeProcesses)
        tapDescription.name = "DictaTrio System Audio Tap"
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .unmuted

        var tapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &tapID)
        guard tapStatus == noErr, tapID != kAudioObjectUnknown else {
            throw ScreenAudioCaptureError.processTapFailed(tapStatus)
        }
        processTapID = tapID

        guard let tapUID = Self.readCFStringProperty(
            objectID: tapID,
            selector: kAudioTapPropertyUID,
            scope: kAudioObjectPropertyScopeGlobal
        ) else {
            throw ScreenAudioCaptureError.processTapFailed(kAudioHardwareUnspecifiedError)
        }

        let aggDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "DictaTrio Aggregate System Tap",
            kAudioAggregateDeviceUIDKey: "com.dotsdev.LiveBuddy.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]

        var aggID: AudioObjectID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDescription as CFDictionary, &aggID)
        guard aggStatus == noErr, aggID != kAudioObjectUnknown else {
            throw ScreenAudioCaptureError.processTapFailed(aggStatus)
        }
        aggregateDeviceID = aggID

        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        let formatStatus = AudioObjectGetPropertyData(aggID, &formatAddress, 0, nil, &asbdSize, &asbd)
        guard formatStatus == noErr, asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0 else {
            throw ScreenAudioCaptureError.processTapFailed(formatStatus)
        }

        let sampleRate = asbd.mSampleRate
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let formatFlags = asbd.mFormatFlags
        let bytesPerSample = max(1, Int(asbd.mBitsPerChannel / 8))
        let isFloat = (formatFlags & kAudioFormatFlagIsFloat != 0) && bytesPerSample == MemoryLayout<Float>.size
        let isInt16 = (formatFlags & kAudioFormatFlagIsSignedInteger != 0) && bytesPerSample == MemoryLayout<Int16>.size
        guard isFloat || isInt16 else {
            throw ScreenAudioCaptureError.processTapFailed(kAudioFormatUnsupportedDataFormatError)
        }

        let downsampler = self.downsampler
        let chunker = self.chunker
        var createdIOProcID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&createdIOProcID, aggID, audioQueue) { _, inInputData, _, _, _ in
            let pcm = downsampler.convertAudioBufferList(
                inInputData,
                sourceSampleRate: sampleRate,
                channels: channels,
                isFloat: isFloat,
                isSignedInt16: isInt16
            )
            chunker.append(pcm)
        }
        guard ioStatus == noErr, let createdIOProcID else {
            throw ScreenAudioCaptureError.processTapFailed(ioStatus)
        }
        ioProcID = createdIOProcID

        let startStatus = AudioDeviceStart(aggID, createdIOProcID)
        guard startStatus == noErr else {
            throw ScreenAudioCaptureError.processTapFailed(startStatus)
        }
    }

    private func stopCoreAudioProcessTap() {
        if aggregateDeviceID != kAudioObjectUnknown {
            if let proc = ioProcID {
                _ = AudioDeviceStop(aggregateDeviceID, proc)
                _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, proc)
                ioProcID = nil
            }
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }
        if processTapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(processTapID)
            processTapID = kAudioObjectUnknown
        }
    }

    private nonisolated static func audioProcessObjectID(for pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutablePID = pid
        var processObj: AudioObjectID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &mutablePID,
            &size,
            &processObj
        )
        guard status == noErr, processObj != kAudioObjectUnknown else { return nil }
        return processObj
    }

    private nonisolated static func readCFStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfString)
        guard status == noErr, let retained = cfString?.takeRetainedValue() else { return nil }
        return retained as String
    }

    // MARK: - ScreenCaptureKit Fallback & Video Capture

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }

        if outputType == .screen {
            handleVideoBuffer(sampleBuffer)
            return
        }

        guard outputType == .audio,
              let formatDescription = sampleBuffer.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            return
        }

        var neededSize = 0
        var status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &neededSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: nil
        )
        guard status == noErr, neededSize > 0 else { return }

        var blockBuffer: CMBlockBuffer?
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: neededSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { storage.deallocate() }

        let audioBufferList = storage.bindMemory(to: AudioBufferList.self, capacity: 1)
        status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferList,
            bufferListSize: neededSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return }

        let channels = max(1, Int(asbd.pointee.mChannelsPerFrame))
        let sampleRate = asbd.pointee.mSampleRate
        let formatFlags = asbd.pointee.mFormatFlags
        let bytesPerSample = max(1, Int(asbd.pointee.mBitsPerChannel / 8))
        let isFloat = (formatFlags & kAudioFormatFlagIsFloat != 0) && bytesPerSample == MemoryLayout<Float>.size
        let isInt16 = (formatFlags & kAudioFormatFlagIsSignedInteger != 0) && bytesPerSample == MemoryLayout<Int16>.size

        if isFloat || isInt16 {
            let pcm = downsampler.convertAudioBufferList(
                audioBufferList,
                sourceSampleRate: sampleRate,
                channels: channels,
                isFloat: isFloat,
                isSignedInt16: isInt16
            )
            chunker.append(pcm)
        } else {
            reportFormatStatusIfNeeded(flags: formatFlags, bits: asbd.pointee.mBitsPerChannel)
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStatus?("Screen capture stopped: \(error.localizedDescription)")
    }

    private nonisolated func handleVideoBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard capturesVideoFrames, let onVideoFrame else { return }
        let now = Date()
        guard now.timeIntervalSince(lastVideoFrameAt) >= 1.0 else { return }
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastVideoFrameAt = now

        var cgImage: CGImage?
        let vtStatus = VTCreateCGImageFromCVPixelBuffer(imageBuffer, options: nil, imageOut: &cgImage)
        if vtStatus != noErr || cgImage == nil {
            let ciImage = CIImage(cvImageBuffer: imageBuffer)
            let extent = ciImage.extent
            guard extent.width > 0, extent.height > 0 else { return }
            let ctx = fallbackCIContext ?? {
                let created = CIContext(options: [.useSoftwareRenderer: false])
                fallbackCIContext = created
                return created
            }()
            cgImage = ctx.createCGImage(ciImage, from: extent)
        }
        guard let cgImage else { return }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.65]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return }
        onVideoFrame(data as Data)
    }

    private nonisolated func reportFormatStatusIfNeeded(flags: AudioFormatFlags, bits: UInt32) {
        let now = Date()
        guard now.timeIntervalSince(lastFormatStatusAt) >= 2 else { return }
        lastFormatStatusAt = now
        onStatus?("Unsupported screen audio format: flags \(flags), bits \(bits)")
    }
}

enum ScreenAudioCaptureError: LocalizedError {
    case noDisplay
    case processTapFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .noDisplay: "No display is available for screen audio capture"
        case .processTapFailed(let status): "CoreAudio process tap failed with status \(status)"
        }
    }
}
