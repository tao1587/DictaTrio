import AppKit
import AVFoundation
import Combine
import Foundation
import os

enum DictationPhase: Equatable {
    case idle, recording, finalizing, polishing
    case done(String), warning(String), error(String)

    var isVisible: Bool { self != .idle }
    var isActive: Bool { self == .recording || self == .finalizing || self == .polishing }
}

struct DictationHistoryEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    let text: String
    let appName: String
    let isVoiceEdit: Bool
}

enum DictationOutput: Equatable {
    case text(String, remainder: String)
    case deleteSelection, noSpeech, incompleteEdit

    init(client: GeminiTranscribeClient, completed: Bool, final: String, interim: String) {
        if let source = client.config.editSource {
            guard completed, client.hasCompletedTranscript else {
                self = .incompleteEdit
                return
            }
            // Silence can return the original selection. Leave its formatting and history intact.
            if final == source.sent && !client.didReceiveSpeech {
                self = .noSpeech
            } else if final.isEmpty {
                self = .deleteSelection
            } else if final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self = .noSpeech
            } else {
                self = .text(final, remainder: source.remainder)
            }
        } else {
            let text = (client.didReceiveFinalInputTranscription ? final : interim)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self = text.isEmpty ? .noSpeech : .text(text, remainder: "")
        }
    }
}

struct DictationHistory {
    static let limit = 20
    let file: URL?
    private(set) var entries: [DictationHistoryEntry] = []

    init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([DictationHistoryEntry].self, from: data) {
            entries = Array(decoded.prefix(Self.limit))
        }
    }

    mutating func add(_ entry: DictationHistoryEntry) {
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast() }
        guard let file else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: .atomic)
        } catch {
            // Retain this session's entries in memory if storage is unavailable.
        }
    }

    mutating func clear() {
        entries.removeAll()
        if let file { try? FileManager.default.removeItem(at: file) }
    }
}

@MainActor
final class DictationController: ObservableObject {
    enum Destination {
        case inputField, practice, rewrite, chatDraft, clipboard
    }
    @Published private(set) var phase: DictationPhase = .idle {
        didSet {
            hotkeyManager.isDictationActive = phase.isActive
            appState?.syncAudioRoutingFlags()
        }
    }
    @Published private(set) var interimText = ""
    @Published private(set) var committedText = ""
    @Published private(set) var localPreviewText = ""
    /// Isolated high-frequency meter so 10–25 Hz audio levels never trigger full SwiftUI redraws.
    let audioMeter = AudioMeterStore()
    var audioLevel: Float { audioMeter.level }
    @Published private(set) var accessibilityTrusted = TextInjector.canPostKeys
    @Published private(set) var lastPasteIssue: String?
    @Published private(set) var isHandsFreeLocked = false
    @Published private(set) var context: FocusedContext?
    @Published private(set) var destination: Destination = .inputField
    var usesVoiceInput: Bool {
        voiceInputSelected || (voiceInputEnabled && appState?.settings.dictationTemporaryInputSource == true)
    }
    var isPracticing: Bool { destination == .practice }
    var isDraftingChat: Bool { destination == .chatDraft && phase.isActive }
    @Published var rewriteText = ""
    @Published private(set) var previousRewrite: String?
    @Published private(set) var voiceInputEnabled = VoiceInputSource.find() != nil
    @Published private(set) var voiceInputSelected = VoiceInputSource.selected
    @Published var practiceText = ""
    @Published private(set) var practiceIssue: String?
    @Published private(set) var microphoneReady = false
    @Published private(set) var streamReady = false
    @Published private var historyStore: DictationHistory

    private(set) var recordingStartedAt = Date()
    var history: [DictationHistoryEntry] { historyStore.entries }
    var lastDictatedText: String { history.first?.text ?? "" }
    var isVoiceEdit: Bool { context?.sourceText != nil }
    var displayPreviewText: String {
        if isVoiceEdit {
            if !interimText.isEmpty { return "指令：\(interimText)" }
            if !committedText.isEmpty { return committedText }
            if !localPreviewText.isEmpty { return "指令：\(localPreviewText)" }
            return ""
        }
        if !interimText.isEmpty {
            if client?.config.mode == .verbatim { return AppState.smartConcat(committedText, interimText) }
            return interimText
        }
        if !committedText.isEmpty { return committedText }
        return localPreviewText
    }

