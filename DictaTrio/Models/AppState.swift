import Foundation
import Combine
import SwiftUI
import AppKit
import CoreAudio

@MainActor
final class AppState: ObservableObject {
    @Published private(set) var settings: AppSettings {
        didSet {
            saveSettings()
            if settings.filterFillerWords != oldValue.filterFillerWords {
                invalidateSubtitleItemsCache()
            }
            rebuildRunningSessionIfNeeded(oldValue: oldValue)
            updateAudioPlayerVolume()
            if isRunning && settings.autoHideOnSilence != oldValue.autoHideOnSilence {
                if settings.autoHideOnSilence {
                    startSilenceMonitorIfNeeded()
                } else {
                    stopSilenceMonitor()
                }
            }
        }
    }

    // Translate mode state
    @Published private(set) var captions: [CaptionLine] = []
    @Published private(set) var captionDraft = ""
    @Published private(set) var originalDraft = ""
    @Published private(set) var copiedFeedbackLabel: String?
    private var copiedFeedbackTask: Task<Void, Never>?

    // Conversational Live mode state
    @Published private(set) var chatMessages: [LiveChatMessage] = []
    @Published private(set) var liveUserDraft = ""
    @Published private(set) var liveModelDraft = ""
    @Published private(set) var interactionStatus = "IDLE"
    @Published var chatInputText = ""
    var chatInputFocused = false
    weak var dictation: DictationController?
    @Published var isMicMutedInChat = false

    // Session & Diagnostics
    @Published private(set) var isRunning = false
    @Published private(set) var isRestarting = false
    @Published private(set) var activeModelName = ""
    @Published private(set) var statusMessage = "已停止"
    @Published private(set) var statusLevel: LiveStatusLevel = .stopped
    @Published private(set) var lastError: AppErrorPresentation?
    @Published var selectedSettingsTab: SettingsTab = .dictation
    @Published private(set) var isSwitchingMode = false
    @Published var isHoveringCaptionWindow = false
    @Published var isReadingCaptionHistory = false
    @Published private(set) var transcriptSessions: [TranscriptSession] = []

    /// Active session state (connecting, running, or restarting across setting changes).
    var isSessionActive: Bool {
        isRunning || isRestarting || statusLevel == .connecting
    }

    /// Single source of truth for floating subtitle box visibility: Active/Error => Open, Stopped => Closed.
    var shouldShowCaptionWindow: Bool {
        settings.appMode != .dictation && (isSessionActive || statusLevel == .error)
    }
    @Published private(set) var logs: [LogEntry] = []
    @Published private(set) var availableMicrophones: [AudioDevice] = []
    /// Isolated high-frequency meter so 10–25 Hz updates never trigger full AppState/View diffs.
    let audioMeter = AudioMeterStore()
    var audioLevel: Float { audioMeter.level }

    private var propertyListenerBlock: AudioObjectPropertyListenerBlock?

    var isProviderConfigured: Bool {
        !settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private let settingsURL: URL
    private let transcriptsURL: URL
    private let persistenceQueue = DispatchQueue(label: "dictatrio.persistence", qos: .utility)
    private var settingsSaveWorkItem: DispatchWorkItem?
    private var pendingSettingsSnapshot: AppSettings?
    private var client: GeminiLiveTranslateClient? {
        didSet { audioRouter.setClient(client) }
    }
    private let audioRouter = LiveAudioRouter()
    private var microphoneCapture: MicrophoneCapture?
    private var screenCapture: ScreenAudioCapture?
    private let audioPlayer = PCM16AudioPlayer()
    private var restartTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var resumptionHandle: String?
    private var sessionResumptionSupported = true
    private var reconnectAttempts = 0
    private var isStopping = false
    private var runID = UUID()
    private var currentSessionID: UUID?
    private var micChunkCount = 0
    private var screenChunkCount = 0
    private var sentChunkCount = 0
    private var sentVideoFrames = 0
    private var lastAudioStatusAt = Date.distantPast
    private var completedOriginalSentences: [String] = []
    private var cachedCommittedSubtitleItems: [SubtitleRenderItem] = []
    private var cachedSubtitleItems: [SubtitleRenderItem]?
    private var pendingOriginalStream = ""
    private var pendingTranslatedStream = ""
    private var pendingTranslatedLanguage: String?
    private var subtitlePacerTimer: Timer?
    private var silenceMonitorTimer: Timer?
    private var lastAudioActivityAt = Date()

    /// Lock-protected off-MainActor audio dispatch router so 40ms PCM packets reach WebSocket without MainActor hops.
    private nonisolated final class LiveAudioRouter: @unchecked Sendable {
        private let lock = NSLock()
        private var client: GeminiLiveTranslateClient?
        private var micMuted = false
        private var running = false
        private var currentRunID = UUID()

        func setClient(_ newClient: GeminiLiveTranslateClient?) {
            lock.lock(); client = newClient; lock.unlock()
        }
        func setState(running: Bool, runID: UUID) {
            lock.lock(); self.running = running; self.currentRunID = runID; lock.unlock()
        }
        func setMicMuted(_ muted: Bool) {
            lock.lock(); micMuted = muted; lock.unlock()
        }
        func targetClient(for source: AudioSource, run: UUID) -> (client: GeminiLiveTranslateClient?, blockedByMicMute: Bool) {
            lock.lock()
            defer { lock.unlock() }
            guard running, currentRunID == run else { return (nil, false) }
            if source == .microphone && micMuted { return (nil, true) }
            return (client, false)
        }
    }

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("LiveBuddy", isDirectory: true)
        settingsURL = support.appendingPathComponent("settings.json")
        transcriptsURL = support.appendingPathComponent("transcripts.json")

        // The hosted unit tests must never load or migrate the user's provider credentials.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            settings = AppSettings()
            return
        }

        Self.migrateLegacySandboxDataIfNeeded(targetSupportDir: support, settingsURL: settingsURL, transcriptsURL: transcriptsURL)

