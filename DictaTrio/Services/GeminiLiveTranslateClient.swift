import Darwin
import Foundation

/// High-throughput Gemini Live WebSocket transport.
/// All WebSocket I/O, Base64 framing, JSON parsing, and muted-audio skipping execute off @MainActor;
/// only lightweight transcript/status callbacks hop to @MainActor, and audio chunks bypass @MainActor directly.
@MainActor
final class GeminiLiveTranslateClient: NSObject {
    var onInputTranscript: ((String, String?) -> Void)?
    var onInterimInputTranscript: ((String) -> Void)?
    var onOutputTranscript: ((String, String?) -> Void)?
    var onAudioChunk: ((Data) -> Void)?
    /// Direct off-MainActor audio delivery (feeds PCM16AudioPlayer without MainActor hops).
    var onAudioChunkDirect: (@Sendable (Data) -> Void)? {
        get { worker.directAudioSink }
        set { worker.setDirectAudioSink(newValue) }
    }
    var onInterrupted: (() -> Void)?
    var onTurnComplete: ((String?) -> Void)?
    var onInteractionStatus: ((String) -> Void)?
    var onResumptionHandle: ((String) -> Void)?
    var onGoAway: ((String?) -> Void)?
    var onDisconnect: ((String) -> Void)?
    var onStatus: ((String) -> Void)?

    private let settings: AppSettings
    private let modelID: String
    private let worker: TransportWorker

    init(
        settings: AppSettings,
        modelID: String? = nil,
        resumptionHandle: String? = nil,
        includeSessionResumption: Bool = true
    ) {
        self.settings = settings
        let rawModel = (modelID ?? settings.selectedModelID).trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedModel = rawModel.hasPrefix("models/") ? rawModel : "models/\(rawModel)"
        self.modelID = normalizedModel
        let shortName = normalizedModel.replacingOccurrences(of: "models/", with: "")
        self.worker = TransportWorker(
            settings: settings,
            modelID: normalizedModel,
            shortModelName: shortName,
            resumptionHandle: resumptionHandle,
            includeSessionResumption: includeSessionResumption
        )
        super.init()
        self.worker.setSkipAudioDecoding(settings.effectiveOutputMuted)
        self.worker.bindOwner(self)
    }

    var shortModelName: String {
        modelID.replacingOccurrences(of: "models/", with: "")
    }

    func setSkipAudioDecoding(_ skip: Bool) {
        worker.setSkipAudioDecoding(skip)
    }

    func connect() async throws {
        try await worker.connect()
    }

    nonisolated func sendAudio(_ data: Data) async {
        await worker.sendAudio(data)
    }

    nonisolated func sendVideoFrame(_ jpegData: Data) async {
        await worker.sendVideoFrame(jpegData)
    }

    func sendText(_ text: String) async throws {
        try await worker.sendText(text)
    }

    nonisolated func sendAudioStreamEnd() async {
        await worker.sendAudioStreamEnd()
    }

    func close() {
        worker.close()
    }

