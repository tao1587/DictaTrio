import Foundation

/// A manual-VAD streaming transcription client.
/// Uses a shared ephemeral URLSession (reusing DNS/TLS tickets without disk cache) and encodes/decodes
/// WebSocket frames off @MainActor while exposing deterministic @MainActor state & callbacks.
@MainActor
final class GeminiTranscribeClient {
    struct Config: Equatable, Sendable {
        let apiKey: String
        var modelID: String
        let mode: DictationTranscriptionMode
        var languageHint = ""
        var customVocabulary: [String] = []
        var sourceText: String?

        /// Keep the part outside Gemini's UTF-8 limit intact when replacing a large selection.
        var editSource: (sent: String, remainder: String)? {
            guard mode == .smart, let sourceText, !sourceText.isEmpty else { return nil }
            let bytes = sourceText.utf8
            guard bytes.count > 65_536 else { return (sourceText, "") }
            var end = bytes.index(bytes.startIndex, offsetBy: 65_536)
            while bytes[end] & 0xc0 == 0x80 { end = bytes.index(before: end) }
            return (String(decoding: bytes[..<end], as: UTF8.self), String(decoding: bytes[end...], as: UTF8.self))
        }

        var setupPayload: [String: Any] {
            let model = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
            var transcription: [String: Any] = ["mode": mode.apiValue]
            let hint = languageHint.trimmingCharacters(in: .whitespacesAndNewlines)
            if !hint.isEmpty { transcription["languageCodes"] = [hint] }
            if !customVocabulary.isEmpty { transcription["customVocabulary"] = Array(customVocabulary.prefix(1000)) }
            if let editSource { transcription["sourceText"] = editSource.sent }
            return ["setup": [
                "model": model.hasPrefix("models/") ? model : "models/\(model)",
                "generationConfig": ["responseModalities": [String]()],
                "realtimeInputConfig": ["automaticActivityDetection": ["disabled": true]],
                "inputAudioTranscription": transcription
            ] as [String: Any]]
        }
    }

