import Foundation
import CoreGraphics
import Testing
@testable import DictaTrio

@MainActor
struct DictaTrioTests {

    @Test func smartConcatHandlesCJKAndLatin() {
        #expect(AppState.smartConcat("你好", "世界") == "你好世界")
        #expect(AppState.smartConcat("Hello", "world") == "Hello world")
        #expect(AppState.smartConcat("Hello", ", world!") == "Hello, world!")
        #expect(AppState.smartConcat("Gemini", "模型") == "Gemini模型")
        #expect(AppState.smartConcat("模型", "Gemini") == "模型Gemini")
    }

    @Test func gemini4LiveModelIdentifiersAndLanguageCodes() {
        #expect(LiveSessionMode.translate.defaultModelID == "gemini-4-live-translate")
        #expect(LiveSessionMode.translate.fallbackModelIDs.contains("gemini-3.5-live-translate-preview"))
        #expect(LiveSessionMode.conversation.defaultModelID == "gemini-4-live")
        #expect(TranslationLanguage.normalizeCode("zh") == "zh-Hans")
        #expect(TranslationLanguage.normalizeCode("zh-CN") == "zh-Hans")
        #expect(TranslationLanguage.normalizeCode("zh-TW") == "zh-Hant")
        #expect(LiveThinkingLevel.minimal.apiValue == nil)
        #expect(LiveThinkingLevel.low.apiValue == "LOW")
        #expect(LiveThinkingLevel.medium.apiValue == "MEDIUM")
        #expect(LiveThinkingLevel.high.apiValue == "HIGH")
    }