        if let data = try? Data(contentsOf: settingsURL),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = decoded
            // Persist the one-time upgrade even if the user quits without changing a setting.
            struct MigrationMarker: Decodable {
                let dictationTypelessMigratedV1: Bool?
                let isDictationMode: Bool?
            }
            let marker = try? JSONDecoder().decode(MigrationMarker.self, from: data)
            if marker?.dictationTypelessMigratedV1 != true || marker?.isDictationMode == nil { saveSettings(immediately: true) }
        } else {
            settings = AppSettings()
        }
        selectedSettingsTab = settings.appMode.homeTab
        activeModelName = settings.selectedModelID
        loadTranscriptSessions()
        appendLog("App ready · Gemini 4 Live / Live Translate", level: .info)
        updateAudioPlayerVolume()
        refreshAvailableMicrophones()
        startListeningForDeviceChanges()
    }

    /// Migrates settings.json (including API key) and transcripts.json from the previous
    /// sandboxed container when transitioning from sandboxed to unsandboxed DictaTrio.
    private static func migrateLegacySandboxDataIfNeeded(
        targetSupportDir: URL,
        settingsURL: URL,
        transcriptsURL: URL
    ) {
        let fm = FileManager.default
        let legacyDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.dotsdev.LiveBuddy/Data/Library/Application Support/LiveBuddy", isDirectory: true)
        let legacySettings = legacyDir.appendingPathComponent("settings.json")
        let legacyTranscripts = legacyDir.appendingPathComponent("transcripts.json")

        let currentHasKey: Bool = {
            guard let data = try? Data(contentsOf: settingsURL),
                  let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
                return false
            }
            return !decoded.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }()

        if !currentHasKey,
           let legacyData = try? Data(contentsOf: legacySettings),
           let legacyDecoded = try? JSONDecoder().decode(AppSettings.self, from: legacyData),
           !legacyDecoded.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? fm.createDirectory(at: targetSupportDir, withIntermediateDirectories: true)
            try? legacyData.write(to: settingsURL, options: [.atomic])
        }

        if !fm.fileExists(atPath: transcriptsURL.path),
           let legacyTData = try? Data(contentsOf: legacyTranscripts) {
            try? fm.createDirectory(at: targetSupportDir, withIntermediateDirectories: true)
            try? legacyTData.write(to: transcriptsURL, options: [.atomic])
        }
    }

    // MARK: - Controls

    func selectMode(_ mode: AppMode) {
        guard !isSwitchingMode, settings.appMode != mode else { return }
        dictation?.cancelDictation()
        func applyMode() {
            clearError()
            settings.appMode = mode
            activeModelName = settings.selectedModelID
            selectedSettingsTab = mode.homeTab
        }
        guard isSessionActive || currentSessionID != nil || statusLevel == .error else {
            applyMode()
            return
        }
        // Finish and save the outgoing session with its original settings. Choosing
        // a new mode never grants it the previous session's microphone or screen.
        isSwitchingMode = true
        Task {
            await stop()
            applyMode()
            isSwitchingMode = false
        }
    }

    func toggleOverlayClickThrough() {
        settings.clickThroughOverlay.toggle()
    }

    func toggleAlwaysOnTop() {
        settings.alwaysOnTop.toggle()
    }

    func toggleOutputMute() {
        if settings.sessionMode == .translate {
            settings.audioPlayerMuted.toggle()
        } else {
            settings.liveChatMuted.toggle()
        }
    }

    func routeLiveMicrophone(to sink: @escaping @Sendable (Data) -> Void) -> MicrophoneCapture? {
        guard isRunning else { return nil }
        audioPlayer.interrupt()
        syncAudioRoutingFlags()
        guard let microphoneCapture else { return nil }
        microphoneCapture.routeDictation(to: sink)
        if settings.effectiveAudioSource == .microphone && (settings.appMode != .conversation || !isMicMutedInChat), let client {
            Task { await client.sendAudioStreamEnd() }
        }
        audioMeter.reset()
        return microphoneCapture
    }

    func toggleMicMuteInChat() {
        isMicMutedInChat.toggle()
        syncAudioRoutingFlags()
        if isMicMutedInChat {
            Task { await client?.sendAudioStreamEnd() }
        }
    }

    func syncAudioRoutingFlags() {
        let dictationActive = dictation?.phase.isActive == true
        let micMuted = dictationActive || (settings.sessionMode == .conversation && isMicMutedInChat)
        audioRouter.setMicMuted(micMuted)
        client?.setSkipAudioDecoding(settings.effectiveOutputMuted || dictationActive)
    }

    func clearChatHistory() {
        chatMessages.removeAll()
        liveUserDraft = ""
        liveModelDraft = ""
    }

    func sendChatText() {
        guard settings.appMode == .conversation, !isSwitchingMode, dictation?.isDraftingChat != true else { return }
        let text = chatInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        chatInputText = ""

        if !isRunning {
            Task {
                guard settings.appMode == .conversation else { return }
                await start()
                await sendLiveTextNow(text)
            }
            return
        }

        Task {
            await sendLiveTextNow(text)
        }
    }

    private func sendLiveTextNow(_ text: String) async {
        guard let client, settings.sessionMode == .conversation else { return }
        commitLiveUserDraftIfNeeded()
        chatMessages.append(LiveChatMessage(role: .user, text: text))
        trimChatMessages()
        do {
            try await client.sendText(text)
            appendLog("Chat You: \(text)", level: .info)
        } catch {
            updateStatus("发送失败: \(error.localizedDescription)", level: .error, log: true)
        }
    }

    // MARK: - Session Lifecycle (with Automatic Model / Setup Fallback)

    func start() async {
        guard !isSwitchingMode, settings.appMode != .dictation, !Task.isCancelled else { return }
        guard isProviderConfigured else {
            openSettingsWindow(tab: .provider)
            return
        }

        guard !isRunning && statusLevel != .connecting else { return }
        runID = UUID()
        let run = runID

        lastError = nil
        isStopping = false
        reconnectTask?.cancel()
        reconnectTask = nil
        resumptionHandle = nil
        sessionResumptionSupported = true
        reconnectAttempts = 0
        interactionStatus = "IDLE"

        if settings.sessionMode == .translate {
            stopSubtitlePacer(flush: false)
            captions.removeAll()
            cachedCommittedSubtitleItems.removeAll()
            captionDraft = ""
            originalDraft = ""
            completedOriginalSentences.removeAll()
            invalidateSubtitleItemsCache()
        } else {
            liveUserDraft = ""
            liveModelDraft = ""
        }

        resetAudioCounters()
        beginTranscriptSession()
        updateAudioPlayerVolume()

        let candidates = candidateModelsForCurrentMode()
        var connectedClient: GeminiLiveTranslateClient?
        var lastError: Error?

        for (idx, modelName) in candidates.enumerated() {
            if idx > 0 {
                appendLog("Model \(candidates[idx - 1]) unavailable, trying fallback \(modelName)…", level: .info)
            }
            activeModelName = modelName
            updateStatus("正在连接 \(modelName)…", level: .connecting, log: true)

            let attempt = makeClient(modelID: modelName, resumptionHandle: nil, includeSessionResumption: true)
            do {
                try await attempt.connect()
                if isStopping || run != runID {
                    attempt.close()
                    return
                }
                connectedClient = attempt
                sessionResumptionSupported = true
                break
            } catch {
                attempt.close()
                if isStopping || run != runID { return }
                let errText = error.localizedDescription.lowercased()
                // If sessionResumption field itself was rejected by server on this model, retry once without it
                if errText.contains("sessionresumption") || errText.contains("session_resumption") || errText.contains("invalid argument") {
                    appendLog("Retrying \(modelName) without sessionResumption…", level: .info)
                    let retryAttempt = makeClient(modelID: modelName, resumptionHandle: nil, includeSessionResumption: false)
                    do {
                        try await retryAttempt.connect()
                        if isStopping || run != runID {
                            retryAttempt.close()
                            return
                        }
                        connectedClient = retryAttempt
                        sessionResumptionSupported = false
                        break
                    } catch {
                        retryAttempt.close()
                        if isStopping || run != runID { return }
                        lastError = error
                    }
                } else {
                    lastError = error
                }

                // Only continue fallback if error indicates model unavailability / 1008 policy / not found
                let shouldFallback = errText.contains("not found")
                    || errText.contains("not supported")
                    || errText.contains("1008")
                    || errText.contains("unsupported")
                    || errText.contains("unimplemented")
                    || errText.contains("permission")
                if !shouldFallback {
                    break
                }
            }
        }

        if isStopping || run != runID {
            connectedClient?.close()
            return
        }

        guard let liveClient = connectedClient else {
            await stop(preserveError: true)
            let failureID = runID
            var detailedReason = lastError?.localizedDescription ?? "无法连接 Gemini Live"
            // URLSessionWebSocketTask hides HTTP 400/403 JSON bodies on failed WS handshake;
            // probe REST /v1beta/models to surface exact API Key / quota / auth errors.
            do {
                try await verifyGeminiToken()
            } catch {
                detailedReason = error.localizedDescription
            }
            if runID == failureID && !isSwitchingMode && settings.appMode != .dictation {
                reportError(detailedReason)
            }
            return
        }

        self.client = liveClient
        audioRouter.setState(running: true, runID: run)
        syncAudioRoutingFlags()

        do {
            try await startCapture(run: run)
            guard run == runID, !isStopping else { return }
            isRunning = true
            isRestarting = false
            lastError = nil
            lastAudioActivityAt = Date()
            startSilenceMonitorIfNeeded()
            let readyText = settings.sessionMode == .translate
                ? "已连接 \(liveClient.shortModelName)，正在监听音频…"
                : "已连接 \(liveClient.shortModelName)，可直接对话"
            updateStatus(readyText, level: .running, log: true)
        } catch {
            guard run == runID else { return }
            isRestarting = false
            await stop(preserveError: true)
            if !isSwitchingMode && isStopping { reportError("音频采集失败: \(error.localizedDescription)") }
        }
    }

    private func candidateModelsForCurrentMode() -> [String] {
        var list = [settings.selectedModelID]
        for fallback in settings.sessionMode.fallbackModelIDs where !list.contains(fallback) {
            list.append(fallback)
        }
        return list
    }

    func stop(preserveError: Bool = false, keepWindowForRestart: Bool = false) async {
        if settings.appMode != .dictation { dictation?.cancelDictation() }
        runID = UUID()
        let stoppedRun = runID
        isStopping = true
        audioRouter.setState(running: false, runID: stoppedRun)
        stopSilenceMonitor()
        if !keepWindowForRestart {
            restartTask?.cancel()
            restartTask = nil
            isRestarting = false
        }
        reconnectTask?.cancel()
        reconnectTask = nil
        microphoneCapture?.stop()
        microphoneCapture = nil
        let screen = screenCapture
        screenCapture = nil
        client?.close()
        client = nil
        await screen?.stop()
        guard stoppedRun == runID else { return }
        audioPlayer.stop()
        stopSubtitlePacer(flush: true)
        finishTranscriptSession()
        audioMeter.reset()
        interactionStatus = "IDLE"
        resumptionHandle = nil
        isRunning = false
        if !preserveError && !keepWindowForRestart {
            lastError = nil
            updateStatus("已停止", level: .stopped, log: true)
        }
    }

    func toggle() {
        guard !isSwitchingMode, settings.appMode != .dictation else { return }
        let mode = settings.appMode
        Task {
            guard mode == settings.appMode, !isSwitchingMode else { return }
            isSessionActive ? await stop() : await start()
        }
    }

    private func makeClient(
        modelID: String,
        resumptionHandle: String?,
        includeSessionResumption: Bool
    ) -> GeminiLiveTranslateClient {
        let run = runID
        let client = GeminiLiveTranslateClient(
            settings: settings,
            modelID: modelID,
            resumptionHandle: resumptionHandle,
            includeSessionResumption: includeSessionResumption
        )

        client.onInterimInputTranscript = { [weak self] text in
            guard let self, self.runID == run else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if self.settings.sessionMode == .translate {
                self.originalDraft = trimmed
                self.invalidateSubtitleItemsCache()
            } else {
                self.liveUserDraft = trimmed
            }
        }

        client.onInputTranscript = { [weak self] text, language in
            guard let self, self.runID == run else { return }
            self.lastAudioActivityAt = Date()
            self.appendLog("Input\(language.map { " [\($0)]" } ?? ""): \(text)", level: .info)
            if self.settings.sessionMode == .translate {
                self.enqueueOriginalText(text)
            } else {
                self.appendChatUserTranscript(text)
            }
        }

        client.onOutputTranscript = { [weak self] text, language in
            guard let self, self.runID == run else { return }
            self.lastAudioActivityAt = Date()
            if self.settings.sessionMode == .translate {
                self.enqueueTranslatedText(text, language: language)
            } else {
                self.appendChatModelTranscript(text)
            }
        }

        let player = self.audioPlayer
        client.setSkipAudioDecoding(settings.effectiveOutputMuted || dictation?.phase.isActive == true)
        client.onAudioChunkDirect = { data in
            player.playPCM16(data, sampleRate: 24_000)
        }

        client.onInterrupted = { [weak self] in
            guard let self, self.runID == run else { return }
            self.audioPlayer.interrupt()
            if self.settings.sessionMode == .conversation {
                self.commitLiveModelDraftIfNeeded()
                self.interactionStatus = "IDLE"
                self.appendLog("Model interrupted by user", level: .info)
            }
        }

        client.onInteractionStatus = { [weak self] status in
            guard let self, self.runID == run else { return }
            self.interactionStatus = status
        }

        client.onTurnComplete = { [weak self] status in
            guard let self, self.runID == run else { return }
            if self.settings.sessionMode == .conversation {
                let isIdle = (status == nil) || (status == "IDLE")
                if isIdle {
                    self.commitLiveModelDraftIfNeeded()
                    self.interactionStatus = "IDLE"
                }
            }
        }

        client.onResumptionHandle = { [weak self] handle in
            guard let self, self.runID == run else { return }
            self.resumptionHandle = handle
        }

        client.onGoAway = { [weak self] _ in
            guard let self, self.runID == run, self.isRunning, !self.isStopping else { return }
            self.scheduleSeamlessReconnect(reason: "Server GoAway", delayMs: 250)
        }

        client.onDisconnect = { [weak self] reason in
            guard let self, self.runID == run, self.isRunning, !self.isStopping else { return }
            self.scheduleSeamlessReconnect(reason: reason, delayMs: 800)
        }

        client.onStatus = { [weak self] message in
            guard let self, self.runID == run else { return }
            if self.isRunning { self.handleClientStatus(message) }
        }

        return client
    }

    private func scheduleSeamlessReconnect(reason: String, delayMs: Int) {
        guard reconnectTask == nil, isRunning, !isStopping else { return }
        reconnectAttempts += 1
        guard reconnectAttempts <= 5 else {
            Task {
                await stop(preserveError: true)
                reportError("连接断开 (\(reason))")
            }
            return
        }

        let backoffMs = delayMs * reconnectAttempts
        updateStatus("正在自动续连 (#\(reconnectAttempts))…", level: .connecting, log: true)

        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(backoffMs))
            guard let self, !Task.isCancelled, self.isRunning, !self.isStopping else { return }

            let oldClient = self.client
            let nextClient = self.makeClient(
                modelID: self.activeModelName.isEmpty ? self.settings.selectedModelID : self.activeModelName,
                resumptionHandle: self.resumptionHandle,
                includeSessionResumption: self.sessionResumptionSupported
            )
            do {
                try await nextClient.connect()
                guard !Task.isCancelled, !self.isStopping else { nextClient.close(); return }
                self.client = nextClient
                oldClient?.close()
                self.reconnectAttempts = 0
                self.reconnectTask = nil
                self.updateStatus("已恢复连接 (\(nextClient.shortModelName))", level: .running, log: true)
            } catch {
                nextClient.close()
                guard !Task.isCancelled, !self.isStopping else { return }
                self.reconnectTask = nil
                self.updateStatus("续连失败: \(error.localizedDescription)", level: .error, log: true)
                self.scheduleSeamlessReconnect(reason: error.localizedDescription, delayMs: 1_200)
            }
        }
    }

    // MARK: - Settings & Verification

    func binding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { self.settings[keyPath: keyPath] },
            set: { [weak self] value in
                self?.updateSetting(keyPath, to: value)
            }
        )
    }

    func updateSetting<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>, to value: Value) {
        settings[keyPath: keyPath] = value
    }

    func clearLogs() {
        logs.removeAll()
        appendLog("Logs cleared", level: .info)
    }

    func saveSubtitleScreenFrame(_ frame: NSRect) {
        let saved = SubtitleScreenFrame(
            x: frame.origin.x,
            y: frame.origin.y,
            width: frame.size.width,
            height: frame.size.height
        )
        guard settings.subtitleScreenFrame != saved else { return }
        settings.subtitleScreenFrame = saved
    }

    func openSettingsWindow(tab: SettingsTab? = nil) {
        if let tab {
            selectedSettingsTab = tab
        }
        NotificationCenter.default.post(name: .openSettingsWindow, object: nil)
    }

    private func startSilenceMonitorIfNeeded() {
        stopSilenceMonitor()
        guard settings.sessionMode == .translate, settings.autoHideOnSilence else { return }
        lastAudioActivityAt = Date()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkSilenceTimeout()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        silenceMonitorTimer = timer
    }

    private func stopSilenceMonitor() {
        silenceMonitorTimer?.invalidate()
        silenceMonitorTimer = nil
    }

    private func checkSilenceTimeout() {
        guard isRunning,
              settings.sessionMode == .translate,
              settings.autoHideOnSilence else {
            return
        }

        // Never auto-stop while hovering controls, scrolling history, or draining pending subtitle buffer
        if isHoveringCaptionWindow
            || dictation?.phase.isActive == true
            || isReadingCaptionHistory
            || !pendingOriginalStream.isEmpty
            || !pendingTranslatedStream.isEmpty {
            lastAudioActivityAt = Date()
            return
        }

        let elapsed = Date().timeIntervalSince(lastAudioActivityAt)
        if elapsed >= settings.autoHideSilenceSeconds {
            appendLog("超过 \(Int(settings.autoHideSilenceSeconds)) 秒无音频，自动停止并关闭字幕框", level: .info)
            Task {
                await stop()
                statusMessage = "无音频已自动停止（点状态栏开始）"
            }
        }
    }

    func clearError() {
        lastError = nil
        if statusLevel == .error && !isRunning {
            statusLevel = .stopped
            statusMessage = "已停止"
        }
    }

    func performErrorAction(_ action: ErrorActionKind) {
        switch action {
        case .openAPIKeySettings:
            openSettingsWindow(tab: .provider)
        case .openScreenRecordingPrivacy:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        case .openMicrophonePrivacy:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        case .openLogs:
            openSettingsWindow(tab: .logs)
        }
    }

    private func reportError(_ rawMessage: String) {
        let presentation = Self.diagnoseError(rawMessage)
        lastError = presentation
        updateStatus("\(presentation.title)：\(presentation.detail)", level: .error, log: true)
    }

    nonisolated static func diagnoseError(_ rawMessage: String) -> AppErrorPresentation {
        let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()

        if lowered.contains("api key")
            || lowered.contains("api_key")
            || lowered.contains("unauthenticated")
            || lowered.contains("permission_denied")
            || lowered.contains("http error 401")
            || lowered.contains("http error 403")
            || lowered.contains("invalid api key") {
            return AppErrorPresentation(
                title: "Gemini API Key 无效或无权限",
                detail: trimmed,
                actionTitle: "修改 API Key",
                action: .openAPIKeySettings
            )
        }

        if lowered.contains("429")
            || lowered.contains("quota")
            || lowered.contains("resource_exhausted")
            || lowered.contains("rate limit")
            || lowered.contains("billing") {
            return AppErrorPresentation(
                title: "API 配额已满或触发限流",
                detail: trimmed,
                actionTitle: "检查 API 设置",
                action: .openAPIKeySettings
            )
        }

        if lowered.contains("screen")
            || lowered.contains("-3801")
            || lowered.contains("declined")
            || lowered.contains("tcc")
            || lowered.contains("no display") {
            return AppErrorPresentation(
                title: "缺少「屏幕录制」系统权限",
                detail: "请在「系统设置 → 隐私与安全性 → 屏幕录制」中允许 DictaTrio 后重启应用。（\(trimmed)）",
                actionTitle: "打开系统设置",
                action: .openScreenRecordingPrivacy
            )
        }

        if lowered.contains("microphone") || lowered.contains("麦克风") {
            return AppErrorPresentation(
                title: "缺少「麦克风」系统权限",
                detail: trimmed,
                actionTitle: "打开系统设置",
                action: .openMicrophonePrivacy
            )
        }

        if lowered.contains("not found")
            || lowered.contains("not supported")
            || lowered.contains("1008")
            || lowered.contains("unimplemented") {
            return AppErrorPresentation(
                title: "所选 Live 模型暂不可用",
                detail: "\(trimmed)。请在「API 与模型」中检查 Key 权限或切换模型。",
                actionTitle: "检查 API 与模型",
                action: .openAPIKeySettings
            )
        }

        if lowered.contains("timed out")
            || lowered.contains("offline")
            || lowered.contains("cannot connect")
            || lowered.contains("could not connect")
            || lowered.contains("network")
            || lowered.contains("dns")
            || lowered.contains("bad response") {
            return AppErrorPresentation(
                title: "无法连接到 Gemini 服务器",
                detail: "请检查网络 / 代理配置或 API Key 是否有效。（\(trimmed)）",
                actionTitle: "检查 API 设置",
                action: .openAPIKeySettings
            )
        }

        return AppErrorPresentation(
            title: "运行异常",
            detail: trimmed.isEmpty ? "未知错误，请查看运行日志" : trimmed,
            actionTitle: "查看日志",
            action: .openLogs
        )
    }

    func verifyGeminiToken() async throws {
        let key = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw NSError(domain: "DictaTrio", code: 400, userInfo: [NSLocalizedDescriptionKey: "API Key 不能为空"])
        }

        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1")!
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.httpMethod = "GET"
        request.timeoutInterval = 12

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "DictaTrio", code: 500, userInfo: [NSLocalizedDescriptionKey: "服务器响应无效"])
        }

        if httpResponse.statusCode != 200 {
            if let errorObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = errorObj["error"] as? [String: Any],
               let message = error["message"] as? String {
                throw NSError(domain: "DictaTrio", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: message])
            }
            throw NSError(domain: "DictaTrio", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP Error \(httpResponse.statusCode)"])
        }
    }

    // MARK: - Capture Pipeline

    private func needsScreenCapture() -> Bool {
        let source = settings.effectiveAudioSource
        let needsAudio = source == .screen || source == .both
        let needsVideo = settings.sessionMode == .conversation && settings.liveChatShareScreenVideo
        return needsAudio || needsVideo
    }

    private func startCapture(run: UUID) async throws {
        let source = settings.effectiveAudioSource
        if source == .microphone || source == .both {
            let mic = MicrophoneCapture(onAudioChunk: audioSink(source: .microphone, run: run))
            try await mic.start(selectedDeviceUID: settings.selectedMicrophoneDeviceUID)
            guard runID == run else { mic.stop(); return }
            microphoneCapture = mic
            appendLog("Microphone capture started", level: .info)
        }

        if needsScreenCapture() {
            let captureAudio = source == .screen || source == .both
            let captureVideo = settings.sessionMode == .conversation && settings.liveChatShareScreenVideo
            let screen = ScreenAudioCapture(
                onAudioChunk: audioSink(source: .screen, run: run),
                onVideoFrame: { [weak self] jpegData in
                    Task { @MainActor [weak self] in
                        guard let self, self.runID == run, self.isRunning else { return }
                        self.sentVideoFrames += 1
                        await self.client?.sendVideoFrame(jpegData)
                    }
                },
                onStatus: { [weak self] message in
                    Task { @MainActor [weak self] in
                        guard let self, self.runID == run else { return }
                        self.updateStatus(message, level: .error, log: true)
                    }
                }
            )
            try await screen.start(captureAudio: captureAudio, captureVideoFrames: captureVideo)
            guard runID == run else { await screen.stop(); return }
            screenCapture = screen
            appendLog("Screen capture started (audio=\(captureAudio), video=\(captureVideo))", level: .info)
        }
    }

    private func audioSink(source: AudioSource, run: UUID) -> @Sendable (Data) -> Void {
        let router = self.audioRouter
        return { [weak self] data in
            let level = PCM16Downsampler.calculateRMS(pcm16Data: data)
            let route = router.targetClient(for: source, run: run)
            if route.blockedByMicMute {
                Task { @MainActor [weak self] in
                    self?.audioMeter.reset()
                }
                return
            }
            if let activeClient = route.client {
                Task.detached(priority: .userInitiated) {
                    await activeClient.sendAudio(data)
                }
            }
            Task { @MainActor [weak self] in
                guard let self, self.runID == run, self.isRunning else { return }
                self.recordAudioChunk(source: source, level: level)
            }
        }
    }

    private func recordAudioChunk(source: AudioSource, level: Float) {
        switch source {
        case .microphone:
            micChunkCount += 1
        case .screen:
            screenChunkCount += 1
        case .both:
            break
        }
        sentChunkCount += 1
        audioMeter.update(with: level, smoothing: 0.7)
        if level > 0.008 {
            lastAudioActivityAt = Date()
        }

        let now = Date()
        guard now.timeIntervalSince(lastAudioStatusAt) >= 1 else { return }
        lastAudioStatusAt = now
        let videoNote = sentVideoFrames > 0 ? " · 画面 \(sentVideoFrames)" : ""
        statusMessage = "\(activeModelName) · 音频包 \(sentChunkCount)\(videoNote)"
        statusLevel = .running
    }

    private func resetAudioCounters() {
        micChunkCount = 0
        screenChunkCount = 0
        sentChunkCount = 0
        sentVideoFrames = 0
        lastAudioStatusAt = .distantPast
        audioMeter.reset()
    }

    // MARK: - Smooth Subtitle Pacer & Bilingual Assembly (CJK-Aware)

    private func enqueueOriginalText(_ text: String) {
        guard settings.smoothSubtitlePacing else {
            appendOriginalText(text)
            return
        }
        let cleaned = text.trimmingCharacters(in: .newlines)
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pendingOriginalStream = Self.smartConcat(pendingOriginalStream, cleaned)
        ensureSubtitlePacerRunning()
    }

    private func enqueueTranslatedText(_ text: String, language: String?) {
        guard settings.smoothSubtitlePacing else {
            appendCaption(text, language: language, kind: .output)
            return
        }
        let cleaned = text.trimmingCharacters(in: .newlines)
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pendingTranslatedLanguage = language ?? pendingTranslatedLanguage
        pendingTranslatedStream = Self.smartConcat(pendingTranslatedStream, cleaned)
        ensureSubtitlePacerRunning()
    }

    private func ensureSubtitlePacerRunning() {
        guard subtitlePacerTimer == nil else { return }
        let timer = Timer(timeInterval: 0.033, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.drainSubtitlePacerTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        subtitlePacerTimer = timer
    }

    private func stopSubtitlePacer(flush: Bool) {
        subtitlePacerTimer?.invalidate()
        subtitlePacerTimer = nil
        if flush {
            if !pendingOriginalStream.isEmpty {
                let text = pendingOriginalStream
                pendingOriginalStream = ""
                appendOriginalText(text)
            }
            if !pendingTranslatedStream.isEmpty {
                let text = pendingTranslatedStream
                let lang = pendingTranslatedLanguage
                pendingTranslatedStream = ""
                appendCaption(text, language: lang, kind: .output)
            }
        } else {
            pendingOriginalStream = ""
            pendingTranslatedStream = ""
        }
        pendingTranslatedLanguage = nil
    }

    private func drainSubtitlePacerTick() {
        if !pendingOriginalStream.isEmpty {
            let chunk = takeNextPacedChunk(from: &pendingOriginalStream, isCJKPreferred: false)
            if !chunk.isEmpty {
                appendOriginalText(chunk)
            }
        }

        if !pendingTranslatedStream.isEmpty {
            let chunk = takeNextPacedChunk(from: &pendingTranslatedStream, isCJKPreferred: true)
            if !chunk.isEmpty {
                appendCaption(chunk, language: pendingTranslatedLanguage, kind: .output)
            }
        }

        if pendingOriginalStream.isEmpty && pendingTranslatedStream.isEmpty {
            subtitlePacerTimer?.invalidate()
            subtitlePacerTimer = nil
        }
    }

    /// Low-latency adaptive slicer: reveals small chunks immediately and clears bursts within ~100–130 ms
    /// while preserving word boundaries for Latin scripts.
    private func takeNextPacedChunk(from buffer: inout String, isCJKPreferred: Bool) -> String {
        guard !buffer.isEmpty else { return "" }
        let total = buffer.count

        if isCJKPreferred {
            let step: Int
            if total <= 4 {
                step = total
            } else if total <= 12 {
                step = max(3, (total + 1) / 2)
            } else {
                step = max(4, (total + 2) / 3)
            }
            let cutIndex = buffer.index(buffer.startIndex, offsetBy: min(step, total))
            let chunk = String(buffer[..<cutIndex])
            buffer.removeSubrange(..<cutIndex)
            return chunk
        } else {
            // For English/Latin, reveal on word boundaries without introducing multi-hundred-ms lag
            if total <= 14 {
                let all = buffer
                buffer.removeAll(keepingCapacity: true)
                return all
            }
            let targetChars = max(14, (total + 1) / 2)
            var idx = buffer.startIndex
            var count = 0
            var lastSpace: String.Index?
            while idx < buffer.endIndex && count < targetChars {
                if buffer[idx].isWhitespace {
                    lastSpace = buffer.index(after: idx)
                    if count >= 6 { break }
                }
                idx = buffer.index(after: idx)
                count += 1
            }
            let cutIndex: String.Index
            if let lastSpace {
                cutIndex = lastSpace
            } else {
                var endOfWord = idx
                while endOfWord < buffer.endIndex && !buffer[endOfWord].isWhitespace {
                    endOfWord = buffer.index(after: endOfWord)
                }
                if endOfWord < buffer.endIndex && buffer[endOfWord].isWhitespace {
                    endOfWord = buffer.index(after: endOfWord)
                }
                cutIndex = endOfWord
            }
            let chunk = String(buffer[..<cutIndex])
            buffer.removeSubrange(..<cutIndex)
            return chunk
        }
    }

    private func appendOriginalText(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .newlines)
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let pending = Self.smartConcat(originalDraft, cleaned)
        let sentences = Self.splitSubtitles(from: pending, splitLongClauses: settings.smoothSubtitlePacing)
        for rawSentence in sentences.completed {
            let sentence = settings.filterFillerWords
                ? SubtitleTextCleaner.clean(rawSentence, isDraft: false)
                : rawSentence
            guard !sentence.isEmpty else { continue }
            completedOriginalSentences.append(sentence)
            if completedOriginalSentences.count > 3 {
                let overflow = completedOriginalSentences.removeFirst()
                appendCaptionLine(CaptionLine(text: "", originalText: overflow, languageCode: nil, kind: .output))
                trimCaptions()
            }
        }
        originalDraft = sentences.remainder
        invalidateSubtitleItemsCache()
    }

    private func appendCaption(_ text: String, language: String?, kind: CaptionKind) {
        let cleaned = text.trimmingCharacters(in: .newlines)
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var pending = Self.smartConcat(captionDraft, cleaned)
        let sentences = Self.splitSubtitles(from: pending, splitLongClauses: settings.smoothSubtitlePacing)
        for rawSentence in sentences.completed {
            let sentence = settings.filterFillerWords
                ? SubtitleTextCleaner.clean(rawSentence, isDraft: false)
                : rawSentence
            guard !sentence.isEmpty else { continue }
            let original: String?
            if !completedOriginalSentences.isEmpty {
                original = completedOriginalSentences.removeFirst()
            } else if !originalDraft.isEmpty {
                let rawOrig = originalDraft
                originalDraft = ""
                let cleanedOrig = settings.filterFillerWords
                    ? SubtitleTextCleaner.clean(rawOrig, isDraft: false)
                    : rawOrig
                original = cleanedOrig.isEmpty ? nil : cleanedOrig
            } else {
                original = nil
            }
            appendCaptionLine(CaptionLine(text: sentence, originalText: original, languageCode: language, kind: kind))
        }
        pending = sentences.remainder
        captionDraft = pending
        trimCaptions()
        invalidateSubtitleItemsCache()
    }

    private func appendCaptionLine(_ line: CaptionLine) {
        captions.append(line)
        if line.kind == .output {
            cachedCommittedSubtitleItems.append(
                SubtitleRenderItem(
                    id: line.id.uuidString,
                    original: line.originalText,
                    translated: line.text,
                    isDraft: false
                )
            )
        }
    }

    private func trimCaptions() {
        if captions.count > 500 {
            let overflow = captions.count - 500
            let removedOutputCount = captions.prefix(overflow).filter { $0.kind == .output }.count
            captions.removeFirst(overflow)
            if removedOutputCount > 0 {
                cachedCommittedSubtitleItems.removeFirst(min(removedOutputCount, cachedCommittedSubtitleItems.count))
            }
            invalidateSubtitleItemsCache()
        }
    }

    private func invalidateSubtitleItemsCache() {
        cachedSubtitleItems = nil
    }

    /// True when Translate mode is set to English while receiving English speech with zero translated output.
    var needsChineseTargetHint: Bool {
        guard settings.sessionMode == .translate,
              isRunning,
              TranslationLanguage.normalizeCode(settings.targetLanguageCode) == "en",
              !settings.echoTargetLanguage else {
            return false
        }
        let hasOriginal = !originalDraft.isEmpty || !completedOriginalSentences.isEmpty || captions.contains { !($0.originalText ?? "").isEmpty }
        let hasTranslated = !captionDraft.isEmpty || captions.contains { !$0.text.isEmpty }
        return hasOriginal && !hasTranslated
    }

    func switchTargetLanguageToSimplifiedChinese() {
        settings.targetLanguageCode = "zh-Hans"
    }

    func clearSubtitles() {
        stopSubtitlePacer(flush: false)
        captions.removeAll()
        cachedCommittedSubtitleItems.removeAll()
        captionDraft = ""
        originalDraft = ""
        completedOriginalSentences.removeAll()
        invalidateSubtitleItemsCache()
    }

    func exportCurrentSubtitles(_ mode: SubtitleDisplayMode) -> String {
        Self.formatSubtitlesForExport(subtitleItems, mode: mode)
    }

    static func latestSubtitle(in items: [SubtitleRenderItem]) -> SubtitleRenderItem? {
        // Prefer a stable sentence over the next partial phrase being streamed.
        items.last(where: { !$0.isDraft }) ?? items.last
    }

    func copySubtitleLine(_ text: String) {
        TextInjector.copy(text)
        showCopiedFeedback("已复制")
    }

    @discardableResult
    func copyCurrentSubtitles(_ mode: SubtitleDisplayMode) -> Bool {
        let content = exportCurrentSubtitles(mode)
        guard !content.isEmpty else {
            showCopiedFeedback("暂无内容")
            return false
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        switch mode {
        case .originalOnly:
            showCopiedFeedback("已复制原文")
        case .translatedOnly:
            showCopiedFeedback("已复制译文")
        case .bilingual:
            showCopiedFeedback("已复制双语")
        }
        return true
    }

    private func showCopiedFeedback(_ label: String) {
        copiedFeedbackLabel = label
        copiedFeedbackTask?.cancel()
        copiedFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            self?.copiedFeedbackLabel = nil
        }
    }

    nonisolated static func formatSubtitlesForExport(_ items: [SubtitleRenderItem], mode: SubtitleDisplayMode) -> String {
        switch mode {
        case .originalOnly:
            return items
                .compactMap { $0.original?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")

        case .translatedOnly:
            return items
                .map { $0.translated.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")

        case .bilingual:
            return items.compactMap { item -> String? in
                let orig = item.original?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let trans = item.translated.trimmingCharacters(in: .whitespacesAndNewlines)
                if !orig.isEmpty && !trans.isEmpty {
                    return "\(orig)\n\(trans)"
                } else if !orig.isEmpty {
                    return orig
                } else if !trans.isEmpty {
                    return trans
                }
                return nil
            }.joined(separator: "\n\n")
        }
    }

    var subtitleItems: [SubtitleRenderItem] {
        if let cached = cachedSubtitleItems {
            return cached
        }
        var items = cachedCommittedSubtitleItems

        let liveOriginal: String? = {
            var parts = completedOriginalSentences
            if !originalDraft.isEmpty {
                let draft = settings.filterFillerWords
                    ? SubtitleTextCleaner.clean(originalDraft, isDraft: true)
                    : originalDraft
                if !draft.isEmpty {
                    parts.append(draft)
                }
            }
            let joined = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }()

        let rawLiveTranslated = captionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveTranslated = settings.filterFillerWords
            ? SubtitleTextCleaner.clean(rawLiveTranslated, isDraft: true)
            : rawLiveTranslated
        if liveOriginal != nil || !liveTranslated.isEmpty {
            items.append(
                SubtitleRenderItem(
                    id: "live-draft",
                    original: liveOriginal,
                    translated: liveTranslated,
                    isDraft: true
                )
            )
        }
        cachedSubtitleItems = items
        return items
    }

    // MARK: - Conversational Live Assembly

    private func appendChatUserTranscript(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .newlines)
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        commitLiveModelDraftIfNeeded()
        liveUserDraft = Self.smartConcat(liveUserDraft, cleaned)
    }

    private func appendChatModelTranscript(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .newlines)
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        commitLiveUserDraftIfNeeded()
        liveModelDraft = Self.smartConcat(liveModelDraft, cleaned)
    }

    private func commitLiveUserDraftIfNeeded() {
        let trimmed = liveUserDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        chatMessages.append(LiveChatMessage(role: .user, text: trimmed))
        liveUserDraft = ""
        trimChatMessages()
    }

    private func commitLiveModelDraftIfNeeded() {
        let trimmed = liveModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        chatMessages.append(LiveChatMessage(role: .model, text: trimmed))
        liveModelDraft = ""
        trimChatMessages()
    }

    private func trimChatMessages() {
        if chatMessages.count > 120 {
            chatMessages.removeFirst(chatMessages.count - 120)
        }
    }

    nonisolated static func smartConcat(_ existing: String, _ incoming: String) -> String {
        guard !existing.isEmpty else { return incoming.trimmingCharacters(in: .whitespaces) }
        guard !incoming.isEmpty else { return existing }

        let trimmedIncoming = incoming
        if existing.last?.isWhitespace == true || trimmedIncoming.first?.isWhitespace == true {
            return existing + trimmedIncoming
        }

        guard let lastScalar = existing.unicodeScalars.last,
              let firstScalar = trimmedIncoming.unicodeScalars.first else {
            return existing + trimmedIncoming
        }

        if isCJKScalar(lastScalar) || isCJKScalar(firstScalar) {
            return existing + trimmedIncoming
        }

        let noSpaceBefore = CharacterSet(charactersIn: ".,!?;:)]}%'\"。，！？；：、）】》”’")
        if noSpaceBefore.contains(firstScalar) {
            return existing + trimmedIncoming
        }

        return existing + " " + trimmedIncoming
    }

    nonisolated private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }

    nonisolated static func splitSubtitles(from text: String, splitLongClauses: Bool) -> (completed: [String], remainder: String) {
        let terminators = CharacterSet(charactersIn: ".?!。？！")
        let cjkTerminators = CharacterSet(charactersIn: "。？！")
        let clauseBreaks = CharacterSet(charactersIn: ",;:，；：")
        let cjkClauseBreaks = CharacterSet(charactersIn: "，；：")
        var completed: [String] = []
        var start = text.startIndex
        var index = text.startIndex

        while index < text.endIndex {
            let scalar = text[index].unicodeScalars.first
            if let scalar, terminators.contains(scalar) {
                let isCJKTerminator = cjkTerminators.contains(scalar)
                var end = text.index(after: index)

                while end < text.endIndex,
                      let nextScalar = text[end].unicodeScalars.first,
                      terminators.contains(nextScalar) {
                    end = text.index(after: end)
                }

                var isEndOfSentence = isCJKTerminator
                if end == text.endIndex {
                    isEndOfSentence = true
                } else if let nextScalar = text[end].unicodeScalars.first,
                          CharacterSet.whitespacesAndNewlines.contains(nextScalar) {
                    isEndOfSentence = true
                }

                if isEndOfSentence {
                    let sentence = String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !sentence.isEmpty {
                        completed.append(sentence)
                    }
                    start = end
                }
                index = end
            } else if splitLongClauses, let scalar, clauseBreaks.contains(scalar) {
                let end = text.index(after: index)
                let segment = String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                let isCJKClause = cjkClauseBreaks.contains(scalar)
                let threshold = isCJKClause ? 22 : 56
                let boundaryValid = isCJKClause
                    || end == text.endIndex
                    || (text[end].unicodeScalars.first.map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false)
                if boundaryValid && segment.count >= threshold {
                    completed.append(segment)
                    start = end
                }
                index = end
            } else {
                index = text.index(after: index)
            }
        }

        let remainder = String(text[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (completed, remainder)
    }

    // MARK: - Persistence & Helpers

    private func saveSettings(immediately: Bool = false) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let snapshot = settings
        let targetURL = settingsURL
        pendingSettingsSnapshot = snapshot
        settingsSaveWorkItem?.cancel()

        if immediately {
            settingsSaveWorkItem = nil
            pendingSettingsSnapshot = nil
            persistenceQueue.sync {
                Self.writeCodableAtomic(snapshot, to: targetURL)
            }
            return
        }

        let work = DispatchWorkItem { [weak self] in
            Self.writeCodableAtomic(snapshot, to: targetURL)
            Task { @MainActor [weak self] in
                if self?.pendingSettingsSnapshot == snapshot {
                    self?.pendingSettingsSnapshot = nil
                }
            }
        }
        settingsSaveWorkItem = work
        persistenceQueue.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
    }

    func flushPendingPersistence() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        settingsSaveWorkItem?.cancel()
        settingsSaveWorkItem = nil
        if let snapshot = pendingSettingsSnapshot {
            pendingSettingsSnapshot = nil
            let targetURL = settingsURL
            persistenceQueue.sync {
                Self.writeCodableAtomic(snapshot, to: targetURL)
            }
        }
        persistenceQueue.sync {}
    }

    private nonisolated static func writeCodableAtomic<T: Encodable>(_ value: T, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(value)
            try data.write(to: url, options: [.atomic])
        } catch {
            // Disk write errors are rare; keep in-memory state intact.
        }
    }

    private func rebuildRunningSessionIfNeeded(oldValue: AppSettings) {
        guard isRunning, settings.requiresSessionRestart(comparedTo: oldValue) else { return }
        restartTask?.cancel()
        let debounceMs = settings.restartDebounceMilliseconds(comparedTo: oldValue)
        let needsCaptureReset = settings.requiresCaptureRestart(comparedTo: oldValue)
        isRestarting = true

        restartTask = Task { [weak self] in
            if debounceMs > 0 {
                try? await Task.sleep(for: .milliseconds(debounceMs))
            }
            guard let self, !Task.isCancelled else { return }

            if !needsCaptureReset && self.isRunning && !self.isStopping {
                // Make-Before-Break: establish new Gemini WebSocket while keeping live audio capture uninterrupted (0 ms blackout)
                let oldClient = self.client
                let candidates = self.candidateModelsForCurrentMode()
                var nextClient: GeminiLiveTranslateClient?
                for modelName in candidates {
                    self.activeModelName = modelName
                    let attempt = self.makeClient(modelID: modelName, resumptionHandle: nil, includeSessionResumption: self.sessionResumptionSupported)
                    do {
                        try await attempt.connect()
                        if Task.isCancelled || self.isStopping { attempt.close(); return }
                        nextClient = attempt
                        break
                    } catch {
                        attempt.close()
                    }
                }
                if let nextClient, !Task.isCancelled, self.isRunning, !self.isStopping {
                    self.client = nextClient
                    self.syncAudioRoutingFlags()
                    oldClient?.close()
                    self.isRestarting = false
                    let targetInfo = self.settings.sessionMode == .translate
                        ? " → \(TranslationLanguage.normalizeCode(self.settings.targetLanguageCode))"
                        : ""
                    self.updateStatus("已无缝切换 (\(nextClient.shortModelName)\(targetInfo))", level: .running, log: true)
                    return
                }
            }

            await self.stop(preserveError: false, keepWindowForRestart: true)
            guard !Task.isCancelled else { return }
            await self.start()
            self.isRestarting = false
        }
    }

    private func updateAudioPlayerVolume() {
        let volume = settings.effectiveOutputMuted ? 0.0 : settings.audioPlayerVolume
        audioPlayer.setVolume(Float(volume))
        syncAudioRoutingFlags()
    }

    private func handleClientStatus(_ message: String) {
        let lowered = message.lowercased()
        if lowered.contains("error") || lowered.contains("failed") || lowered.contains("closed") || lowered.contains("disconnected") {
            let presentation = Self.diagnoseError(message)
            lastError = presentation
            updateStatus(message, level: .error, log: true)
        } else if lowered.contains("connected") || lowered.contains("ready") || lowered.contains("receiving") || lowered.contains("speaking") {
            lastError = nil
            updateStatus(message, level: .running, log: false)
        } else {
            updateStatus(message, level: isRunning ? .running : .connecting, log: false)
        }
    }

    private func updateStatus(_ message: String, level: LiveStatusLevel, log: Bool) {
        statusMessage = message
        statusLevel = level
        if log {
            appendLog(message, level: level == .error ? .error : .info)
        }
    }

    private func appendLog(_ message: String, level: LogLevel) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        logs.append(LogEntry(message: trimmed, level: level))
        if logs.count > 400 {
            logs.removeFirst(logs.count - 400)
        }
    }

    // MARK: - Transcript Sessions

    private func beginTranscriptSession() {
        let targetDesc = settings.sessionMode == .translate
            ? TranslationLanguage.name(for: settings.targetLanguageCode)
            : "Gemini 4 Live (\(settings.liveChatVoiceName))"
        let session = TranscriptSession(
            id: UUID(),
            startedAt: Date(),
            endedAt: nil,
            targetLanguage: targetDesc,
            audioSource: settings.effectiveAudioSource.title,
            sessionMode: settings.sessionMode,
            lines: []
        )
        currentSessionID = session.id
        transcriptSessions.insert(session, at: 0)
    }

    private func finishTranscriptSession() {
        guard let sessionID = currentSessionID,
              let index = transcriptSessions.firstIndex(where: { $0.id == sessionID }) else { return }

        let sessionMode = transcriptSessions[index].effectiveMode
        var outputLines: [TranscriptLine] = []

        if sessionMode == .translate {
            if !captionDraft.isEmpty || !originalDraft.isEmpty || !completedOriginalSentences.isEmpty {
                let original = (completedOriginalSentences + (originalDraft.isEmpty ? [] : [originalDraft])).joined(separator: " ")
                if !captionDraft.isEmpty || !original.isEmpty {
                    appendCaptionLine(CaptionLine(
                        text: captionDraft.isEmpty ? original : captionDraft,
                        originalText: original.isEmpty ? nil : original,
                        languageCode: settings.targetLanguageCode,
                        kind: .output
                    ))
                }
                captionDraft = ""
                originalDraft = ""
                completedOriginalSentences.removeAll()
                invalidateSubtitleItemsCache()
            }

            outputLines = captions
                .filter { $0.kind == .output }
                .map { TranscriptLine(id: $0.id, text: $0.text, originalText: $0.originalText, languageCode: $0.languageCode, timestamp: $0.timestamp) }
        } else {
            commitLiveUserDraftIfNeeded()
            commitLiveModelDraftIfNeeded()
            var pendingUser: String?
            for msg in chatMessages {
                if msg.role == .user {
                    if let prevUser = pendingUser {
                        outputLines.append(TranscriptLine(text: "", originalText: prevUser, languageCode: nil, timestamp: msg.timestamp))
                    }
                    pendingUser = msg.text
                } else {
                    outputLines.append(TranscriptLine(id: msg.id, text: msg.text, originalText: pendingUser, languageCode: nil, timestamp: msg.timestamp))
                    pendingUser = nil
                }
            }
            if let trailingUser = pendingUser {
                outputLines.append(TranscriptLine(text: "", originalText: trailingUser, languageCode: nil))
            }
        }

        var session = transcriptSessions[index]
        session.lines = outputLines
        session.endedAt = Date()
        transcriptSessions[index] = session
        currentSessionID = nil
        saveTranscriptSessions()
    }

    func deleteTranscriptSession(_ session: TranscriptSession) {
        transcriptSessions.removeAll { $0.id == session.id }
        saveTranscriptSessions()
    }

    func deleteTranscriptHistory(for mode: LiveSessionMode) {
        transcriptSessions.removeAll { $0.effectiveMode == mode && $0.endedAt != nil }
        saveTranscriptSessions()
    }

    private func saveTranscriptSessions() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let snapshot = transcriptSessions
        let targetURL = transcriptsURL
        persistenceQueue.async {
            Self.writeCodableAtomic(snapshot, to: targetURL)
        }
    }

    private func loadTranscriptSessions() {
        guard let data = try? Data(contentsOf: transcriptsURL),
              let decoded = try? JSONDecoder().decode([TranscriptSession].self, from: data) else { return }
        transcriptSessions = decoded
    }

    func refreshAvailableMicrophones() {
        availableMicrophones = AudioDeviceManager.getInputDevices()
    }

    private func startListeningForDeviceChanges() {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshAvailableMicrophones()
            }
        }

        self.propertyListenerBlock = block

        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            DispatchQueue.main,
            block
        )
    }

    deinit {
        if let block = propertyListenerBlock {
            var propertyAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &propertyAddress,
                DispatchQueue.main,
                block
            )
        }
    }
}