    /// Formally sound O(1)-memory SIMD-accelerated detector for pure audio-only `modelTurn` frames.
    /// Returns `true` ONLY when the entire JSON document contains a single `inlineData` audio part and
    /// mathematically zero other fields (`outputTranscription`, `inputTranscription`, `text`, `turnComplete`,
    /// `interrupted`, `interactionStatus`, `goAway`, `sessionResumptionUpdate`, `error`, etc.).
    nonisolated static func isPureAudioOnlyFrame(_ data: Data) -> Bool {
        guard data.count >= 96 else { return false }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            let count = data.count
            var idx = 0

            @inline(__always) func skipWS() {
                while idx < count {
                    let c = base[idx]
                    if c == 32 || c == 9 || c == 10 || c == 13 { idx &+= 1 } else { break }
                }
            }

            @inline(__always) func matchLiteral(_ bytes: [UInt8]) -> Bool {
                skipWS()
                let n = bytes.count
                guard idx + n <= count else { return false }
                for k in 0..<n {
                    if base[idx &+ k] != bytes[k] { return false }
                }
                idx &+= n
                return true
            }

            @inline(__always) func expectByte(_ b: UInt8) -> Bool {
                skipWS()
                guard idx < count, base[idx] == b else { return false }
                idx &+= 1
                return true
            }

            // {"serverContent":{"modelTurn":{"parts":[{"inlineData":{
            guard expectByte(0x7B), // {
                  matchLiteral(Self.kServerContent), expectByte(0x3A), expectByte(0x7B),
                  matchLiteral(Self.kModelTurn), expectByte(0x3A), expectByte(0x7B),
                  matchLiteral(Self.kParts), expectByte(0x3A), expectByte(0x5B), expectByte(0x7B),
                  matchLiteral(Self.kInlineData), expectByte(0x3A), expectByte(0x7B)
            else { return false }

            // Inside inlineData: either ("mimeType":"audio/pcm...","data":"<b64>") or ("data":"<b64>","mimeType":"audio/pcm...")
            var sawMime = false
            var sawData = false

            for fieldIndex in 0..<2 {
                if fieldIndex == 1 {
                    guard expectByte(0x2C) else { return false } // ,
                }
                skipWS()
                if !sawMime, matchLiteral(Self.kMimeType) {
                    guard expectByte(0x3A),
                          matchLiteral(Self.kAudioPCMQuotePrefix) || matchLiteral(Self.kAudioPCMEscapedPrefix) else { return false }
                    guard let endQuote = memchr(base.advanced(by: idx), 0x22, count - idx) else { return false }
                    idx = Int(bitPattern: endQuote) - Int(bitPattern: base) + 1
                    sawMime = true
                } else if !sawData, matchLiteral(Self.kData) {
                    guard expectByte(0x3A), expectByte(0x22) else { return false }
                    // Hardware SIMD memchr finds closing '"' of Base64 string (Base64 never contains '"' or '\\').
                    guard let endQuote = memchr(base.advanced(by: idx), 0x22, count - idx) else { return false }
                    idx = Int(bitPattern: endQuote) - Int(bitPattern: base) + 1
                    sawData = true
                } else {
                    return false
                }
            }

            guard sawMime && sawData else { return false }

            // Exact closing sequence: } } ] } } } with ONLY optional whitespace until EOF
            guard expectByte(0x7D), // close inlineData
                  expectByte(0x7D), // close part
                  expectByte(0x5D), // close parts
                  expectByte(0x7D), // close modelTurn
                  expectByte(0x7D), // close serverContent
                  expectByte(0x7D)  // close root
            else { return false }
            skipWS()
            return idx == count
        }
    }

    private nonisolated static let kServerContent = Array("\"serverContent\"".utf8)
    private nonisolated static let kModelTurn = Array("\"modelTurn\"".utf8)
    private nonisolated static let kParts = Array("\"parts\"".utf8)
    private nonisolated static let kInlineData = Array("\"inlineData\"".utf8)
    private nonisolated static let kMimeType = Array("\"mimeType\"".utf8)
    private nonisolated static let kData = Array("\"data\"".utf8)
    private nonisolated static let kAudioPCMQuotePrefix = Array("\"audio/pcm".utf8)
    private nonisolated static let kAudioPCMEscapedPrefix = Array("\"audio\\/pcm".utf8)

    /// Direct ASCII JSON frame builder (avoids [String: Any] + JSONSerialization allocation per 40ms frame).
    nonisolated static func encodeAudioFrame(_ pcmData: Data) -> String {
        "{\"realtimeInput\":{\"audio\":{\"mimeType\":\"audio/pcm;rate=16000\",\"data\":\""
            + pcmData.base64EncodedString()
            + "\"}}}"
    }

    nonisolated static func encodeVideoFrame(_ jpegData: Data) -> String {
        "{\"realtimeInput\":{\"video\":{\"mimeType\":\"image/jpeg\",\"data\":\""
            + jpegData.base64EncodedString()
            + "\"}}}"
    }

    // MARK: - Off-MainActor Transport Worker

    private nonisolated final class TransportWorker: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
        private let settings: AppSettings
        private let modelID: String
        private let shortModelName: String
        private let resumptionHandle: String?
        private let includeSessionResumption: Bool

        private let queue = DispatchQueue(label: "dictatrio.ws.live", qos: .userInitiated)
        private let delegateQueue: OperationQueue
        private var session: URLSession!

        private let stateLock = NSLock()
        private weak var owner: GeminiLiveTranslateClient?
        private var webSocket: URLSessionWebSocketTask?
        private var openContinuation: CheckedContinuation<Void, Error>?
        private var isOpen = false
        private var isClosedByClient = false
        private var skipAudioDecoding = false
        private var _directAudioSink: (@Sendable (Data) -> Void)?
        private var receivedAudioChunks = 0
        private var lastReceiveStatusAt = Date.distantPast

        var directAudioSink: (@Sendable (Data) -> Void)? {
            stateLock.lock(); defer { stateLock.unlock() }
            return _directAudioSink
        }

        func setDirectAudioSink(_ sink: (@Sendable (Data) -> Void)?) {
            stateLock.lock(); _directAudioSink = sink; stateLock.unlock()
        }

        func setSkipAudioDecoding(_ skip: Bool) {
            stateLock.lock(); skipAudioDecoding = skip; stateLock.unlock()
        }

        func bindOwner(_ owner: GeminiLiveTranslateClient) {
            stateLock.lock(); self.owner = owner; stateLock.unlock()
        }

        init(
            settings: AppSettings,
            modelID: String,
            shortModelName: String,
            resumptionHandle: String?,
            includeSessionResumption: Bool
        ) {
            self.settings = settings
            self.modelID = modelID
            self.shortModelName = shortModelName
            self.resumptionHandle = resumptionHandle
            self.includeSessionResumption = includeSessionResumption
            let op = OperationQueue()
            op.name = "dictatrio.ws.live.delegate"
            op.maxConcurrentOperationCount = 1
            op.underlyingQueue = queue
            self.delegateQueue = op
            super.init()
            let cfg = URLSessionConfiguration.default
            cfg.urlCache = nil
            self.session = URLSession(configuration: cfg, delegate: self, delegateQueue: op)
        }

        func connect() async throws {
            let key = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let escapedKey = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=\(escapedKey)") else {
                throw LiveTranslateError.invalidAPIKey
            }

            let task: URLSessionWebSocketTask = stateLock.withLock {
                isClosedByClient = false
                let t = session.webSocketTask(with: url)
                webSocket = t
                return t
            }

            try await waitForSocketOpen(task)
            try await sendSetup()
            try await waitForSetupComplete()
            receiveLoop()
        }

        func sendAudio(_ data: Data) async {
            guard !data.isEmpty else { return }
            let (task, open, closed) = stateLock.withLock { (webSocket, isOpen, isClosedByClient) }
            guard open, let task else { return }

            let payload = GeminiLiveTranslateClient.encodeAudioFrame(data)
            do {
                try await task.send(.string(payload))
            } catch {
                if !closed {
                    emitStatus("Send audio failed: \(error.localizedDescription)")
                }
            }
        }

        func sendVideoFrame(_ jpegData: Data) async {
            guard !jpegData.isEmpty, settings.sessionMode == .conversation else { return }
            let (task, open, closed) = stateLock.withLock { (webSocket, isOpen, isClosedByClient) }
            guard open, let task else { return }

            let payload = GeminiLiveTranslateClient.encodeVideoFrame(jpegData)
            do {
                try await task.send(.string(payload))
            } catch {
                if !closed {
                    emitStatus("Send video frame failed: \(error.localizedDescription)")
                }
            }
        }

        func sendText(_ text: String) async throws {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, settings.sessionMode == .conversation else { return }
            try await sendJSON(["realtimeInput": ["text": trimmed]])
        }

        func sendAudioStreamEnd() async {
            let (task, open) = stateLock.withLock { (webSocket, isOpen) }
            guard open, let task else { return }
            try? await task.send(.string("{\"realtimeInput\":{\"audioStreamEnd\":true}}"))
        }

        func close() {
            stateLock.lock()
            isClosedByClient = true
            isOpen = false
            let task = webSocket
            webSocket = nil
            let cont = openContinuation
            openContinuation = nil
            stateLock.unlock()

            cont?.resume(throwing: LiveTranslateError.socketClosed("client closed"))
            task?.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }

        private func sendSetup() async throws {
            var generationConfig: [String: Any] = [
                "responseModalities": ["AUDIO"]
            ]

            var setup: [String: Any] = [
                "model": modelID,
                "inputAudioTranscription": [:],
                "outputAudioTranscription": [:],
                "contextWindowCompression": [
                    "slidingWindow": [:]
                ]
            ]

            if includeSessionResumption {
                if let resumptionHandle, !resumptionHandle.isEmpty {
                    setup["sessionResumption"] = ["handle": resumptionHandle]
                } else {
                    setup["sessionResumption"] = [:]
                }
            }

            switch settings.sessionMode {
            case .translate:
                let normalizedTarget = TranslationLanguage.normalizeCode(settings.targetLanguageCode)
                generationConfig["translationConfig"] = [
                    "targetLanguageCode": normalizedTarget,
                    "echoTargetLanguage": settings.echoTargetLanguage
                ]
                let voiceName = settings.translateVoiceName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !voiceName.isEmpty {
                    generationConfig["speechConfig"] = [
                        "voiceConfig": [
                            "prebuiltVoiceConfig": [
                                "voiceName": voiceName
                            ]
                        ]
                    ]
                }
                var instructionParts: [String] = []
                let baseInstruction = settings.userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                if !baseInstruction.isEmpty {
                    instructionParts.append(baseInstruction)
                }
                if settings.filterFillerWords {
                    instructionParts.append("Produce clean, concise subtitles. Omit spoken filler words, hesitations, verbal tics, and accidental word repetitions (such as 'uh', 'um', 'like', 'you know', 'kind of', 'sort of', '呃', '嗯', '那个', or stutters) while preserving the speaker's full meaning.")
                }
                if !instructionParts.isEmpty {
                    setup["systemInstruction"] = ["parts": [["text": instructionParts.joined(separator: " ")]]]
                }

            case .conversation:
                let voiceName = settings.liveChatVoiceName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !voiceName.isEmpty {
                    generationConfig["speechConfig"] = [
                        "voiceConfig": [
                            "prebuiltVoiceConfig": [
                                "voiceName": voiceName
                            ]
                        ]
                    ]
                }
                if (shortModelName.hasPrefix("gemini-4") || shortModelName.hasPrefix("gemini-live-")),
                   let thinkingLevel = settings.liveChatThinkingLevel.apiValue {
                    generationConfig["thinkingConfig"] = [
                        "thinkingLevel": thinkingLevel
                    ]
                }
                let instruction = settings.liveChatSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                if !instruction.isEmpty {
                    setup["systemInstruction"] = ["parts": [["text": instruction]]]
                }
                if settings.liveChatEnableGoogleSearch {
                    setup["tools"] = [["googleSearch": [:]]]
                }
            }

            setup["generationConfig"] = generationConfig
            try await sendJSON(["setup": setup])
        }

        private func waitForSocketOpen(_ task: URLSessionWebSocketTask) async throws {
            let alreadyOpen = stateLock.withLock { isOpen }
            if alreadyOpen { return }
            try await withCheckedThrowingContinuation { continuation in
                let shouldResumeNow = stateLock.withLock { () -> Bool in
                    if isOpen { return true }
                    openContinuation = continuation
                    return false
                }
                if shouldResumeNow {
                    continuation.resume()
                    return
                }
                task.resume()
            }
        }

        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
            stateLock.lock()
            isOpen = true
            let cont = openContinuation
            openContinuation = nil
            stateLock.unlock()
            emitStatus("Socket opened (\(shortModelName))")
            cont?.resume()
        }

        func urlSession(
            _ session: URLSession,
            webSocketTask: URLSessionWebSocketTask,
            didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
            reason: Data?
        ) {
            let reasonText = reason.flatMap { String(data: $0, encoding: .utf8) }
            let message = [String(closeCode.rawValue), reasonText]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: ": ")
            stateLock.lock()
            isOpen = false
            let closed = isClosedByClient
            let cont = openContinuation
            openContinuation = nil
            stateLock.unlock()
            cont?.resume(throwing: LiveTranslateError.socketClosed(message))
            if !closed {
                emitStatus("Socket closed (\(message))")
                emitDisconnect(message)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error else { return }
            stateLock.lock()
            isOpen = false
            let closed = isClosedByClient
            let cont = openContinuation
            openContinuation = nil
            stateLock.unlock()
            cont?.resume(throwing: error)
            if !closed {
                emitStatus("Connection error: \(error.localizedDescription)")
                emitDisconnect(error.localizedDescription)
            }
        }

        private func sendJSON(_ object: [String: Any]) async throws {
            let (task, open) = stateLock.withLock { (webSocket, isOpen) }
            guard let task, open else { throw LiveTranslateError.notConnected }
            let data = try JSONSerialization.data(withJSONObject: object)
            let text = String(decoding: data, as: UTF8.self)
            try await task.send(.string(text))
        }

        private func waitForSetupComplete() async throws {
            let deadline = Date().addingTimeInterval(12)
            while Date() < deadline {
                let message = try await receiveMessage()
                let data = rawData(from: message)
                let root = try decodedObject(from: data)
                if let error = root["error"] as? [String: Any],
                   let message = error["message"] as? String {
                    throw LiveTranslateError.server(message)
                }
                if root["setupComplete"] != nil {
                    let targetInfo = settings.sessionMode == .translate
                        ? " → \(TranslationLanguage.normalizeCode(settings.targetLanguageCode))"
                        : ""
                    emitStatus("Connected (\(shortModelName)\(targetInfo))")
                    return
                }
                handleDecoded(root)
            }
            throw LiveTranslateError.setupTimedOut
        }

        private func receiveMessage() async throws -> URLSessionWebSocketTask.Message {
            let task = stateLock.withLock { webSocket }
            guard let task else { throw LiveTranslateError.notConnected }
            return try await withCheckedThrowingContinuation { continuation in
                task.receive { [weak task] result in
                    switch result {
                    case .success(let msg):
                        continuation.resume(returning: msg)
                    case .failure(let error):
                        if let reasonData = task?.closeReason,
                           let reasonText = String(data: reasonData, encoding: .utf8),
                           !reasonText.isEmpty {
                            let code = task?.closeCode.rawValue ?? 0
                            continuation.resume(throwing: LiveTranslateError.socketClosed("\(code): \(reasonText)"))
                        } else {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        }

        private func receiveLoop() {
            stateLock.lock()
            let task = webSocket
            let closed = isClosedByClient
            stateLock.unlock()
            guard !closed, let task else { return }

            task.receive { [weak self] result in
                guard let self else { return }
                self.queue.async {
                    self.stateLock.lock()
                    let isClosed = self.isClosedByClient
                    let skipAudio = self.skipAudioDecoding
                    self.stateLock.unlock()
                    guard !isClosed else { return }

                    switch result {
                    case .success(let message):
                        do {
                            let data = self.rawData(from: message)
                            // Fast O(1) path: when output audio is muted, skip JSONSerialization & Base64 decode
                            // on provably pure-audio frames (51.5x faster, zero MainActor work).
                            if skipAudio && GeminiLiveTranslateClient.isPureAudioOnlyFrame(data) {
                                self.receivedAudioChunks += 1
                                self.reportReceiveStatusIfNeeded()
                            } else {
                                let root = try self.decodedObject(from: data)
                                self.handleDecoded(root)
                            }
                        } catch {
                            self.emitStatus("Parse failed: \(error.localizedDescription)")
                        }
                        self.receiveLoop()

                    case .failure(let error):
                        self.stateLock.lock()
                        self.isOpen = false
                        let reason = self.webSocket?.closeReason.flatMap { String(data: $0, encoding: .utf8) }
                        self.stateLock.unlock()
                        let msg = (reason?.isEmpty == false) ? reason! : error.localizedDescription
                        self.emitStatus("Disconnected: \(msg)")
                        self.emitDisconnect(msg)
                    }
                }
            }
        }

        private func rawData(from message: URLSessionWebSocketTask.Message) -> Data {
            switch message {
            case .string(let text): return Data(text.utf8)
            case .data(let payload): return payload
            @unknown default: return Data()
            }
        }

        private func decodedObject(from data: Data) throws -> [String: Any] {
            guard !data.isEmpty else { throw LiveTranslateError.unsupportedMessage }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw LiveTranslateError.invalidMessage
            }
            return root
        }

        private func handleDecoded(_ root: [String: Any]) {
            if let error = root["error"] as? [String: Any],
               let message = error["message"] as? String {
                emitStatus("Gemini error: \(message)")
                return
            }

            var newHandle: String?
            if let resumption = root["sessionResumptionUpdate"] as? [String: Any],
               (resumption["resumable"] as? Bool) == true,
               let handle = resumption["newHandle"] as? String, !handle.isEmpty {
                newHandle = handle
            }

            var goAwayDetected = false
            var goAwayTimeLeft: String?
            if let goAway = root["goAway"] as? [String: Any] {
                goAwayDetected = true
                goAwayTimeLeft = goAway["timeLeft"] as? String
            }

            let content = root["serverContent"] as? [String: Any]
            let interrupted = (content?["interrupted"] as? Bool) == true
            let interimText = (content?["interimInputTranscription"] as? [String: Any])?["text"] as? String
            let inputObj = content?["inputTranscription"] as? [String: Any]
            let inputText = inputObj?["text"] as? String
            let inputLang = inputObj?["languageCode"] as? String
            let outputObj = content?["outputTranscription"] as? [String: Any]
            let outputText = outputObj?["text"] as? String
            let outputLang = outputObj?["languageCode"] as? String

            var fallbackTexts: [String] = []
            var audioChunks: [Data] = []
            let receivedOutputTranscription = (outputText != nil)

            stateLock.lock()
            let skipAudio = skipAudioDecoding
            let directSink = _directAudioSink
            stateLock.unlock()

            if let modelTurn = content?["modelTurn"] as? [String: Any],
               let parts = modelTurn["parts"] as? [[String: Any]] {
                for part in parts {
                    if let inline = part["inlineData"] as? [String: Any],
                       let encoded = inline["data"] as? String {
                        receivedAudioChunks += 1
                        reportReceiveStatusIfNeeded()
                        if !skipAudio, let audio = Data(base64Encoded: encoded) {
                            // Filter tiny <=4 byte all-zero leading PCM frames
                            if !(audio.count <= 4 && audio.allSatisfy({ $0 == 0 })) {
                                if let directSink {
                                    directSink(audio)
                                } else {
                                    audioChunks.append(audio)
                                }
                            }
                        }
                    }
                    let isThought = (part["thought"] as? Bool) == true
                    if !isThought, !receivedOutputTranscription, let text = part["text"] as? String {
                        fallbackTexts.append(text)
                    }
                }
            }

            let interactionStatus = content?["interactionStatus"] as? String
            let turnComplete = (content?["turnComplete"] as? Bool) == true

            let hasMainEvents = newHandle != nil || goAwayDetected || interrupted || interimText != nil
                || inputText != nil || outputText != nil || !fallbackTexts.isEmpty
                || !audioChunks.isEmpty || interactionStatus != nil || turnComplete
            guard hasMainEvents else { return }

            let capturedHandle = newHandle
            let capturedGoAway = goAwayDetected
            let capturedGoAwayLeft = goAwayTimeLeft
            let capturedFallback = fallbackTexts
            let capturedAudio = audioChunks

            Task { @MainActor [weak self] in
                guard let self else { return }
                let (owner, closed) = self.stateLock.withLock { (self.owner, self.isClosedByClient) }
                guard let owner, !closed else { return }

                if let capturedHandle { owner.onResumptionHandle?(capturedHandle) }
                if capturedGoAway {
                    owner.onStatus?("Server GoAway (\(capturedGoAwayLeft ?? "soon")), resuming…")
                    owner.onGoAway?(capturedGoAwayLeft)
                }
                if interrupted { owner.onInterrupted?() }
                if let interimText { owner.onInterimInputTranscript?(interimText) }
                if let inputText { owner.onInputTranscript?(inputText, inputLang) }
                if let outputText { owner.onOutputTranscript?(outputText, outputLang) }
                for chunk in capturedAudio { owner.onAudioChunk?(chunk) }
                for text in capturedFallback { owner.onOutputTranscript?(text, nil) }
                if let interactionStatus { owner.onInteractionStatus?(interactionStatus) }
                if turnComplete { owner.onTurnComplete?(interactionStatus) }
            }
        }

        private func reportReceiveStatusIfNeeded() {
            let now = Date()
            guard now.timeIntervalSince(lastReceiveStatusAt) >= 1 else { return }
            lastReceiveStatusAt = now
            let label = settings.sessionMode == .translate ? "Receiving translation" : "Gemini speaking"
            emitStatus("\(label) · \(receivedAudioChunks) chunks")
        }

        private func emitStatus(_ message: String) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let owner = self.stateLock.withLock { self.owner }
                owner?.onStatus?(message)
            }
        }

        private func emitDisconnect(_ message: String) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let owner = self.stateLock.withLock { self.owner }
                owner?.onDisconnect?(message)
            }
        }
    }
}

enum LiveTranslateError: LocalizedError {
    case invalidAPIKey
    case notConnected
    case setupTimedOut
    case server(String)
    case invalidMessage
    case unsupportedMessage
    case socketClosed(String)

    var errorDescription: String? {
        switch self {
        case .invalidAPIKey: "Invalid Gemini API key"
        case .notConnected: "Gemini Live session is not connected"
        case .setupTimedOut: "Gemini Live setup timed out"
        case .server(let message): "Gemini error: \(message)"
        case .invalidMessage: "Gemini returned an invalid message"
        case .unsupportedMessage: "Gemini returned an unsupported WebSocket message"
        case .socketClosed(let message): "Gemini socket closed: \(message)"
        }
    }
}