    @Test func legacySettingsDecodeSafely() throws {
        let legacyJSON = """
        {
          "activeProvider": "gemini",
          "apiKey": "test-key",
          "targetLanguageCode": "zh",
          "userPrompt": "Translate naturally.",
          "audioSource": "screen",
          "backgroundOpacity": 0.7,
          "echoTargetLanguage": true,
          "audioPlayerVolume": 0.8,
          "audioPlayerMuted": false,
          "subtitleFontSize": 26,
          "subtitleFontName": "System",
          "subtitleIsBold": true,
          "subtitleIsItalic": false,
          "subtitleIsUnderline": false,
          "subtitleColor": { "red": 1, "green": 1, "blue": 1, "alpha": 1 }
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.apiKey == "test-key")
        #expect(decoded.targetLanguageCode == "zh-Hans")
        #expect(decoded.sessionMode == .translate)
        #expect(decoded.subtitleDisplayMode == .bilingual)
        #expect(decoded.visibleSubtitleLines == 1)
        #expect(decoded.autoHideOnSilence == true)
        #expect(decoded.autoHideSilenceSeconds == 15)
        #expect(decoded.alwaysOnTop == true)
        #expect(decoded.edgeSnapEnabled == true)
        #expect(decoded.translateModelID == "gemini-4-live-translate")
        #expect(decoded.liveChatModelID == "gemini-4-live")
    }

    @Test func exportSubtitlesSupportsOriginalTranslatedAndBilingual() {
        let items = [
            SubtitleRenderItem(id: "1", original: "Hello everyone.", translated: "大家好。", isDraft: false),
            SubtitleRenderItem(id: "2", original: "Welcome to Gemini Live.", translated: "欢迎体验 Gemini Live。", isDraft: true)
        ]

        #expect(AppState.formatSubtitlesForExport(items, mode: .originalOnly) == "Hello everyone.\nWelcome to Gemini Live.")
        #expect(AppState.formatSubtitlesForExport(items, mode: .translatedOnly) == "大家好。\n欢迎体验 Gemini Live。")
        #expect(
            AppState.formatSubtitlesForExport(items, mode: .bilingual)
                == "Hello everyone.\n大家好。\n\nWelcome to Gemini Live.\n欢迎体验 Gemini Live。"
        )
    }

    @Test func errorDiagnosisIdentifiesAPIKeyAndPermissions() {
        let keyErr = AppState.diagnoseError("API key not valid. Please pass a valid API key.")
        #expect(keyErr.action == .openAPIKeySettings)
        #expect(keyErr.title.contains("API Key"))

        let quotaErr = AppState.diagnoseError("HTTP Error 429: RESOURCE_EXHAUSTED")
        #expect(quotaErr.action == .openAPIKeySettings)

        let screenErr = AppState.diagnoseError("Screen capture stopped: The user declined TCCs for application")
        #expect(screenErr.action == .openScreenRecordingPrivacy)

        let netErr = AppState.diagnoseError("The request timed out.")
        #expect(netErr.action == .openAPIKeySettings)
    }

    @Test func clauseSplittingPreventsLongSubtitleWalls() {
        let longChinese = "我们今天来聊一下这个实时翻译工具是如何把英文播客流式转换成清晰流畅的双语字幕的，然后我们再看一看滚动效果"
        let resZH = AppState.splitSubtitles(from: longChinese, splitLongClauses: true)
        #expect(resZH.completed.count == 1)
        #expect(resZH.completed[0].hasSuffix("，"))
        #expect(resZH.remainder == "然后我们再看一看滚动效果")

        let shortClause = "你好，世界"
        let resShort = AppState.splitSubtitles(from: shortClause, splitLongClauses: true)
        #expect(resShort.completed.isEmpty)
        #expect(resShort.remainder == "你好，世界")
    }

    @Test func fillerWordAndStutterCleanerWorksSafely() {
        let noisyEN = "Um, they have this really cool library. Um uh shout out to Oscar where you're you're uh testing the the runner."
        let cleanEN = SubtitleTextCleaner.clean(noisyEN, isDraft: false)
        #expect(cleanEN == "They have this really cool library. Shout out to Oscar where you're testing the runner.")

        // Must preserve real words starting with "um"/"uh" and valid grammar ("had had")
        let safeEN = "The umbrella had had a great design."
        #expect(SubtitleTextCleaner.clean(safeEN, isDraft: false) == safeEN)

        // Draft mode must not clip trailing partial word "um"
        #expect(SubtitleTextCleaner.clean("Look at the um", isDraft: true) == "Look at the um")

        let noisyZH = "呃，我们今天其实其实讲一下，嗯，这个这个实时翻译。"
        let cleanZH = SubtitleTextCleaner.clean(noisyZH, isDraft: false)
        #expect(cleanZH == "我们今天其实讲一下，这个实时翻译。")
    }

    @MainActor
    @Test func captionWindowVisibilityIsPurelyStateDriven() async {
        let state = AppState()
        #expect(state.isSessionActive == false)
        #expect(state.shouldShowCaptionWindow == false)
        await state.stop()
        #expect(state.isSessionActive == false)
        #expect(state.shouldShowCaptionWindow == false)
    }

    @Test func dictationSettingsDefaultsAndVocabularyParsing() {
        var settings = AppSettings()
        #expect(settings.dictationEnabled == true)
        #expect(settings.dictationModelID == "gemini-transcribe-live-1")
        #expect(settings.dictationHotkey == .rightOption)
        #expect(settings.dictationTriggerStyle == .hybrid)
        #expect(settings.dictationMode == .smart)
        #expect(settings.dictationMode.apiValue == "SMART")
        #expect(DictationTranscriptionMode.verbatim.apiValue == "VERBATIM")

        settings.dictationCustomVocabulary = "Gemini, DictaTrio，SwiftUI\nKubernetes、Gemini"
        #expect(settings.dictationVocabularyList == ["Gemini", "DictaTrio", "SwiftUI", "Kubernetes"])
    }

    @Test func migrationUpgradesOnceAndPreservesLaterChoices() throws {
        for flag in ["", #","dictationTypelessMigratedV1":false"#] {
            let legacy = #"{"dictationAutoEditSelectedText":true,"dictationTriggerStyle":"toggle","dictationHUDPosition":"bottomCenter"\#(flag)}"#
            var settings = try JSONDecoder().decode(AppSettings.self, from: Data(legacy.utf8))
            #expect(settings.dictationTypelessMigratedV1)
            #expect(settings.dictationTriggerStyle == .hybrid)
            #expect(settings.dictationHUDPosition == .nearCursor)
            #expect(settings.dictationEditHotkey == .controlOptionSpace)
            #expect(!settings.dictationTemporaryInputSource)
            #expect(settings.dictationPrewarmConnection)
            #expect(settings.dictationContextPolishMode == .smartByApp)
            #expect(settings.dictationOutputLanguage.isEmpty)
            settings.dictationTriggerStyle = .pushToTalk
            settings.dictationHUDPosition = .bottomCenter
            settings.dictationEditHotkey = .rightCommand
            settings.dictationTemporaryInputSource = true
            settings.dictationPrewarmConnection = false
            settings.dictationContextPolishMode = .off
            settings.dictationOutputLanguage = "English"
            let saved = try JSONEncoder().encode(settings)
            #expect(try JSONDecoder().decode(AppSettings.self, from: saved) == settings)
        }
    }

    @Test func duplicateEditKeyIsIgnored() {
        var settings = AppSettings()
        settings.dictationHotkey = .rightCommand
        settings.dictationEditHotkey = .rightCommand
        #expect(settings.effectiveEditHotkey == .none)
        settings.dictationHotkey = .optionSpace
        #expect(settings.effectiveEditHotkey == .rightCommand)
        settings.dictationEditHotkey = .optionSpace
        #expect(settings.effectiveEditHotkey == .none)
    }

    @Test func hybridLocksBelowThresholdAndNextPressFinishes() {
        var machine = HybridGestureMachine()
        #expect(machine.press(at: 4, style: .hybrid) == .start)
        #expect(machine.release(at: 4.259) == .lock)
        #expect(machine.isHandsFreeLocked)
        #expect(machine.press(at: 9, style: .hybrid) == .finish)
        #expect(!machine.isHandsFreeLocked)
        #expect(machine.release(at: 9.1) == .none)
        #expect(machine.press(at: 10, style: .hybrid) == .start)
        #expect(machine.release(at: 10.26) == .finish)
        #expect(machine.press(at: 11, style: .hybrid) == .start)
        #expect(machine.release(at: 15) == .finish)
    }

    @Test func hybridHUDAndLegacyGestures() {
        var machine = HybridGestureMachine()
        #expect(machine.press(at: 1, style: .hybrid) == .start)
        #expect(machine.cancel() == .cancel)
        #expect(machine.release(at: 1.5) == .none)
        #expect(machine.press(at: 2, style: .hybrid) == .start)
        #expect(machine.release(at: 2.1) == .lock)
        #expect(machine.finish() == .finish)
        #expect(machine.press(at: 3, style: .pushToTalk) == .start)
        #expect(machine.release(at: 3.05) == .finish)
        #expect(machine.press(at: 4, style: .toggle) == .start)
        #expect(machine.release(at: 8) == .none)
        #expect(machine.press(at: 9, style: .toggle) == .finish)
    }

    @Test func dictionaryBoundariesMixedScriptsAndLiteralTargets() {
        let dictionary = DictionaryRuleParser("Gemini,dicta trio -> DictaTrio；我的邮箱 => a@b.com\nAI助手 → AI Agent; x -> $1, Gemini")
        #expect(dictionary.vocabularyTerms == ["Gemini", "DictaTrio", "a@b.com", "AI Agent", "$1"])
        #expect(dictionary.replacementRules.count == 4)
        #expect(dictionary.applyingReplacements(to: "请用DICTA TRIO发到我的邮箱和ai助手。x!") == "请用DictaTrio发到a@b.com和AI Agent。$1!")
        let protected = "odicta trio dicta trios dicta trio_2 _x X9 2x"
        #expect(dictionary.applyingReplacements(to: protected) == protected)
    }

    @Test func dictionaryDoesNotCascadeAndLimitsBiasTerms() {
        let dictionary = DictionaryRuleParser("a -> b; b -> c; a b -> d; a -> e; ->x; y->")
        #expect(dictionary.applyingReplacements(to: "a b a b. a! b") == "d d. b! c")
        let many = (0..<1_005).map(String.init).joined(separator: ",")
        #expect(DictionaryRuleParser(many).vocabularyTerms.count == 1_000)
    }

    @Test func appCategoriesRecognizeBundleIDsAndLocalizedNames() {
        #expect(FocusedContextInspector.classify(bundleID: "com.tinyspeck.slackmacgap", appName: "") == .chatIM)
        #expect(FocusedContextInspector.classify(bundleID: nil, appName: "微信") == .chatIM)
        #expect(FocusedContextInspector.classify(bundleID: "com.microsoft.Word", appName: "") == .emailDoc)
        #expect(FocusedContextInspector.classify(bundleID: "com.apple.dt.Xcode", appName: "") == .codeIDE)
        #expect(FocusedContextInspector.classify(bundleID: "com.apple.Terminal", appName: "") == .codeIDE)
        #expect(FocusedContextInspector.classify(bundleID: "com.google.Chrome.beta", appName: "") == .browser)
        #expect(FocusedContextInspector.classify(bundleID: "com.example.Other", appName: "Other") == .general)
    }

    @Test func quartzConversionRejectsMissingAndOffscreenCarets() {
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: -1200, y: 200, width: 1200, height: 900)]
        func convert(_ rect: CGRect) -> CGRect? {
            FocusedContextInspector.appKitCaretRect(rect, primaryHeight: 900, screens: screens)
        }
        #expect(convert(CGRect(x: -50, y: -120, width: 0, height: 18)) == CGRect(x: -50, y: 1002, width: 1, height: 18))
        #expect(convert(.zero) == nil)
        #expect(convert(CGRect(x: 1600, y: 74, width: 2, height: 20)) == nil)
    }

    @Test func pillPlacementClampsFlipsAndFallsBack() {
        let bounds = CGRect(x: -1200, y: 200, width: 1200, height: 900)
        func frame(_ caret: CGRect?) -> CGRect {
            DictationHUDController.pillFrame(size: CGSize(width: 400, height: 60), caret: caret, visibleFrame: bounds)
        }
        let above = frame(CGRect(x: -1198, y: 400, width: 1, height: 16))
        #expect(above.minY == 426 && above.minX == -1188)
        let below = frame(CGRect(x: -3, y: 1060, width: 1, height: 18))
        #expect(below.maxY == 1050 && below.maxX == -12)
        #expect(frame(nil).midX == bounds.midX && frame(nil).minY == 226)
    }

    @Test func setupDisablesAutomaticVADAndTruncatesAtScalarBoundary() throws {
        let prefix = String(repeating: "中", count: 21_845)
        let config = GeminiTranscribeClient.Config(apiKey: "", modelID: "gemini-transcribe-live-1", mode: .smart,
                                                  languageHint: "zh-CN", customVocabulary: ["DictaTrio"], sourceText: prefix + "🚀x")
        let setup = try #require(config.setupPayload["setup"] as? [String: Any])
        let realtime = try #require(setup["realtimeInputConfig"] as? [String: [String: Bool]])
        #expect(realtime["automaticActivityDetection"]?["disabled"] == true)
        let transcription = try #require(setup["inputAudioTranscription"] as? [String: Any])
        let source = try #require(transcription["sourceText"] as? String)
        #expect(source.utf8.count == 65_535)
        #expect(source == prefix)
        #expect(transcription["customVocabulary"] as? [String] == ["DictaTrio"])
        #expect(transcription["languageCodes"] as? [String] == ["zh-CN"])
        #expect(JSONSerialization.isValidJSONObject(config.setupPayload))
    }

    @Test func setupOmitsSourceWithoutSmartSelection() throws {
        for mode in DictationTranscriptionMode.allCases {
            let config = GeminiTranscribeClient.Config(apiKey: "", modelID: "models/test", mode: mode,
                                                      sourceText: mode == .smart ? "" : "selection")
            let setup = try #require(config.setupPayload["setup"] as? [String: Any])
            let transcription = try #require(setup["inputAudioTranscription"] as? [String: Any])
            #expect(transcription["sourceText"] == nil)
            #expect(setup["model"] as? String == "models/test")
        }
    }

    @Test func voiceEditRequiresFinalInputAndTurnCompletionForDelete() {
        let client = GeminiTranscribeClient(config: .init(apiKey: "", modelID: "test", mode: .smart, sourceText: "abc"))
        defer { client.close() }
        client.handle(["serverContent": ["interimInputTranscription": ["text": "全部删掉"]]])
        #expect(!client.didReceiveFinalInputTranscription)
        client.handle(["serverContent": ["inputTranscription": ["text": ""], "generationComplete": true] as [String: Any]])
        #expect(client.didReceiveFinalInputTranscription)
        #expect(!client.didTurnComplete)
        client.handle(["serverContent": ["turnComplete": true]])
        #expect(client.didTurnComplete)
    }

    @Test func interactionsParserIgnoresThoughtsAndSupportsLegacyOutputs() {
        let json = """
        {"steps":[{"type":"user_input","content":[{"type":"text","text":"ignore"}]},
                  {"type":"model_output","content":[{"type":"thought","text":"ignore"},{"type":"text","text":"Hello "}]},
                  {"type":"model_output","content":[{"type":"text","text":"world!"}]}]}
        """
        #expect(DictationPostProcessor.parseResponse(Data(json.utf8)) == "Hello world!")
        let legacy = #"{"outputs":[{"type":"thought","text":"ignore"},{"type":"text","text":"ok"}]}"#
        #expect(DictationPostProcessor.parseResponse(Data(legacy.utf8)) == "ok")
        #expect(DictationPostProcessor.parseResponse(Data(#"{"steps":[]}"#.utf8)) == nil)
        #expect(DictationPostProcessor.parseResponse(Data("broken".utf8)) == nil)
    }

    @Test func polishSkipRulesKeepTranslationAvailable() {
        #expect(!DictationPostProcessor.shouldProcess("  简短文本  ", polishMode: .always, outputLanguage: "", isVoiceEdit: false))
        #expect(!DictationPostProcessor.shouldProcess("long text", polishMode: .off, outputLanguage: "", isVoiceEdit: false))
        #expect(!DictationPostProcessor.shouldProcess("long text", polishMode: .smartByApp, outputLanguage: "", isVoiceEdit: true))
        #expect(DictationPostProcessor.shouldProcess("long text", polishMode: .smartByApp, outputLanguage: "", isVoiceEdit: false))
        #expect(DictationPostProcessor.shouldProcess("你好", polishMode: .off, outputLanguage: "English", isVoiceEdit: true))
    }

    @Test func historyPersistsNewestTwentyAndClears() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "dictation_history.json")
        var history = DictationHistory(file: file)
        for i in 0...24 {
            history.add(.init(text: String(i), appName: "App", isVoiceEdit: i.isMultiple(of: 2)))
        }
        var reloaded = DictationHistory(file: file)
        #expect(reloaded.entries.count == 20)
        #expect(reloaded.entries.first?.text == "24")
        #expect(reloaded.entries.last?.text == "5")
        #expect(reloaded.entries.first?.isVoiceEdit == true)
        reloaded.clear()
        #expect(DictationHistory(file: file).entries.isEmpty)
    }

    @Test func queuedAudioDrainsInOrderIncludingPartialTail() async {
        let (stream, input) = AsyncStream<Data>.makeStream()
        let chunker = PCM16Chunker { input.yield($0) }
        let first = Data(repeating: 1, count: 3200)
        let second = Data(repeating: 2, count: 3200)
        let tail = Data(repeating: 3, count: 412)
        chunker.append(first + second + tail)
        chunker.reset(flush: true)
        input.finish()
        var chunks: [Data] = []
        for await data in stream { chunks.append(data) }
        #expect(chunks == [first, second, tail])
    }

    @Test func interactionsFallbackUsesRequestedProtocolAndPreservesFailures() async {
        let session = InteractionsStub.session()
        defer { session.invalidateAndCancel() }
        for input in ["retry400", "retry404", "error500", "empty"] {
            let result = await DictationPostProcessor.process(input, settings: AppSettings(), category: .codeIDE,
                                                             isVoiceEdit: false, session: session)
            #expect(result == (input.hasPrefix("retry") ? "fallback worked" : input))
        }
    }

    @Test func interactionsTimeoutReturnsDictionaryText() async {
        let session = InteractionsStub.session()
        defer { session.invalidateAndCancel() }
        let text = DictionaryRuleParser("dicta trio -> DictaTrio").applyingReplacements(to: "dicta trio deadline")
        let start = ContinuousClock.now
        let result = await DictationPostProcessor.process(text, settings: AppSettings(), category: .codeIDE,
                                                         isVoiceEdit: false, session: session)
        let elapsed = start.duration(to: .now)
        #expect(result == "DictaTrio deadline")
        #expect(elapsed >= .seconds(2) && elapsed < .seconds(3.2))
    }
}

/// Intercept all traffic for the injected ephemeral session, including stalled requests.
private final class InteractionsStub: URLProtocol {
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [InteractionsStub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                guard count > 0 else { break }
                data.append(contentsOf: bytes.prefix(count))
            }
        }
        guard let url = request.url, url.absoluteString == "https://generativelanguage.googleapis.com/v1beta/interactions",
              request.httpMethod == "POST", request.value(forHTTPHeaderField: "Api-Revision") == "2026-05-20",
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = body["model"] as? String, let input = body["input"] as? String,
              body["store"] as? Bool == false, let generation = body["generation_config"] as? [String: Any],
              generation["temperature"] as? Double == 0.1, generation["thinking_level"] as? String == "minimal"
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if input.hasSuffix("deadline") { return }
        let status: Int
        switch (model, input) {
        case ("gemini-3.5-flash-lite", "retry400"): status = 400
        case ("gemini-3.5-flash-lite", "retry404"): status = 404
        case ("gemini-3.5-flash-lite", "empty"): status = 200
        case ("gemini-helium", _): status = 200
        default: status = 500
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        let success = #"{"steps":[{"type":"model_output","content":[{"type":"text","text":"fallback worked"}]}]}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((input == "empty" ? "{}" : success).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