enum SettingsTab: Hashable {
    case dictation
    case dictationOptions
    case rewrite
    case dictionary
    case floatingWindow
    case caption
    case liveChat
    case provider
    case transcripts
    case logs
}

extension AppMode {
    var homeTab: SettingsTab {
        switch self {
        case .dictation: .dictation
        case .translate: .caption
        case .conversation: .liveChat
        }
    }

    var detailTab: SettingsTab { self == .dictation ? .dictionary : .floatingWindow }
}

enum ErrorActionKind: Equatable {
    case openAPIKeySettings
    case openScreenRecordingPrivacy
    case openMicrophonePrivacy
    case openLogs
}

struct AppErrorPresentation: Equatable {
    let title: String
    let detail: String
    let actionTitle: String
    let action: ErrorActionKind
}

enum LiveStatusLevel {
    case stopped
    case connecting
    case running
    case error
}

enum LogLevel {
    case info
    case error
}

struct LogEntry: Identifiable, Equatable {
    let id = UUID()
    let timestamp = Date()
    let message: String
    let level: LogLevel
}

enum CaptionKind {
    case input
    case output
}

struct CaptionLine: Identifiable, Equatable {
    let id: UUID
    let text: String
    let originalText: String?
    let languageCode: String?
    let kind: CaptionKind
    let timestamp: Date

    init(id: UUID = UUID(), text: String, originalText: String? = nil, languageCode: String?, kind: CaptionKind, timestamp: Date = Date()) {
        self.id = id
        self.text = text
        self.originalText = originalText
        self.languageCode = languageCode
        self.kind = kind
        self.timestamp = timestamp
    }
}

struct SubtitleRenderItem: Identifiable, Equatable {
    let id: String
    let original: String?
    let translated: String
    let isDraft: Bool
}

enum LiveChatRole: String, Codable, Equatable {
    case user
    case model
}

struct LiveChatMessage: Identifiable, Equatable {
    let id: UUID
    let role: LiveChatRole
    let text: String
    let timestamp: Date

    init(id: UUID = UUID(), role: LiveChatRole, text: String, timestamp: Date = Date()) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
    }
}