    private nonisolated static let sharedSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let opQueue = OperationQueue()
        opQueue.name = "dictatrio.ws.transcribe"
        opQueue.maxConcurrentOperationCount = 2
        return URLSession(configuration: cfg, delegate: nil, delegateQueue: opQueue)
    }()

    let config: Config
    var onInterimTranscript: ((String) -> Void)?
    var onFinalTranscript: ((String) -> Void)?
    var onError: (() -> Void)?
    private(set) var didReceiveFinalInputTranscription = false
    private(set) var didTurnComplete = false
    private(set) var didReceiveSpeech = false
    private var didGenerationComplete = false
    private(set) var connectedAt = Date.distantPast
    // Transcribe Live can end a manual turn with generationComplete alone. Transcription
    // is delivered independently, so both orders must work, including on a fast connection.
    var hasCompletedTranscript: Bool {
        didReceiveFinalInputTranscription && (didTurnComplete || didGenerationComplete)
    }
    private(set) var isReady = false

    private var socket: URLSessionWebSocketTask?
    private var receiver: Task<Void, Never>?
    private var turnWaiter: CheckedContinuation<Bool, Never>?
    private var turnTimeout: Task<Void, Never>?

    init(config: Config) { self.config = config }

    func connect() async throws {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let url = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
        else { throw LiveTranslateError.invalidAPIKey }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let task = Self.sharedSession.webSocketTask(with: request)
        socket = task
        task.resume()
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.close()
        }
        defer { deadline.cancel() }
        do {
            try await sendJSON(config.setupPayload)
            while true {
                let root = try await Self.receiveDecoded(from: task)
                try Task.checkCancellation()
                if let error = root["error"] as? [String: Any] {
                    throw LiveTranslateError.server(error["message"] as? String ?? "")
                }
                if root["setupComplete"] != nil { break }
            }
        } catch {
            if task.closeCode == .policyViolation { throw LiveTranslateError.socketClosed("1008") }
            throw error
        }
        isReady = true
        connectedAt = Date()
        receiver = Task.detached(priority: .userInitiated) { [weak self, task] in
            while !Task.isCancelled {
                do {
                    let root = try await Self.receiveDecoded(from: task)
                    let box = UncheckedJSONBox(root)
                    let shouldContinue = await MainActor.run { [weak self] () -> Bool in
                        guard let self, self.isReady else { return false }
                        self.handle(box.value)
                        return self.isReady
                    }
                    if !shouldContinue { return }
                } catch {
                    await MainActor.run { [weak self] in
                        self?.disconnected()
                    }
                    return
                }
            }
        }
    }

    /// Safely resets turn flags for reusing a live socket in VERBATIM mode only.
    /// SMART mode accumulates prior turns on the server and MUST NEVER be reused across independent dictations.
    func resetForNextVerbatimTurn() -> Bool {
        guard isReady, config.mode == .verbatim, config.sourceText == nil,
              Date().timeIntervalSince(connectedAt) < 480 else { return false }
        didReceiveFinalInputTranscription = false
        didTurnComplete = false
        didGenerationComplete = false
        didReceiveSpeech = false
        onInterimTranscript = nil
        onFinalTranscript = nil
        onError = nil
        return true
    }

    func sendActivityStart() async throws {
        guard let socket else { throw LiveTranslateError.notConnected }
        try await Self.sendRawString("{\"realtimeInput\":{\"activityStart\":{}}}", on: socket)
    }

    func sendAudio(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        guard let socket else { throw LiveTranslateError.notConnected }
        // Encode Base64 + send off @MainActor without [String: Any] / JSONSerialization overhead
        try await Self.sendEncodedAudio(data, on: socket)
    }

    func sendActivityEnd() async throws {
        didTurnComplete = false
        didGenerationComplete = false
        guard let socket else { throw LiveTranslateError.notConnected }
        try await Self.sendRawString("{\"realtimeInput\":{\"activityEnd\":{}}}", on: socket)
    }

    func finishAudioTurn(timeoutSeconds: Double = 2.8) async throws -> Bool {
        try await sendActivityEnd()
        guard !hasCompletedTranscript, isReady else { return hasCompletedTranscript }
        return await withCheckedContinuation { waiter in
            turnWaiter = waiter
            turnTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard !Task.isCancelled else { return }
                self?.resolveTurn(false)
            }
        }
    }

    private func resolveTurn(_ completed: Bool) {
        turnTimeout?.cancel()
        turnTimeout = nil
        turnWaiter?.resume(returning: completed)
        turnWaiter = nil
    }

    func close() {
        isReady = false
        receiver?.cancel()
        receiver = nil
        resolveTurn(false)
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    private func disconnected() {
        guard isReady else { return }
        isReady = false
        resolveTurn(false)
        if !hasCompletedTranscript { onError?() }
    }

    private func sendJSON(_ object: [String: Any]) async throws {
        guard let socket else { throw LiveTranslateError.notConnected }
        let data = try JSONSerialization.data(withJSONObject: object)
        let text = String(decoding: data, as: UTF8.self)
        try await Self.sendRawString(text, on: socket)
    }

    private nonisolated static func sendRawString(_ text: String, on socket: URLSessionWebSocketTask) async throws {
        try await socket.send(.string(text))
    }

    private nonisolated static func sendEncodedAudio(_ data: Data, on socket: URLSessionWebSocketTask) async throws {
        let payload = "{\"realtimeInput\":{\"audio\":{\"mimeType\":\"audio/pcm;rate=16000\",\"data\":\""
            + data.base64EncodedString()
            + "\"}}}"
        try await socket.send(.string(payload))
    }

    private nonisolated static func receiveDecoded(from socket: URLSessionWebSocketTask) async throws -> [String: Any] {
        let data: Data
        switch try await socket.receive() {
        case .string(let text): data = Data(text.utf8)
        case .data(let payload): data = payload
        @unknown default: throw LiveTranslateError.unsupportedMessage
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LiveTranslateError.invalidMessage
        }
        return root
    }

    private nonisolated struct UncheckedJSONBox: @unchecked Sendable {
        let value: [String: Any]
        init(_ value: [String: Any]) { self.value = value }
    }

    func handle(_ root: [String: Any]) {
        if root["error"] != nil || root["goAway"] != nil {
            disconnected()
            return
        }
        guard let content = root["serverContent"] as? [String: Any] else { return }
        if let interim = content["interimInputTranscription"] as? [String: Any],
           let text = interim["text"] as? String {
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { didReceiveSpeech = true }
            onInterimTranscript?(text)
        }
        if let input = content["inputTranscription"] as? [String: Any] {
            // Protobuf JSON can omit an empty string on a spoken delete. An empty
            // object alone (silence or a metadata-only packet) must never delete text.
            if let text = input["text"] as? String {
                didReceiveFinalInputTranscription = true
                onFinalTranscript?(text)
            } else if input.isEmpty, didReceiveSpeech, config.mode == .smart, config.sourceText != nil {
                didReceiveFinalInputTranscription = true
                onFinalTranscript?("")
            }
        }
        if content["turnComplete"] as? Bool == true { didTurnComplete = true }
        if content["generationComplete"] as? Bool == true { didGenerationComplete = true }
        if hasCompletedTranscript { resolveTurn(true) }
    }
}