    private weak var appState: AppState?
    private let hotkeyManager: GlobalHotkeyManager
    private let signposter = OSSignposter(subsystem: "com.dotsdev.LiveBuddy", category: "Dictation")
    private var inputTurn: VoiceInputTurn?
    private var sourceSubscription: AnyCancellable?
    private var microphonesSubscription: AnyCancellable?
    private var gesture = HybridGestureMachine()
    private var settingsSubscription: AnyCancellable?
    private var microphoneCapture: MicrophoneCapture?
    private var preparedMicrophone: MicrophoneCapture?
    private weak var sharedMicrophone: MicrophoneCapture?
    private var localRecognizer: OnDeviceSpeechRecognizer?
    private var draftBeforeEdit = ""
    private var microphoneStart: Task<Void, Never>?
    private var audioInput: AsyncStream<Data>.Continuation?
    private var client: GeminiTranscribeClient?
    private var sessionTask: Task<Void, Never>?
    private var polishTask: Task<String, Never>?
    private var skipPolish = false
    private var dismissTask: Task<Void, Never>?
    private var activeID = UUID()
    private var standby: GeminiTranscribeClient?
    private var standbyTask: Task<Void, Never>?

    private static var runningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    convenience init(appState: AppState) {
        self.init(appState: appState, hotkeyManager: GlobalHotkeyManager())
    }

    init(appState: AppState, hotkeyManager: GlobalHotkeyManager) {
        self.appState = appState
        self.hotkeyManager = hotkeyManager
        let file = URL.applicationSupportDirectory.appending(path: "LiveBuddy/dictation_history.json")
        historyStore = DictationHistory(file: Self.runningTests ? nil : file)
        appState.dictation = self
        hotkeyManager.onPress = { [weak self] shortcut, time in
            self?.handlePress(shortcut, at: time)
        }
        hotkeyManager.onRelease = { [weak self] time in
            guard let self, self.phase == .recording else { return }
            switch self.gesture.release(at: time) {
            case .lock: self.isHandsFreeLocked = true
            case .finish: self.stopAndInject()
            default: break
            }
        }
        hotkeyManager.onCancel = { [weak self] in self?.cancelDictation() }
    }

    func clearHistory() { historyStore.clear() }

    func replaceRewrite(with value: String) {
        guard !phase.isActive, value != rewriteText else { return }
        previousRewrite = rewriteText
        rewriteText = value
    }

    func beginRewrite(edit: Bool) {
        guard let appState, !phase.isActive, !appState.isSwitchingMode,
              !edit || !rewriteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard appState.isProviderConfigured else { appState.openSettingsWindow(tab: .provider); return }
        _ = gesture.press(at: ProcessInfo.processInfo.systemUptime, style: .toggle)
        startRecording(settings: appState.settings, dedicatedEdit: edit, destination: .rewrite)
    }

    func refreshInputSource() {
        let enabled = VoiceInputSource.find() != nil
        let selected = VoiceInputSource.selected
        if enabled != voiceInputEnabled { voiceInputEnabled = enabled }
        if selected != voiceInputSelected { voiceInputSelected = selected }
    }

    func clearPractice() {
        if isPracticing { cancelDictation() }
        practiceIssue = nil
        practiceText = ""
    }

    func beginPractice(edit: Bool = false) {
        guard let appState, appState.settings.appMode == .dictation, !phase.isActive,
              !edit || !practiceText.isEmpty else { return }
        guard appState.isProviderConfigured else { appState.selectedSettingsTab = .provider; return }
        _ = gesture.press(at: ProcessInfo.processInfo.systemUptime, style: .toggle)
        startRecording(settings: appState.settings, dedicatedEdit: edit, destination: .practice)
    }

    func beginChatDraft(edit: Bool = false) {
        guard let appState, appState.settings.appMode == .conversation, !appState.isSwitchingMode,
              !phase.isActive, !edit || !appState.chatInputText.isEmpty else { return }
        guard appState.isProviderConfigured else { appState.openSettingsWindow(tab: .provider); return }
        _ = gesture.press(at: ProcessInfo.processInfo.systemUptime, style: .toggle)
        startRecording(settings: appState.settings, dedicatedEdit: edit, destination: .chatDraft)
    }

    func dictateToClipboard() {
        guard let appState, appState.settings.appMode == .dictation, !phase.isActive else { return }
        guard appState.isProviderConfigured else { appState.openSettingsWindow(tab: .provider); return }
        _ = gesture.press(at: ProcessInfo.processInfo.systemUptime, style: .toggle)
        startRecording(settings: appState.settings, dedicatedEdit: false, destination: .clipboard)
    }

