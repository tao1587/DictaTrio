import Accelerate
import AVFoundation

final class PCM16Chunker {
    private let lock = NSLock()
    nonisolated(unsafe) private var pending = Data()
    nonisolated(unsafe) private var readOffset = 0
    private let chunkSize: Int
    private let onChunk: @Sendable (Data) -> Void
    nonisolated(unsafe) private var dictationSink: (@Sendable (Data) -> Void)?

    init(chunkSize: Int = 3_200, onChunk: @escaping @Sendable (Data) -> Void) {
        self.chunkSize = max(320, chunkSize)
        self.onChunk = onChunk
        pending.reserveCapacity(self.chunkSize * 4)
    }

    nonisolated func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        pending.append(data)
        var chunksToEmit: [Data] = []
        let sink = dictationSink ?? onChunk
        while pending.count - readOffset >= chunkSize {
            let start = pending.startIndex.advanced(by: readOffset)
            let end = start.advanced(by: chunkSize)
            chunksToEmit.append(Data(pending[start..<end]))
            readOffset += chunkSize
        }
        if readOffset == pending.count {
            pending.removeAll(keepingCapacity: true)
            readOffset = 0
        } else if readOffset >= 32_768 && readOffset * 2 >= pending.count {
            pending.removeSubrange(pending.startIndex..<pending.startIndex.advanced(by: readOffset))
            readOffset = 0
        }
        lock.unlock()

        for chunk in chunksToEmit {
            sink(chunk)
        }
    }

    nonisolated func reset(flush: Bool = false) {
        lock.lock()
        var tail: Data?
        let sink = dictationSink ?? onChunk
        if flush && readOffset < pending.count {
            tail = Data(pending[pending.startIndex.advanced(by: readOffset)...])
        }
        pending.removeAll(keepingCapacity: true)
        readOffset = 0
        lock.unlock()

        if let tail { sink(tail) }
    }

    /// Change destinations between audio callbacks. A partial packet must never straddle modes.
    nonisolated func routeDictation(to sink: (@Sendable (Data) -> Void)?, flush: Bool = false) {
        lock.lock()
        var tail: Data?
        let previousDictationSink = dictationSink
        if flush && readOffset < pending.count {
            tail = Data(pending[pending.startIndex.advanced(by: readOffset)...])
        }
        dictationSink = sink
        pending.removeAll(keepingCapacity: true)
        readOffset = 0
        lock.unlock()

        if let tail { previousDictationSink?(tail) }
    }
}

/// High-performance Accelerate/vDSP anti-aliased FIR downsampler to 16 kHz mono Int16 PCM.
final class PCM16Downsampler {
    private let targetSampleRate: Double = 16_000
    private nonisolated static let filterTaps = 15

    private let lock = NSLock()
    nonisolated(unsafe) private var cachedRate: Double = 0
    nonisolated(unsafe) private var firKernel: [Float] = []
    nonisolated(unsafe) private var history = [Float](repeating: 0, count: filterTaps - 1)
    nonisolated(unsafe) private var monoScratch: [Float] = []
    nonisolated(unsafe) private var paddedScratch: [Float] = []
    nonisolated(unsafe) private var filteredScratch: [Float] = []
    nonisolated(unsafe) private var outFloatScratch: [Float] = []
    nonisolated(unsafe) private var outInt16Scratch: [Int16] = []
    nonisolated(unsafe) private var indicesScratch: [Float] = []

    nonisolated static func calculateRMS(pcm16Data data: Data) -> Float {
        let count = data.count / MemoryLayout<Int16>.size
        guard count > 0 else { return 0 }
        return data.withUnsafeBytes { raw -> Float in
            guard let int16Ptr = raw.bindMemory(to: Int16.self).baseAddress else { return 0 }
            var floats = [Float](repeating: 0, count: count)
            vDSP_vflt16(int16Ptr, 1, &floats, 1, vDSP_Length(count))
            var rms: Float = 0
            vDSP_rmsqv(floats, 1, &rms, vDSP_Length(count))
            return min(max(rms / 32_767.0, 0.0), 1.0)
        }
    }

