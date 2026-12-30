import AVFoundation
import Foundation
import Speech

/// On-device Apple Neural Engine (ANE) streaming recognizer via SFSpeechRecognizer.
/// Strictly requires on-device execution and never triggers unprompted system permission sheets.
nonisolated final class OnDeviceSpeechRecognizer: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latestText = ""
    private var isFinished = false
    private var isActive = false
    private var waiters: [CheckedContinuation<String?, Never>] = []

    static var authorizationStatus: SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    static var isAuthorized: Bool {
        authorizationStatus == .authorized
    }

    static func requestAuthorization() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    static func supportsOnDevice(languageHint: String) -> Bool {
        resolveRecognizer(languageHint: languageHint) != nil
    }

    private static func resolveRecognizer(languageHint: String) -> SFSpeechRecognizer? {
        let trimmed = languageHint.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidates: [Locale] = []
        if !trimmed.isEmpty {
            candidates.append(Locale(identifier: trimmed))
        }
        candidates.append(Locale.current)
        candidates.append(Locale(identifier: "zh-CN"))
        candidates.append(Locale(identifier: "en-US"))

        var seen = Set<String>()
        for locale in candidates {
            guard seen.insert(locale.identifier).inserted else { continue }
            if let recognizer = SFSpeechRecognizer(locale: locale),
               recognizer.isAvailable,
               recognizer.supportsOnDeviceRecognition {
                return recognizer
            }
        }
        return nil
    }

    @discardableResult
    func start(
        languageHint: String,
        contextualStrings: [String] = [],
        onPartial: @escaping @Sendable (String) -> Void
    ) -> Bool {
        guard Self.isAuthorized, let recognizer = Self.resolveRecognizer(languageHint: languageHint) else {
            return false
        }

        let recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        recognitionRequest.requiresOnDeviceRecognition = true
        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.addsPunctuation = true
        if !contextualStrings.isEmpty {
            recognitionRequest.contextualStrings = Array(contextualStrings.prefix(100))
        }

        lock.lock()
        cancelLocked()
        request = recognitionRequest
        latestText = ""
        isFinished = false
        isActive = true
        lock.unlock()

        let recognitionTask = recognizer.recognitionTask(with: recognitionRequest) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                var toResume: [CheckedContinuation<String?, Never>] = []
                var finalOutput: String?
                self.lock.lock()
                if !text.isEmpty {
                    self.latestText = text
                }
                if result.isFinal {
                    self.isFinished = true
                    self.isActive = false
                    finalOutput = self.latestText.isEmpty ? nil : self.latestText
                    toResume = self.waiters
                    self.waiters.removeAll()
                }
                self.lock.unlock()

                if !text.isEmpty {
                    onPartial(text)
                }
                for waiter in toResume {
                    waiter.resume(returning: finalOutput)
                }
            }

            if error != nil {
                var toResume: [CheckedContinuation<String?, Never>] = []
                var fallbackOutput: String?
                self.lock.lock()
                self.isFinished = true
                self.isActive = false
                fallbackOutput = self.latestText.isEmpty ? nil : self.latestText
                toResume = self.waiters
                self.waiters.removeAll()
                self.lock.unlock()

                for waiter in toResume {
                    waiter.resume(returning: fallbackOutput)
                }
            }
        }

        lock.lock()
        task = recognitionTask
        lock.unlock()
        return true
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let activeRequest = isActive ? request : nil
        lock.unlock()
        activeRequest?.append(buffer)
    }

    func finish(timeoutMs: Int = 380) async -> String? {
        let initial: (request: SFSpeechAudioBufferRecognitionRequest?, done: Bool, text: String?) = lock.withLock {
            if isFinished {
                return (nil, true, latestText.isEmpty ? nil : latestText)
            }
            return (request, false, nil)
        }
        if initial.done { return initial.text }
        initial.request?.endAudio()

        let result: String? = await withCheckedContinuation { continuation in
            let immediate: (done: Bool, text: String?) = lock.withLock {
                if isFinished {
                    return (true, latestText.isEmpty ? nil : latestText)
                }
                waiters.append(continuation)
                return (false, nil)
            }
            if immediate.done {
                continuation.resume(returning: immediate.text)
                return
            }

            Task.detached(priority: .userInitiated) { [weak self] in
                try? await Task.sleep(for: .milliseconds(timeoutMs))
                guard let self else { return }
                let (toResume, snapshot): ([CheckedContinuation<String?, Never>], String?) = self.lock.withLock {
                    guard !self.waiters.isEmpty else { return ([], nil) }
                    let snap = self.latestText.isEmpty ? nil : self.latestText
                    let pending = self.waiters
                    self.waiters.removeAll()
                    self.isFinished = true
                    self.isActive = false
                    return (pending, snap)
                }
                for waiter in toResume {
                    waiter.resume(returning: snapshot)
                }
            }
        }

        cancel()
        return result
    }

    func cancel() {
        lock.lock()
        let toResume = cancelLocked()
        lock.unlock()
        for waiter in toResume {
            waiter.resume(returning: nil)
        }
    }

    @discardableResult
    private func cancelLocked() -> [CheckedContinuation<String?, Never>] {
        isActive = false
        isFinished = true
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        let pending = waiters
        waiters.removeAll()
        return pending
    }
}