    func rewriteForClipboard(_ source: String) {
        guard let appState, appState.settings.appMode != .dictation, !appState.isSwitchingMode,
              !phase.isActive, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard appState.isProviderConfigured else { appState.openSettingsWindow(tab: .provider); return }
        _ = gesture.press(at: ProcessInfo.processInfo.systemUptime, style: .toggle)
        startRecording(settings: appState.settings, dedicatedEdit: true, destination: .clipboard, source: source)
    }

    func leavePractice() {
        if isPracticing { cancelDictation() }
    }

    func startMonitoring() {
        guard settingsSubscription == nil, let appState, !Self.runningTests else { return }
        let notifications = DistributedNotificationCenter.default()
        sourceSubscription = notifications.publisher(for: VoiceInputSource.didChange)
            .merge(with: notifications.publisher(for: VoiceInputSource.enabledChanged))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshInputSource() }
        microphonesSubscription = appState.$availableMicrophones
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !self.phase.isActive else { return }
                self.preparedMicrophone?.invalidatePreparedEngine()
                if let settings = self.appState?.settings, settings.monitorsDictation, self.appState?.isRunning == false {
                    self.prepareMicrophoneIfNeeded(deviceUID: settings.selectedMicrophoneDeviceUID)
                }
            }
        settingsSubscription = appState.$settings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] settings in
                guard let self else { return }
                if !settings.monitorsDictation && self.destination == .inputField { self.cancelDictation() }
                self.hotkeyManager.configure(enabled: settings.monitorsDictation, primaryHotkey: settings.dictationHotkey,
                                             editHotkey: settings.effectiveEditHotkey)
                if settings.monitorsDictation && !self.phase.isActive && self.appState?.isRunning == false {
                    self.prepareMicrophoneIfNeeded(deviceUID: settings.selectedMicrophoneDeviceUID)
                } else if !settings.monitorsDictation && !self.phase.isActive {
                    self.preparedMicrophone?.invalidatePreparedEngine()
                    self.preparedMicrophone = nil
                }
                if let standby = self.standby,
                   !settings.monitorsDictation || !settings.dictationPrewarmConnection ||
                    standby.config != Self.config(settings, sourceText: nil) {
                    self.discardStandby()
                }
                if self.standby == nil && !self.phase.isActive &&
                   settings.monitorsDictation && settings.dictationPrewarmConnection &&
                   self.appState?.isProviderConfigured == true {
                    self.prewarmIfNeeded()
                }
            }
    }

    private func prepareMicrophoneIfNeeded(deviceUID: String?) {
        guard !Self.runningTests else { return }
        if preparedMicrophone == nil {
            preparedMicrophone = MicrophoneCapture(onAudioChunk: { _ in })
        }
        preparedMicrophone?.prepareIfAuthorized(selectedDeviceUID: deviceUID)
    }

    func refreshAccessibilityStatus() {
        refreshInputSource()
        let allowed = TextInjector.canPostKeys
        guard allowed != accessibilityTrusted else { return }
        accessibilityTrusted = allowed
        guard allowed, !phase.isActive, settingsSubscription != nil,
              let settings = appState?.settings, settings.monitorsDictation else { return }
        hotkeyManager.configure(enabled: false, primaryHotkey: settings.dictationHotkey, editHotkey: settings.effectiveEditHotkey)
        hotkeyManager.configure(enabled: true, primaryHotkey: settings.dictationHotkey, editHotkey: settings.effectiveEditHotkey)
    }

    func requestAccessibilityPermission() {
        _ = TextInjector.requestAccessibilityPrompt()
        refreshAccessibilityStatus()
        if !accessibilityTrusted { TextInjector.openAccessibilitySettings() }
    }

    private func handlePress(_ shortcut: GlobalHotkeyManager.Shortcut, at time: TimeInterval) {
        guard let appState, phase != .finalizing, phase != .polishing else { return }
        let settings = appState.settings
        guard settings.monitorsDictation else { return }
        let local = NSApp.isActive && NSApp.keyWindow?.canBecomeMain == true
        let chat = local && settings.appMode == .conversation && appState.chatInputFocused
        let editor = local && appState.selectedSettingsTab == .rewrite && !chat
        if shortcut == .edit && !phase.isActive && !editor && !chat {
            appState.openSettingsWindow(tab: .rewrite)
            return
        }
        switch gesture.press(at: time, style: settings.dictationTriggerStyle) {
        case .start:
            guard appState.isProviderConfigured else {
                complete(.error("请先配置 Gemini API Key"))
                appState.openSettingsWindow(tab: .provider)
                return
            }
            let practice = local && appState.selectedSettingsTab == .dictation && settings.appMode == .dictation
            startRecording(settings: settings, dedicatedEdit: shortcut == .edit,
                           destination: editor ? .rewrite : (practice ? .practice : (chat ? .chatDraft : .inputField)))
        case .finish: stopAndInject()
        default: break
        }
    }

    private func startRecording(settings: AppSettings, dedicatedEdit: Bool, destination: Destination,
                                source: String? = nil) {
        dismissTask?.cancel()
        let id = UUID()
        activeID = id
        skipPolish = false
        recordingStartedAt = Date()
        isHandsFreeLocked = gesture.isHandsFreeLocked
        interimText = ""
        committedText = ""
        localPreviewText = ""
        audioMeter.reset()
        self.destination = destination
        microphoneReady = false
        streamReady = false
        let target: FocusedContext
        switch destination {
        case .practice:
            practiceIssue = nil
            target = FocusedContext(pid: nil, appName: "DictaTrio", category: .general,
                                    sourceText: dedicatedEdit && !practiceText.isEmpty ? practiceText : nil)
        case .rewrite:
            draftBeforeEdit = rewriteText
            target = FocusedContext(pid: nil, appName: "DictaTrio 改写", category: .general,
                                    sourceText: dedicatedEdit && !draftBeforeEdit.isEmpty ? draftBeforeEdit : nil)
        case .chatDraft:
            draftBeforeEdit = appState?.chatInputText ?? ""
            target = FocusedContext(pid: nil, appName: "Live 对话草稿", category: .chatIM,
                                    sourceText: dedicatedEdit && !draftBeforeEdit.isEmpty ? draftBeforeEdit : nil)
        case .clipboard:
            let origin = source == nil ? "剪贴板" : (settings.appMode == .translate ? "字幕" : "对话")
            target = FocusedContext(pid: nil, appName: origin, category: .general, sourceText: source)
        case .inputField:
            target = FocusedContextInspector.frontmost()
        }
        context = target
        phase = .recording
        if destination != .inputField && dedicatedEdit && target.sourceText == nil {
            complete(.warning(isPracticing ? "先试说一句，再用改写键修改这段文字。" : "草稿为空，请先输入文字"))
            return
        }
        if !settings.monitorsDictation && !Self.runningTests { hotkeyManager.listenForCancelOnly() }

        // Prewarm HTTP/2 + TLS 1.3 for post-processing during speech so finalization pays 0 ms handshake.
        if settings.dictationContextPolishMode != .off || !settings.dictationOutputLanguage.isEmpty {
            DictationPostProcessor.prewarmConnection(apiKey: settings.apiKey)
        }

        // Yield directly from the audio callback. This single FIFO covers inspection, setup
        // and network backpressure. Finishing its producer drains every frame before activityEnd.
        let (audio, input) = AsyncStream<Data>.makeStream()
        audioInput = input
        let receive: @Sendable (Data) -> Void = { [weak self] pcm in
            input.yield(pcm)
            let level = PCM16Downsampler.calculateRMS(pcm16Data: pcm)
            Task { @MainActor [weak self] in
                guard let self, self.activeID == id, self.phase == .recording else { return }
                self.audioMeter.update(with: level, smoothing: 0.65)
            }
        }
        sharedMicrophone = appState?.routeLiveMicrophone(to: receive)
        var activeLocalFastMode = false
        var rawBufferSink: (@Sendable (AVAudioPCMBuffer) -> Void)?
        if sharedMicrophone != nil {
            microphoneReady = true
        } else {
            let canUseLocalFast = !Self.runningTests && settings.dictationLocalFastMode && !dedicatedEdit &&
                target.sourceText == nil && settings.dictationOutputLanguage.isEmpty &&
                OnDeviceSpeechRecognizer.isAuthorized &&
                OnDeviceSpeechRecognizer.supportsOnDevice(languageHint: settings.dictationLanguageHint)
            let wantsLocalPreview = !Self.runningTests && (canUseLocalFast || settings.dictationOnDevicePreview) &&
                OnDeviceSpeechRecognizer.isAuthorized &&
                OnDeviceSpeechRecognizer.supportsOnDevice(languageHint: settings.dictationLanguageHint)
            if wantsLocalPreview {
                let recognizer = OnDeviceSpeechRecognizer()
                let vocab = DictionaryRuleParser.cached(settings.dictationCustomVocabulary).vocabularyTerms
                if recognizer.start(languageHint: settings.dictationLanguageHint, contextualStrings: vocab, onPartial: { [weak self] text in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeID == id, self.phase == .recording else { return }
                        self.localPreviewText = text
                    }
                }) {
                    localRecognizer = recognizer
                    activeLocalFastMode = canUseLocalFast
                    rawBufferSink = { [weak recognizer] buffer in
                        recognizer?.append(buffer)
                    }
                }
            }

            let mic: MicrophoneCapture
            if let reusable = preparedMicrophone {
                reusable.updateSinks(onAudioChunk: receive, onRawBuffer: rawBufferSink)
                mic = reusable
            } else {
                let fresh = MicrophoneCapture(onAudioChunk: receive, onRawBuffer: rawBufferSink)
                if !Self.runningTests { preparedMicrophone = fresh }
                mic = fresh
            }
            microphoneCapture = mic
            let micInterval = signposter.beginInterval("MicStart")
            microphoneStart = Task { [weak self] in
                defer { self?.signposter.endInterval("MicStart", micInterval) }
                guard self?.activeID == id, self?.phase == .recording else { return }
                do {
                    try await mic.start(selectedDeviceUID: settings.selectedMicrophoneDeviceUID)
                    guard self?.activeID == id, self?.phase == .recording else { mic.stop(); return }
                    self?.microphoneReady = true
                } catch {
                    guard !Task.isCancelled, self?.activeID == id else { return }
                    self?.preparedMicrophone?.invalidatePreparedEngine()
                    self?.complete(.error("麦克风启动失败，请检查输入设备和麦克风权限"))
                }
            }
        }
        if destination == .inputField && settings.dictationAutoPaste && !Self.runningTests {
            inputTurn = VoiceInputTurn(pid: target.pid, temporarilySwitch: settings.dictationTemporaryInputSource)
            inputTurn?.beginPreparing()
        }
        let needsAXInspect = self.inputTurn == nil && destination == .inputField && settings.dictationAutoPaste
        let useLocalFast = activeLocalFastMode
        sessionTask = Task { [weak self] in
            guard let self, self.activeID == id else { return }
            // Run Accessibility inspection concurrently with stream connection (sourceText is never set by AX).
            let inspectTask: Task<FocusedContext, Never>? = needsAXInspect ? Task { [weak self] in
                let inspected = await FocusedContextInspector.inspect(target)
                await MainActor.run { [weak self] in
                    guard let self, self.activeID == id else { return }
                    self.context = inspected
                }
                return inspected
            } : nil

            if useLocalFast, let recognizer = self.localRecognizer {
                self.streamReady = true
                var bufferedAudio = Data()
                bufferedAudio.reserveCapacity(128 * 1024)
                let maxFallbackBytes = 2 * 1024 * 1024
                for await chunk in audio {
                    if Task.isCancelled { return }
                    if bufferedAudio.count + chunk.count <= maxFallbackBytes {
                        bufferedAudio.append(chunk)
                    }
                }
                guard self.activeID == id, self.phase == .finalizing else { return }
                let localText = await recognizer.finish(timeoutMs: 380)
                guard self.activeID == id else { return }
                self.localRecognizer = nil
                let inspected = await inspectTask?.value ?? target
                guard self.activeID == id else { return }
                if let localText, !localText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await self.finalize(.text(localText, remainder: ""), settings: settings, target: inspected, id: id, fromLocalFastMode: true)
                    return
                }
                // Automatic cloud fallback if on-device ANE returned empty for non-trivial speech.
                if bufferedAudio.count > 12_800, self.appState?.isProviderConfigured == true {
                    do {
                        let client = try await self.startTurn(settings, sourceText: target.sourceText, id: id)
                        guard self.activeID == id else { client.close(); return }
                        var offset = 0
                        while offset < bufferedAudio.count {
                            try Task.checkCancellation()
                            let end = min(offset + 3_200, bufferedAudio.count)
                            try await client.sendAudio(Data(bufferedAudio[offset..<end]))
                            offset = end
                        }
                        let completed = try await client.finishAudioTurn(timeoutSeconds: 2.8)
                        guard self.activeID == id else { return }
                        self.recycleOrCloseClient(client, completed: completed, settings: settings)
                        let output = DictationOutput(client: client, completed: completed,
                                                     final: self.committedText, interim: self.interimText)
                        await self.finalize(output, settings: settings, target: inspected, id: id)
                        return
                    } catch {
                        guard self.activeID == id else { return }
                        self.complete(.error("转录连接失败，请检查网络、模型和 API 设置"))
                        return
                    }
                }
                await self.finalize(.noSpeech, settings: settings, target: inspected, id: id, fromLocalFastMode: true)
                return
            }

            do {
                let connectInterval = self.signposter.beginInterval("StreamConnect")
                let client = try await self.startTurn(settings, sourceText: target.sourceText, id: id)
                self.signposter.endInterval("StreamConnect", connectInterval)
                guard self.activeID == id else { client.close(); return }
                self.streamReady = true
                for await chunk in audio {
                    try Task.checkCancellation()
                    try await client.sendAudio(chunk)
                }
                guard self.activeID == id, self.phase == .finalizing else { return }
                let finishInterval = self.signposter.beginInterval("FinishTurn")
                let completed = try await client.finishAudioTurn(timeoutSeconds: 2.8)
                self.signposter.endInterval("FinishTurn", finishInterval)
                guard self.activeID == id else { return }
                self.recycleOrCloseClient(client, completed: completed, settings: settings)
                let inspected = await inspectTask?.value ?? target
                guard self.activeID == id else { return }
                let output = DictationOutput(client: client, completed: completed,
                                             final: self.committedText, interim: self.interimText)
                await self.finalize(output, settings: settings, target: inspected, id: id)
            } catch {
                inspectTask?.cancel()
                guard self.activeID == id else { return }
                self.complete(.error("转录连接失败，请检查网络、模型和 API 设置"))
            }
        }
        refreshAccessibilityStatus()
        if settings.dictationPlaySoundEffects { NSSound(named: "Tink")?.play() }
    }

    func stopAndInject() {
        // A second confirmation during processing accepts the transcription as soon as
        // it is complete. Never substitute the spoken edit instruction for the result.
        if phase == .finalizing || phase == .polishing {
            skipPolish = true
            polishTask?.cancel()
            return
        }
        guard phase == .recording else { return }
        _ = gesture.finish()
        phase = .finalizing
        stopMicrophone(flush: true)
    }

    func cancelDictation() {
        guard phase.isActive else { return }
        _ = gesture.cancel()
        complete(.idle)
    }

    private func stopMicrophone(flush: Bool) {
        sharedMicrophone?.routeDictation(to: nil, flush: flush)
        sharedMicrophone = nil
        microphoneStart?.cancel()
        microphoneStart = nil
        microphoneCapture?.stop(flush: flush)
        microphoneCapture = nil
        audioInput?.finish()
        audioInput = nil
        audioMeter.reset()
    }

    private func recycleOrCloseClient(_ live: GeminiTranscribeClient, completed: Bool, settings: AppSettings) {
        if self.client === live { self.client = nil }
        // Only VERBATIM sessions without sourceText can be safely recycled; SMART accumulates across turns.
        if completed && !Self.runningTests && settings.monitorsDictation && settings.dictationPrewarmConnection &&
           live.resetForNextVerbatimTurn() {
            discardStandby()
            standby = live
            live.onError = { [weak self, weak live] in
                if self?.standby === live { self?.discardStandby() }
            }
            standbyTask = Task { [weak self, weak live] in
                try? await Task.sleep(for: .seconds(95))
                if let live, self?.standby === live { self?.discardStandby() }
            }
            return
        }
        live.close()
    }

    // MARK: - Transport

    private static func config(_ settings: AppSettings, sourceText: String?) -> GeminiTranscribeClient.Config {
        .init(apiKey: settings.apiKey, modelID: settings.dictationModelID,
              mode: sourceText == nil ? settings.dictationMode : .smart,
              languageHint: settings.dictationLanguageHint,
              customVocabulary: settings.dictationVocabularyList, sourceText: sourceText)
    }

    private func startTurn(_ settings: AppSettings, sourceText: String?, id: UUID) async throws -> GeminiTranscribeClient {
        var config = Self.config(settings, sourceText: sourceText)
        if let warm = standby, warm.config == config, warm.isReady, settings.dictationPrewarmConnection {
            standby = nil
            standbyTask?.cancel()
            standbyTask = nil
            client = warm
            warm.onError = nil
            do {
                try await warm.sendActivityStart()
                guard warm.isReady else { throw LiveTranslateError.notConnected }
                wireCallbacks(warm, id: id)
                return warm
            } catch {
                warm.close()
                try Task.checkCancellation()
            }
        }
        discardStandby()
        let models = [config.modelID] + AppSettings.dictationPresetModels.filter { $0 != config.modelID }
        for model in models {
            try Task.checkCancellation()
            config.modelID = model
            let attempt = GeminiTranscribeClient(config: config)
            client = attempt
            do {
                try await attempt.connect()
                try Task.checkCancellation()
                wireCallbacks(attempt, id: id)
                try await attempt.sendActivityStart()
                return attempt
            } catch {
                attempt.close()
                let reason = error.localizedDescription.lowercased()
                guard ["1008", "not found", "not supported", "unimplemented"].contains(where: reason.contains)
                else { throw error }
            }
        }
        throw LiveTranslateError.notConnected
    }

    private func wireCallbacks(_ live: GeminiTranscribeClient, id: UUID) {
        let mode = live.config.mode
        live.onInterimTranscript = { [weak self] text in
            guard let self, self.activeID == id, !text.isEmpty else { return }
            self.interimText = text
        }
        live.onFinalTranscript = { [weak self] text in
            guard let self, self.activeID == id else { return }
            self.committedText = mode == .smart ? text : AppState.smartConcat(self.committedText, text)
            if !self.isVoiceEdit { self.interimText = "" }
        }
        live.onError = { [weak self, weak live] in
            guard let self, self.activeID == id, self.client === live else { return }
            if self.phase == .recording { self.complete(.error("转录连接已中断")) }
        }
    }

    private func prewarmIfNeeded() {
        discardStandby()
        guard !Self.runningTests, let settings = appState?.settings,
              settings.monitorsDictation, settings.dictationPrewarmConnection else { return }
        let warm = GeminiTranscribeClient(config: Self.config(settings, sourceText: nil))
        standby = warm
        warm.onError = { [weak self, weak warm] in
            if self?.standby === warm { self?.discardStandby() }
        }
        standbyTask = Task { [weak self] in
            do {
                try await warm.connect()
                try await Task.sleep(for: .seconds(95))
            } catch {
                // Expiration and failed prewarms are silent. Never schedule retries.
            }
            if self?.standby === warm { self?.discardStandby() }
        }
    }

    private func discardStandby() {
        standbyTask?.cancel()
        standbyTask = nil
        standby?.close()
        standby = nil
    }

    // MARK: - Output

    private func finalize(_ output: DictationOutput, settings: AppSettings, target: FocusedContext, id: UUID,
                          fromLocalFastMode: Bool = false) async {
        let edit = target.sourceText != nil
        if standby == nil && !fromLocalFastMode {
            prewarmIfNeeded()
        }
        let transcript: String
        let remainder: String
        switch output {
        case .noSpeech:
            complete(.warning("未检测到有效语音"))
            return
        case .incompleteEdit:
            complete(.warning("未收到完整改写结果"))
            return
        case .deleteSelection:
            if isPracticing {
                practiceText = ""
                complete(.done("已清空试说内容"))
                return
            }
            complete(.warning("改写结果为空，已保留原文"))
            return
        case .text(let value, let suffix):
            transcript = value
            remainder = suffix
        }
        let dictionary = DictionaryRuleParser.cached(settings.dictationCustomVocabulary)
        let original = dictionary.applyingReplacements(to: transcript)
        var text = original
        let effectiveMode: DictationTranscriptionMode = edit ? .smart : settings.dictationMode
        let allowLocalPolish = !fromLocalFastMode || settings.dictationContextPolishMode == .always ||
            !settings.dictationOutputLanguage.isEmpty
        if !skipPolish && allowLocalPolish &&
           DictationPostProcessor.shouldProcess(original,
                                                polishMode: settings.dictationContextPolishMode,
                                                outputLanguage: settings.dictationOutputLanguage,
                                                isVoiceEdit: edit,
                                                transcriptionMode: effectiveMode,
                                                category: target.category) {
            phase = .polishing
            let polishInterval = signposter.beginInterval("Polish")
            let task = Task {
                await DictationPostProcessor.process(original, settings: settings, category: target.category, isVoiceEdit: edit)
            }
            polishTask = task
            let polished = await task.value
            signposter.endInterval("Polish", polishInterval)
            guard activeID == id else { return }
            polishTask = nil
            if !skipPolish { text = polished }
        }
        guard activeID == id else { return }
        text += remainder
        switch destination {
        case .practice:
            practiceText = text
            complete(.done("试说完成"))
            return
        case .rewrite:
            guard rewriteText == draftBeforeEdit else {
                complete(.warning("草稿已变化，已保留当前内容"))
                return
            }
            previousRewrite = rewriteText
            rewriteText = edit ? text : AppState.smartConcat(draftBeforeEdit, text)
            complete(.done(edit ? "已改写 · 可撤销" : "已添加到改写草稿"))
            return
        case .chatDraft:
            guard let appState, appState.settings.appMode == .conversation else { complete(.idle); return }
            guard appState.chatInputText == draftBeforeEdit else {
                TextInjector.copy(text)
                complete(.warning("草稿已变化 · 结果已复制"))
                return
            }
            appState.chatInputText = edit ? text : AppState.smartConcat(draftBeforeEdit, text)
            complete(.done("已填入草稿 · 按回车发送"))
            return
        case .clipboard:
            TextInjector.copy(text)
            if !edit { historyStore.add(.init(text: text, appName: target.appName, isVoiceEdit: false)) }
            complete(.done(edit ? "已复制改写结果 · 按 ⌘V 粘贴" : "已复制 · 按 ⌘V 粘贴"))
            return
        case .inputField: break
        }
        let injectInterval = signposter.beginInterval("Inject")
        let result: TextInjectionResult
        if let turn = inputTurn {
            let delivered = await turn.insert(text)
            guard activeID == id else { signposter.endInterval("Inject", injectInterval); return }
            turn.finish()
            if delivered {
                if !settings.dictationRestoreClipboard { TextInjector.copy(text) }
                result = .pasted
                lastPasteIssue = nil
            } else {
                result = TextInjector.inject(text, allowPaste: false)
                lastPasteIssue = "输入法未确认原输入位置 · 已复制，按 ⌘V 粘贴"
            }
        } else {
            let check = settings.dictationAutoPaste ? await FocusedContextInspector.checkInput(target) : nil
            guard activeID == id else { signposter.endInterval("Inject", injectInterval); return }
            result = check == .ready ? TextInjector.insert(text, into: target, restoreClipboard: settings.dictationRestoreClipboard)
                                     : TextInjector.inject(text, allowPaste: false)
            lastPasteIssue = result == .copiedOnly ? check?.copyHint(appName: target.appName) : nil
        }
        signposter.endInterval("Inject", injectInterval)
        refreshAccessibilityStatus()
        historyStore.add(.init(text: text, appName: target.appName, isVoiceEdit: edit))
        if settings.dictationPlaySoundEffects { NSSound(named: "Pop")?.play() }
        switch result {
        case .pasted: complete(.done("已输入到 \(target.appName)"))
        case .copiedOnly:
            if let lastPasteIssue { complete(.warning(lastPasteIssue)) }
            else { complete(.done("已复制 · 按 ⌘V 粘贴")) }
        case .empty: complete(.warning("未检测到有效语音"))
        }
    }

    private func complete(_ result: DictationPhase) {
        activeID = UUID()
        inputTurn?.finish()
        inputTurn = nil
        sessionTask?.cancel()
        sessionTask = nil
        polishTask?.cancel()
        polishTask = nil
        localRecognizer?.cancel()
        localRecognizer = nil
        stopMicrophone(flush: false)
        client?.close()
        client = nil
        gesture = HybridGestureMachine()
        isHandsFreeLocked = false
        interimText = ""
        committedText = ""
        localPreviewText = ""
        microphoneReady = false
        streamReady = false
        draftBeforeEdit = ""
        hotkeyManager.stopListeningForCancelOnly()
        if isPracticing {
            switch result {
            case .error(let message), .warning(let message): practiceIssue = message
            default: practiceIssue = nil
            }
            phase = .idle
            destination = .inputField
            context = nil
            return
        }
        context?.sourceText = nil
        phase = result
        dismissTask?.cancel()
        guard result.isVisible else { context = nil; return }
        let duration: Duration
        if case .done = result { duration = .seconds(1) } else { duration = .milliseconds(2500) }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.phase = .idle
            self?.context = nil
        }
    }
}