    nonisolated func resetFilterState() {
        lock.lock()
        defer { lock.unlock() }
        for i in 0..<history.count { history[i] = 0 }
    }

    nonisolated func convert(buffer: AVAudioPCMBuffer) -> Data {
        guard let channels = buffer.floatChannelData else { return Data() }
        let channelCount = Int(buffer.format.channelCount)
        let frameCount = Int(buffer.frameLength)
        guard channelCount > 0, frameCount > 0 else { return Data() }

        lock.lock()
        defer { lock.unlock() }
        ensureMonoCapacity(frameCount)
        if channelCount == 1 {
            monoScratch.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.update(from: channels[0], count: frameCount)
            }
        } else {
            // Vectorized channel sum + average
            monoScratch.withUnsafeMutableBufferPointer { dst in
                let dstPtr = dst.baseAddress!
                dstPtr.update(from: channels[0], count: frameCount)
                for ch in 1..<channelCount {
                    vDSP_vadd(dstPtr, 1, channels[ch], 1, dstPtr, 1, vDSP_Length(frameCount))
                }
                var invChannels = 1.0 / Float(channelCount)
                vDSP_vsmul(dstPtr, 1, &invChannels, dstPtr, 1, vDSP_Length(frameCount))
            }
        }
        return convertMonoScratchLocked(frameCount: frameCount, sourceSampleRate: buffer.format.sampleRate)
    }

    /// Directly downmixes & resamples an AudioBufferList (planar or interleaved Float32 / Int16) without intermediate array copies.
    nonisolated func convertAudioBufferList(
        _ audioBufferList: UnsafePointer<AudioBufferList>,
        sourceSampleRate: Double,
        channels: Int,
        isFloat: Bool,
        isSignedInt16: Bool
    ) -> Data {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))
        guard !buffers.isEmpty, channels > 0, sourceSampleRate > 0 else { return Data() }

        lock.lock()
        defer { lock.unlock() }

        if isFloat {
            if buffers.count == 1, let raw = buffers[0].mData {
                let sampleCount = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
                let frameCount = sampleCount / channels
                guard frameCount > 0 else { return Data() }
                let ptr = raw.bindMemory(to: Float.self, capacity: sampleCount)
                downmixInterleavedFloatLocked(ptr, frameCount: frameCount, channels: channels)
                return convertMonoScratchLocked(frameCount: frameCount, sourceSampleRate: sourceSampleRate)
            } else {
                let frameCount = buffers.map { Int($0.mDataByteSize) / MemoryLayout<Float>.size }.min() ?? 0
                guard frameCount > 0 else { return Data() }
                ensureMonoCapacity(frameCount)
                var validChannels = 0
                monoScratch.withUnsafeMutableBufferPointer { dst in
                    let dstPtr = dst.baseAddress!
                    for buf in buffers {
                        guard let raw = buf.mData else { continue }
                        let src = raw.bindMemory(to: Float.self, capacity: frameCount)
                        if validChannels == 0 {
                            dstPtr.update(from: src, count: frameCount)
                        } else {
                            vDSP_vadd(dstPtr, 1, src, 1, dstPtr, 1, vDSP_Length(frameCount))
                        }
                        validChannels += 1
                    }
                    if validChannels > 1 {
                        var inv = 1.0 / Float(validChannels)
                        vDSP_vsmul(dstPtr, 1, &inv, dstPtr, 1, vDSP_Length(frameCount))
                    }
                }
                guard validChannels > 0 else { return Data() }
                return convertMonoScratchLocked(frameCount: frameCount, sourceSampleRate: sourceSampleRate)
            }
        } else if isSignedInt16 {
            let scale = 1.0 / Float(Int16.max)
            if buffers.count == 1, let raw = buffers[0].mData {
                let sampleCount = Int(buffers[0].mDataByteSize) / MemoryLayout<Int16>.size
                let frameCount = sampleCount / channels
                guard frameCount > 0 else { return Data() }
                let ptr = raw.bindMemory(to: Int16.self, capacity: sampleCount)
                ensureMonoCapacity(frameCount)
                if channels == 1 {
                    vDSP_vflt16(ptr, 1, &monoScratch, 1, vDSP_Length(frameCount))
                    var s = scale
                    vDSP_vsmul(monoScratch, 1, &s, &monoScratch, 1, vDSP_Length(frameCount))
                } else {
                    var chBuf = [Float](repeating: 0, count: frameCount)
                    vDSP_vflt16(ptr, vDSP_Stride(channels), &monoScratch, 1, vDSP_Length(frameCount))
                    for ch in 1..<channels {
                        vDSP_vflt16(ptr.advanced(by: ch), vDSP_Stride(channels), &chBuf, 1, vDSP_Length(frameCount))
                        vDSP_vadd(monoScratch, 1, chBuf, 1, &monoScratch, 1, vDSP_Length(frameCount))
                    }
                    var s = scale / Float(channels)
                    vDSP_vsmul(monoScratch, 1, &s, &monoScratch, 1, vDSP_Length(frameCount))
                }
                return convertMonoScratchLocked(frameCount: frameCount, sourceSampleRate: sourceSampleRate)
            } else {
                let frameCount = buffers.map { Int($0.mDataByteSize) / MemoryLayout<Int16>.size }.min() ?? 0
                guard frameCount > 0 else { return Data() }
                ensureMonoCapacity(frameCount)
                var chBuf = [Float](repeating: 0, count: frameCount)
                var validChannels = 0
                for buf in buffers {
                    guard let raw = buf.mData else { continue }
                    let src = raw.bindMemory(to: Int16.self, capacity: frameCount)
                    if validChannels == 0 {
                        vDSP_vflt16(src, 1, &monoScratch, 1, vDSP_Length(frameCount))
                    } else {
                        vDSP_vflt16(src, 1, &chBuf, 1, vDSP_Length(frameCount))
                        vDSP_vadd(monoScratch, 1, chBuf, 1, &monoScratch, 1, vDSP_Length(frameCount))
                    }
                    validChannels += 1
                }
                guard validChannels > 0 else { return Data() }
                var s = scale / Float(validChannels)
                vDSP_vsmul(monoScratch, 1, &s, &monoScratch, 1, vDSP_Length(frameCount))
                return convertMonoScratchLocked(frameCount: frameCount, sourceSampleRate: sourceSampleRate)
            }
        }

        return Data()
    }

    nonisolated func convertInterleavedFloat32(_ samples: [Float], sourceSampleRate: Double, channels: Int) -> Data {
        guard channels > 0 else { return Data() }
        let frames = samples.count / channels
        guard frames > 0 else { return Data() }
        lock.lock()
        defer { lock.unlock() }
        samples.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            downmixInterleavedFloatLocked(ptr, frameCount: frames, channels: channels)
        }
        return convertMonoScratchLocked(frameCount: frames, sourceSampleRate: sourceSampleRate)
    }

    nonisolated func convertInt16PCM(_ samples: [Int16], sourceSampleRate: Double, channels: Int) -> Data {
        guard channels > 0 else { return Data() }
        let frames = samples.count / channels
        guard frames > 0 else { return Data() }
        lock.lock()
        defer { lock.unlock() }
        ensureMonoCapacity(frames)
        let scale = 1.0 / Float(Int16.max)
        samples.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            if channels == 1 {
                vDSP_vflt16(ptr, 1, &monoScratch, 1, vDSP_Length(frames))
                var s = scale
                vDSP_vsmul(monoScratch, 1, &s, &monoScratch, 1, vDSP_Length(frames))
            } else {
                var chBuf = [Float](repeating: 0, count: frames)
                vDSP_vflt16(ptr, vDSP_Stride(channels), &monoScratch, 1, vDSP_Length(frames))
                for ch in 1..<channels {
                    vDSP_vflt16(ptr.advanced(by: ch), vDSP_Stride(channels), &chBuf, 1, vDSP_Length(frames))
                    vDSP_vadd(monoScratch, 1, chBuf, 1, &monoScratch, 1, vDSP_Length(frames))
                }
                var s = scale / Float(channels)
                vDSP_vsmul(monoScratch, 1, &s, &monoScratch, 1, vDSP_Length(frames))
            }
        }
        return convertMonoScratchLocked(frameCount: frames, sourceSampleRate: sourceSampleRate)
    }

    private nonisolated func downmixInterleavedFloatLocked(_ ptr: UnsafePointer<Float>, frameCount: Int, channels: Int) {
        ensureMonoCapacity(frameCount)
        monoScratch.withUnsafeMutableBufferPointer { dst in
            let dstPtr = dst.baseAddress!
            if channels == 1 {
                dstPtr.update(from: ptr, count: frameCount)
            } else if channels == 2 {
                // Strided vDSP_vadd + scale directly from interleaved stereo
                vDSP_vadd(ptr, 2, ptr.advanced(by: 1), 2, dstPtr, 1, vDSP_Length(frameCount))
                var half: Float = 0.5
                vDSP_vsmul(dstPtr, 1, &half, dstPtr, 1, vDSP_Length(frameCount))
            } else {
                var zero: Float = 0
                vDSP_vfill(&zero, dstPtr, 1, vDSP_Length(frameCount))
                for ch in 0..<channels {
                    vDSP_vadd(dstPtr, 1, ptr.advanced(by: ch), vDSP_Stride(channels), dstPtr, 1, vDSP_Length(frameCount))
                }
                var inv = 1.0 / Float(channels)
                vDSP_vsmul(dstPtr, 1, &inv, dstPtr, 1, vDSP_Length(frameCount))
            }
        }
    }

    private nonisolated func ensureMonoCapacity(_ frameCount: Int) {
        if monoScratch.count < frameCount {
            monoScratch = [Float](repeating: 0, count: max(frameCount, 4096))
        }
    }

    private nonisolated func ensureKernelLocked(for sourceSampleRate: Double) {
        guard abs(cachedRate - sourceSampleRate) > 0.5 || firKernel.count != Self.filterTaps else { return }
        cachedRate = sourceSampleRate
        let taps = Self.filterTaps
        let half = taps / 2
        // Windowed-sinc low-pass filter with cutoff at 0.44 * targetRate / sourceRate (eliminates aliasing >8 kHz)
        let fc = min(0.44 * targetSampleRate / sourceSampleRate, 0.45)
        var kernel = [Float](repeating: 0, count: taps)
        var sum: Float = 0
        for i in 0..<taps {
            let n = Double(i - half)
            let sinc: Double = (i == half) ? (2.0 * fc) : (sin(2.0 * .pi * fc * n) / (.pi * n))
            let hann = 0.5 * (1.0 - cos(2.0 * .pi * Double(i) / Double(taps - 1)))
            let val = Float(sinc * hann)
            kernel[i] = val
            sum += val
        }
        if sum > 0 {
            var inv = 1.0 / sum
            vDSP_vsmul(kernel, 1, &inv, &kernel, 1, vDSP_Length(taps))
        }
        firKernel = kernel
        for i in 0..<history.count { history[i] = 0 }
    }

    private nonisolated func convertMonoScratchLocked(frameCount: Int, sourceSampleRate: Double) -> Data {
        guard frameCount > 0, sourceSampleRate > 0 else { return Data() }

        let ratio = targetSampleRate / sourceSampleRate
        let outputCount: Int

        if abs(sourceSampleRate - targetSampleRate) < 1.0 {
            // Native 16 kHz fast path: no resampling required
            outputCount = frameCount
            if outFloatScratch.count < outputCount { outFloatScratch = [Float](repeating: 0, count: max(outputCount, 1024)) }
            outFloatScratch.withUnsafeMutableBufferPointer { dst in
                monoScratch.withUnsafeBufferPointer { src in
                    dst.baseAddress!.update(from: src.baseAddress!, count: outputCount)
                }
            }
        } else {
            ensureKernelLocked(for: sourceSampleRate)
            let padLen = Self.filterTaps - 1
            let paddedCount = padLen + frameCount
            if paddedScratch.count < paddedCount {
                paddedScratch = [Float](repeating: 0, count: max(paddedCount, 4096))
            }
            // Prepend previous buffer tail for click-free continuous FIR filtering
            paddedScratch.withUnsafeMutableBufferPointer { dst in
                let dstBase = dst.baseAddress!
                history.withUnsafeBufferPointer { h in
                    dstBase.update(from: h.baseAddress!, count: padLen)
                }
                monoScratch.withUnsafeBufferPointer { src in
                    dstBase.advanced(by: padLen).update(from: src.baseAddress!, count: frameCount)
                }
                // Save new tail for next buffer
                let tailStart = paddedCount - padLen
                history.withUnsafeMutableBufferPointer { h in
                    h.baseAddress!.update(from: dstBase.advanced(by: tailStart), count: padLen)
                }
            }

            let exactDecimation = sourceSampleRate / targetSampleRate
            let intFactor = Int(exactDecimation.rounded())
            if intFactor >= 2 && abs(exactDecimation - Double(intFactor)) < 1e-4 {
                // Fast exact integer decimation (e.g., 48 kHz -> 16 kHz = 3x, 32 kHz -> 16 kHz = 2x, 96 kHz -> 16 kHz = 6x)
                outputCount = max(1, frameCount / intFactor)
                if outFloatScratch.count < outputCount {
                    outFloatScratch = [Float](repeating: 0, count: max(outputCount, 1024))
                }
                vDSP_desamp(
                    paddedScratch,
                    vDSP_Stride(intFactor),
                    firKernel,
                    &outFloatScratch,
                    vDSP_Length(outputCount),
                    vDSP_Length(Self.filterTaps)
                )
            } else {
                // General rate conversion (e.g. 44.1 kHz -> 16 kHz): anti-aliasing FIR + vectorized linear interpolation
                if filteredScratch.count < frameCount {
                    filteredScratch = [Float](repeating: 0, count: max(frameCount, 4096))
                }
                vDSP_conv(
                    paddedScratch,
                    1,
                    firKernel,
                    1,
                    &filteredScratch,
                    1,
                    vDSP_Length(frameCount),
                    vDSP_Length(Self.filterTaps)
                )
                outputCount = max(1, Int(Double(frameCount) * ratio))
                if outFloatScratch.count < outputCount {
                    outFloatScratch = [Float](repeating: 0, count: max(outputCount, 1024))
                }
                if indicesScratch.count < outputCount {
                    indicesScratch = [Float](repeating: 0, count: max(outputCount, 1024))
                }
                var startIdx: Float = 0
                var step = Float(1.0 / ratio)
                vDSP_vramp(&startIdx, &step, &indicesScratch, 1, vDSP_Length(outputCount))
                var maxIdx = Float(max(0, frameCount - 1))
                var minIdx: Float = 0
                vDSP_vclip(indicesScratch, 1, &minIdx, &maxIdx, &indicesScratch, 1, vDSP_Length(outputCount))
                vDSP_vlint(filteredScratch, indicesScratch, 1, &outFloatScratch, 1, vDSP_Length(outputCount), vDSP_Length(frameCount))
            }
        }

        // Clamp [-1, 1], scale to Int16 range, convert with SIMD vDSP_vfix16
        if outInt16Scratch.count < outputCount {
            outInt16Scratch = [Int16](repeating: 0, count: max(outputCount, 1024))
        }
        var lo: Float = -1.0
        var hi: Float = 1.0
        var scale = Float(Int16.max)
        vDSP_vclip(outFloatScratch, 1, &lo, &hi, &outFloatScratch, 1, vDSP_Length(outputCount))
        vDSP_vsmul(outFloatScratch, 1, &scale, &outFloatScratch, 1, vDSP_Length(outputCount))
        vDSP_vfix16(outFloatScratch, 1, &outInt16Scratch, 1, vDSP_Length(outputCount))

        return outInt16Scratch.withUnsafeBytes { raw in
            Data(bytes: raw.baseAddress!, count: outputCount * MemoryLayout<Int16>.size)
        }
    }
}
