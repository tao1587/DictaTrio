import Accelerate
import AppKit
import Darwin
import Foundation
import Testing
@testable import DictaTrio

@MainActor
struct PerformanceOptimizationTests {

    // MARK: - 1. ByteTrie Dictionary vs Reference ICU Regex Equivalence

    /// Reference implementation matching the original ICU regex behavior for equivalence testing.
    private static func referenceRegexApply(rules: [DictionaryRuleParser.ReplacementRule], to text: String) -> String {
        let sorted = rules.sorted { $0.spoken.count > $1.spoken.count }
        guard !sorted.isEmpty, !text.isEmpty else { return text }
        let pattern = sorted.map { rule in
            let body = NSRegularExpression.escapedPattern(for: rule.spoken)
            return rule.spoken.utf8.allSatisfy { $0 < 128 }
                ? "(?<![a-zA-Z0-9_])\(body)(?![a-zA-Z0-9_])" : body
        }.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let replacements = Dictionary(uniqueKeysWithValues: sorted.map { ($0.spoken.lowercased(), $0.replacement) })
        let source = text as NSString
        var output = text
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            guard let swiftRange = Range(match.range, in: output),
                  let replacement = replacements[source.substring(with: match.range).lowercased()] else { continue }
            output.replaceSubrange(swiftRange, with: replacement)
        }
        return output
    }

    @Test func byteTrieMatchesReferenceRegexAcrossASCIIAndCJKAndOverlaps() {
        let vocab = """
        dicta trio -> DictaTrio
        dicta trio pro -> DictaTrio Pro
        api -> API
        api key -> API_KEY
        gemini -> Gemini
        我的邮箱 => dev@example.com
        AI助手 → AI Agent
        c++ -> C++
        x -> $1\\0
        a -> b
        b -> c
        a b -> d
        swift_ui -> SwiftUI
        """
        let parser = DictionaryRuleParser(vocab)
        let samples = [
            "Please open DICTA TRIO PRO and dicta trio with an api key for my api.",
            "请用dicta trio和我的邮箱发给ai助手，谈谈c++和gemini。",
            "odicta trio dicta trios _api api_2 api9 9api swift_ui_2 _swift_ui x9 2x",
            "a b a b. a! b? x! C++ c++ API_KEY api key",
            "emoji🚀dicta trio🎉我的邮箱🙂x",
            "",
            "no matches here at all 12345"
        ]
        for sample in samples {
            let fast = parser.applyingReplacements(to: sample)
            let ref = Self.referenceRegexApply(rules: parser.replacementRules, to: sample)
            #expect(fast == ref, "Mismatch for sample: \(sample)")
        }
    }

    @Test func dictionaryHandlesNonASCIICasedUnicodeFallbackCorrectly() {
        let parser = DictionaryRuleParser("café -> Coffee Shop; naïve -> Simple")
        #expect(parser.applyingReplacements(to: "At the CAFÉ, a NAÏVE plan.") == "At the Coffee Shop, a Simple plan.")
        #expect(DictionaryRuleParser.cached("café -> Coffee Shop").replacementRules.count == 1)
    }

    @Test func byteTrieFuzzEquivalenceOn200RandomTexts() {
        var rng = SplitMix64(seed: 0x2026_1229)
        let tokens = [
            "dicta", "trio", "pro", "api", "key", "gemini", "swift", "ai", "x", "a", "b",
            "我的", "邮箱", "助手", " ", ",", ".", "!", "_", "9", "🙂", "\n", "DICTA", "API", "Pro"
        ]
        let vocab = """
        dicta trio -> DictaTrio
        dicta trio pro -> DictaTrio Pro
        api -> API
        api key -> APIKey
        gemini -> Gemini
        我的邮箱 -> mail@test.com
        ai -> AI
        x -> $1
        a b -> D
        a -> B
        b -> C
        """
        let parser = DictionaryRuleParser(vocab)
        for _ in 0..<200 {
            let len = Int(rng.next() % 28) + 1
            var s = ""
            for _ in 0..<len {
                s += tokens[Int(rng.next() % UInt64(tokens.count))]
            }
            let fast = parser.applyingReplacements(to: s)
            let ref = Self.referenceRegexApply(rules: parser.replacementRules, to: s)
            #expect(fast == ref)
        }
    }

    // MARK: - 2. O(1) Pure Audio Frame Detector Soundness (Zero False Positives)

    @Test func pureAudioOnlyFrameDetectorHasZeroFalsePositives() {
        let audioB64 = Data(repeating: 0x5A, count: 4_800).base64EncodedString()

        // Valid pure audio-only frames (compact, pretty-printed, reversed inlineData keys, escaped slash)
        let compact = #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"\#(audioB64)"}}]}}}"#
        let reversed = #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"data":"\#(audioB64)","mimeType":"audio\/pcm;rate=24000"}}]}}}"#
        let pretty = """
        {
          "serverContent" : {
            "modelTurn" : {
              "parts" : [
                {
                  "inlineData" : {
                    "mimeType" : "audio/pcm;rate=24000",
                    "data" : "\(audioB64)"
                  }
                }
              ]
            }
          }
        }
        """
        #expect(GeminiLiveTranslateClient.isPureAudioOnlyFrame(Data(compact.utf8)))
        #expect(GeminiLiveTranslateClient.isPureAudioOnlyFrame(Data(reversed.utf8)))
        #expect(GeminiLiveTranslateClient.isPureAudioOnlyFrame(Data(pretty.utf8)))

        // Adversarial negative frames — EVERY SINGLE ONE MUST RETURN FALSE
        let negatives = [
            // Has outputTranscription alongside audio
            #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"\#(audioB64)"}}]},"outputTranscription":{"text":"你好"}}}"#,
            // Has inputTranscription alongside audio
            #"{"serverContent":{"inputTranscription":{"text":"hello"},"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"\#(audioB64)"}}]}}}"#,
            // Has turnComplete alongside audio
            #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"\#(audioB64)"}}]},"turnComplete":true}}"#,
            // Has interrupted alongside audio
            #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"\#(audioB64)"}}]},"interrupted":true}}"#,
            // Has text part
            #"{"serverContent":{"modelTurn":{"parts":[{"text":"hi"}]}}}"#,
            // Has two parts (audio + text)
            #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"\#(audioB64)"}},{"text":"hi"}]}}}"#,
            // Non-audio inlineData (image)
            #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"image/jpeg","data":"\#(audioB64)"}}]}}}"#,
            // Top-level sibling field (sessionResumptionUpdate / goAway / usageMetadata)
            #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"\#(audioB64)"}}]}},"goAway":{"timeLeft":"5s"}}"#,
            // Extra field inside part (thought: true)
            #"{"serverContent":{"modelTurn":{"parts":[{"thought":true,"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"\#(audioB64)"}}]}}}"#,
            // Extra field inside modelTurn (role)
            #"{"serverContent":{"modelTurn":{"role":"model","parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"\#(audioB64)"}}]}}}"#,
            // Pure text / control frames
            #"{"setupComplete":{}}"#,
            #"{"error":{"message":"bad"}}"#,
            #"{"sessionResumptionUpdate":{"newHandle":"abc","resumable":true}}"#,
            // Truncated/corrupt
            String(compact.dropLast(5))
        ]
        for neg in negatives {
            #expect(!GeminiLiveTranslateClient.isPureAudioOnlyFrame(Data(neg.utf8)), "False positive on: \(neg.prefix(120))")
        }
    }

    // MARK: - 3. Incremental CaptionScrollTextView Equivalence

    @Test func incrementalCaptionTextStorageMatchesFullRebuildExactly() {
        var settings = AppSettings()
        let coordinator = CaptionScrollTextView.Coordinator()
        let storage = NSTextStorage()

        func verify(_ items: [SubtitleRenderItem], styleChanged: Bool = false) {
            let key = CaptionScrollTextView.StyleKey(settings)
            coordinator.applyUpdate(items: items, styleKey: key, styleChanged: styleChanged, to: storage)
            let expected = NSTextStorage(attributedString: CaptionScrollTextView.buildAttributedSubtitles(items: items, settings: settings))
            #expect(storage.string == expected.string)
            // Verify attributes at every paragraph boundary (after matching NSTextStorage fixAttributes)
            if expected.length > 0 {
                var pos = 0
                while pos < expected.length {
                    var effRange = NSRange()
                    let expAttrs = expected.attributes(at: pos, effectiveRange: &effRange)
                    let actAttrs = storage.attributes(at: pos, effectiveRange: nil)
                    #expect((actAttrs[.font] as? NSFont) == (expAttrs[.font] as? NSFont))
                    #expect((actAttrs[.foregroundColor] as? NSColor) == (expAttrs[.foregroundColor] as? NSColor))
                    pos = max(pos + 1, effRange.location + effRange.length)
                }
            }
        }

        // 1. Empty -> first draft -> streaming draft growth -> commit + next draft
        var items: [SubtitleRenderItem] = []
        verify(items)
        items = [SubtitleRenderItem(id: "draft", original: "Hel", translated: "你", isDraft: true)]
        verify(items)
        items = [SubtitleRenderItem(id: "draft", original: "Hello world", translated: "你好世界", isDraft: true)]
        verify(items)

        // 2. Grow to 505 lines with occasional empty items, then slide window (front-trim)
        items = []
        for i in 0..<500 {
            let isEmptyCase = (i % 40 == 0)
            items.append(SubtitleRenderItem(
                id: "line-\(i)",
                original: isEmptyCase ? "" : "Orig \(i)",
                translated: isEmptyCase ? "" : "译文 \(i)",
                isDraft: false
            ))
        }
        items.append(SubtitleRenderItem(id: "draft", original: "Streaming", translated: "正在流式", isDraft: true))
        verify(items)

        // Mutate only trailing draft 5 times
        for step in 1...5 {
            items[items.count - 1] = SubtitleRenderItem(
                id: "draft",
                original: "Streaming \(step)",
                translated: "正在流式输出 \(step)",
                isDraft: true
            )
            verify(items)
        }

        // Front-trim by 1, then by 3 (simulating 500-line cap eviction)
        items.removeFirst(1)
        items.insert(SubtitleRenderItem(id: "line-500", original: "Orig 500", translated: "译文 500", isDraft: false), at: items.count - 1)
        verify(items)

        items.removeFirst(3)
        items.insert(SubtitleRenderItem(id: "line-501", original: "Orig 501", translated: "译文 501", isDraft: false), at: items.count - 1)
        verify(items)

        // Style change across display modes
        for mode in SubtitleDisplayMode.allCases {
            settings.subtitleDisplayMode = mode
            verify(items, styleChanged: true)
        }

        // Clear all
        verify([])
    }

    // MARK: - 4. Accelerate/vDSP FIR Anti-Aliasing Downsampler & SIMD RMS

    @Test func firDownsamplerPreservesPassbandAndAttenuatesAliasing() {
        let downsampler = PCM16Downsampler()
        let frames = 4_800 // 100 ms

        func rmsOfResampledSine(freqHz: Double, rate: Double) -> Float {
            downsampler.resetFilterState()
            var stereo = [Float](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                let s = Float(sin(2.0 * .pi * freqHz * Double(i) / rate)) * 0.8
                stereo[i * 2] = s
                stereo[i * 2 + 1] = s
            }
            let pcm = downsampler.convertInterleavedFloat32(stereo, sourceSampleRate: rate, channels: 2)
            // Skip first 32 samples (filter warmup)
            let steady = pcm.dropFirst(64)
            return PCM16Downsampler.calculateRMS(pcm16Data: Data(steady))
        }

        // 48 kHz -> 16 kHz (exact integer vDSP_desamp path)
        let passband48 = rmsOfResampledSine(freqHz: 1_000, rate: 48_000)
        let alias48 = rmsOfResampledSine(freqHz: 15_000, rate: 48_000) // Above 8 kHz Nyquist
        let rejectionDB48 = 20.0 * log10(Double(passband48 / max(alias48, 1e-6)))
        #expect(passband48 > 0.45 && passband48 < 0.65)
        #expect(rejectionDB48 > 25.0, "Expected >25 dB alias attenuation at 15 kHz, got \(rejectionDB48) dB")

        // 44.1 kHz -> 16 kHz (general vDSP_conv + vDSP_vlint path)
        let passband44 = rmsOfResampledSine(freqHz: 1_000, rate: 44_100)
        let alias44 = rmsOfResampledSine(freqHz: 14_000, rate: 44_100)
        let rejectionDB44 = 20.0 * log10(Double(passband44 / max(alias44, 1e-6)))
        #expect(passband44 > 0.45 && passband44 < 0.65)
        #expect(rejectionDB44 > 25.0, "Expected >25 dB alias attenuation at 14 kHz (44.1k), got \(rejectionDB44) dB")

        // SIMD RMS matches scalar reference
        var samples = [Int16](repeating: 0, count: 640)
        for i in 0..<samples.count {
            samples[i] = Int16(sin(Double(i) * 0.17) * 20_000)
        }
        let pcmData = samples.withUnsafeBytes { Data($0) }
        let simdRMS = PCM16Downsampler.calculateRMS(pcm16Data: pcmData)
        let scalarSum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        let scalarRMS = Float(min(sqrt(scalarSum / Double(samples.count)) / 32_767.0, 1.0))
        #expect(abs(simdRMS - scalarRMS) < 1e-4)
    }

    // MARK: - 5. SubtitleTextCleaner Cache Equivalence

    @Test func subtitleTextCleanerCacheMatchesUncached() {
        let samples = [
            "Um, hello world. Uh, testing the the cache.",
            "呃，这个这个其实挺快的，嗯。",
            "Look at the um",
            "The umbrella had had a great design."
        ]
        for s in samples {
            for draft in [false, true] {
                let first = SubtitleTextCleaner.clean(s, isDraft: draft)
                let second = SubtitleTextCleaner.clean(s, isDraft: draft)
                let ref = SubtitleTextCleaner.cleanUncached(s, isDraft: draft)
                #expect(first == ref)
                #expect(second == ref)
            }
        }
    }

    // MARK: - 6. Persistent VoiceBridge Framed Multi-Request Roundtrip

    @Test func persistentVoiceBridgeHandlesMultipleSequentialRequests() async throws {
        var sockets: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        defer { sockets.forEach { close($0) } }
        try #require(VoiceBridge.configure(sockets[0]) && VoiceBridge.configure(sockets[1]))

        let id1 = UUID()
        let id2 = UUID()
        let req1 = VoiceBridge.Request(pid: 42, id: nil, text: nil)
        let req2 = VoiceBridge.Request(pid: 42, id: id1, text: "持久连接多轮传输测试🙂")
        let req3 = VoiceBridge.Request(pid: 99, id: id2, text: "reject-me")

        let server = Task.detached { [fd = sockets[1]] () -> [VoiceBridge.Request] in
            var received: [VoiceBridge.Request] = []
            for idx in 0..<3 {
                var magic: UInt8 = 0
                guard recv(fd, &magic, 1, 0) == 1, magic == VoiceBridge.persistentMagic,
                      let body = VoiceBridge.receivePersistentBodyAfterMagic(fd),
                      let req = try? JSONDecoder().decode(VoiceBridge.Request.self, from: body) else { break }
                received.append(req)
                let reply: Data? = (idx == 0) ? Data(id1.uuidString.utf8) : (idx == 1 ? Data(id1.uuidString.utf8) : nil)
                guard VoiceBridge.sendPersistentReply(reply, fd: fd) else { break }
            }
            return received
        }

        let enc1 = try JSONEncoder().encode(req1)
        let enc2 = try JSONEncoder().encode(req2)
        let enc3 = try JSONEncoder().encode(req3)

        #expect(VoiceBridge.sendPersistentRequest(enc1, fd: sockets[0]))
        let r1 = VoiceBridge.receivePersistentReply(sockets[0])
        #expect(r1.ok && r1.payload.flatMap { String(data: $0, encoding: .utf8) } == id1.uuidString)

        #expect(VoiceBridge.sendPersistentRequest(enc2, fd: sockets[0]))
        let r2 = VoiceBridge.receivePersistentReply(sockets[0])
        #expect(r2.ok && r2.payload.flatMap { String(data: $0, encoding: .utf8) } == id1.uuidString)

        #expect(VoiceBridge.sendPersistentRequest(enc3, fd: sockets[0]))
        let r3 = VoiceBridge.receivePersistentReply(sockets[0])
        #expect(r3.ok && r3.payload == nil)

        let served = await server.value
        #expect(served.count == 3)
        #expect(served[1].text == "持久连接多轮传输测试🙂")
    }

    // MARK: - 7. Context-Aware SMART Polish Gate & VERBATIM Recycle Guardrails

    @Test func smartGeneralShortUtteranceSkipsSecondHopWhilePreservingQualityCases() {
        // Short single-paragraph general utterance in SMART mode -> skips redundant 2nd LLM hop
        #expect(!DictationPostProcessor.shouldProcess(
            "今天下午三点我们开会讨论性能方案。",
            polishMode: .smartByApp, outputLanguage: "", isVoiceEdit: false,
            transcriptionMode: .smart, category: .general
        ))

        // Long utterance (>60 chars) in general -> keeps polish
        let longText = String(repeating: "这是一段比较长的多句说明内容用于测试自动分段与润色效果，", count: 3)
        #expect(DictationPostProcessor.shouldProcess(
            longText,
            polishMode: .smartByApp, outputLanguage: "", isVoiceEdit: false,
            transcriptionMode: .smart, category: .general
        ))

        // List cue in general -> keeps polish
        #expect(DictationPostProcessor.shouldProcess(
            "第一点先优化词典，第二点优化音频。",
            polishMode: .smartByApp, outputLanguage: "", isVoiceEdit: false,
            transcriptionMode: .smart, category: .general
        ))

        // App-specific categories (chatIM / codeIDE / emailDoc / browser) -> keeps app-aware styling
        for cat: AppContextCategory in [.chatIM, .codeIDE, .emailDoc, .browser] {
            #expect(DictationPostProcessor.shouldProcess(
                "今天下午三点开会。",
                polishMode: .smartByApp, outputLanguage: "", isVoiceEdit: false,
                transcriptionMode: .smart, category: cat
            ))
        }

        // VERBATIM mode, .always polish, or cross-language translation -> keeps polish
        #expect(DictationPostProcessor.shouldProcess(
            "今天下午三点开会。",
            polishMode: .smartByApp, outputLanguage: "", isVoiceEdit: false,
            transcriptionMode: .verbatim, category: .general
        ))
        #expect(DictationPostProcessor.shouldProcess(
            "今天下午三点开会。",
            polishMode: .always, outputLanguage: "", isVoiceEdit: false,
            transcriptionMode: .smart, category: .general
        ))
        #expect(DictationPostProcessor.shouldProcess(
            "你好",
            polishMode: .smartByApp, outputLanguage: "English", isVoiceEdit: false,
            transcriptionMode: .smart, category: .general
        ))
    }

    @Test func transcribeClientNeverRecyclesSmartModeOrVoiceEdit() {
        let smartClient = GeminiTranscribeClient(config: .init(apiKey: "", modelID: "test", mode: .smart))
        #expect(!smartClient.resetForNextVerbatimTurn())
        let editClient = GeminiTranscribeClient(config: .init(apiKey: "", modelID: "test", mode: .verbatim, sourceText: "abc"))
        #expect(!editClient.resetForNextVerbatimTurn())
        let unreadyVerbatim = GeminiTranscribeClient(config: .init(apiKey: "", modelID: "test", mode: .verbatim))
        #expect(!unreadyVerbatim.resetForNextVerbatimTurn())
    }

    @Test func makeBeforeBreakSettingsClassificationAndP2Defaults() throws {
        let base = AppSettings()
        var langChanged = base
        langChanged.targetLanguageCode = "en"
        #expect(!langChanged.requiresCaptureRestart(comparedTo: base))
        #expect(langChanged.restartDebounceMilliseconds(comparedTo: base) == 0)

        var promptChanged = base
        promptChanged.userPrompt = "Technical terms."
        #expect(!promptChanged.requiresCaptureRestart(comparedTo: base))
        #expect(promptChanged.restartDebounceMilliseconds(comparedTo: base) == 250)

        var sourceChanged = base
        sourceChanged.audioSource = .microphone
        #expect(sourceChanged.requiresCaptureRestart(comparedTo: base))

        // P2 fields decode cleanly from legacy JSON
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(decoded.dictationOnDevicePreview == true)
        #expect(decoded.dictationLocalFastMode == false)
        #expect(LiveSessionMode.conversation.fallbackModelIDs.contains("gemini-live-1"))
    }
}

private struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
}
