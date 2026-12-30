import AppKit
import Carbon.HIToolbox
import Foundation

@MainActor
enum VoiceInputSource {
    static let didChange = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
    static let enabledChanged = Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String)
    static let url = URL.homeDirectory.appending(path: "Library/Input Methods/LiveBuddyVoice.app")

    static func identifier(_ source: TISInputSource) -> String? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    static var current: TISInputSource? {
        TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
    }

    static var selected: Bool { current.flatMap(identifier) == VoiceBridge.inputID }

    static func find(_ id: String = VoiceBridge.inputID, includeDisabled: Bool = false) -> TISInputSource? {
        let properties = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(properties, includeDisabled)?.takeRetainedValue() else { return nil }
        return (list as! [TISInputSource]).first
    }

    static func enable() -> OSStatus {
        if find() != nil { return noErr }
        let status = TISRegisterInputSource(url as CFURL)
        guard let source = find(includeDisabled: true) else { return status == noErr ? OSStatus(paramErr) : status }
        return TISEnableInputSource(source)
    }

    static func select(_ id: String = VoiceBridge.inputID) -> Bool {
        guard let source = find(id) else { return false }
        return TISSelectInputSource(source) == noErr
    }
}

/// Lives for exactly one utterance. The previous source is retained only if we switched it.
@MainActor
final class VoiceInputTurn {
    private let pid: pid_t
    private var previous: TISInputSource?
    private var reservation: UUID?
    private var finished = false
    private var setup: Task<Bool, Never>?

    init?(pid: pid_t?, temporarilySwitch: Bool) {
        guard let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              !IsSecureEventInputEnabled() else { return nil }
        self.pid = pid
        if !VoiceInputSource.selected {
            guard temporarilySwitch, let current = VoiceInputSource.current, VoiceInputSource.select() else { return nil }
            previous = current
        }
    }

    private var valid: Bool {
        !finished && !Task.isCancelled && !IsSecureEventInputEnabled() &&
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    func beginPreparing() {
        guard setup == nil, !finished else { return }
        setup = Task { [weak self] in await self?.prepare() ?? false }
    }

    func prepare() async -> Bool {
        // IMK creates a client asynchronously on first activation, including a cold launch.
        // Wake immediately on bare activation / input-source notifications rather than sleeping blindly.
        let waiter = WakeupSignal()
        let center = DistributedNotificationCenter.default()
        let observers = [
            center.addObserver(forName: VoiceBridge.activatedNotification, object: nil, queue: nil) { _ in
                waiter.signal()
            },
            center.addObserver(forName: VoiceInputSource.didChange, object: nil, queue: nil) { _ in
                waiter.signal()
            }
        ]
        defer {
            for observer in observers { center.removeObserver(observer) }
            waiter.cancel()
        }

        let delaysMs = [12, 20, 30, 45]
        for attempt in 0..<24 {
            guard valid else { return false }
            if VoiceInputSource.selected, let id = await VoiceBridge.exchange(.init(pid: pid)) {
                guard valid, VoiceInputSource.selected else { return false }
                reservation = id
                return true
            }
            let delay = delaysMs[min(attempt, delaysMs.count - 1)]
            await waiter.wait(timeoutMs: delay)
        }
        return false
    }

    private nonisolated final class WakeupSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var signalled = false
        private var continuation: CheckedContinuation<Void, Never>?

        func signal() {
            lock.lock()
            if let cont = continuation {
                continuation = nil
                signalled = false
                lock.unlock()
                cont.resume()
            } else {
                signalled = true
                lock.unlock()
            }
        }

        func wait(timeoutMs: Int) async {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                lock.lock()
                if signalled {
                    signalled = false
                    lock.unlock()
                    cont.resume()
                    return
                }
                continuation = cont
                lock.unlock()

                Task.detached(priority: .userInitiated) { [weak self] in
                    try? await Task.sleep(for: .milliseconds(timeoutMs))
                    self?.resumeTimeout()
                }
            }
        }

        private func resumeTimeout() {
            lock.lock()
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume()
        }

        func cancel() {
            lock.lock()
            let cont = continuation
            continuation = nil
            signalled = false
            lock.unlock()
            cont?.resume()
        }
    }

    func insert(_ text: String) async -> Bool {
        if let setup, !(await setup.value) { return false }
        guard let id = reservation, valid, VoiceInputSource.selected, !text.isEmpty else { return false }
        reservation = nil
        return await VoiceBridge.exchange(.init(pid: pid, id: id, text: text)) == id
    }

    func finish() {
        guard !finished else { return }
        finished = true
        setup?.cancel()
        setup = nil
        if let previous, VoiceInputSource.selected { _ = TISSelectInputSource(previous) }
        previous = nil
        reservation = nil
    }
}
