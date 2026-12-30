import AppKit
import Carbon.HIToolbox

import OSLog

struct ShortcutChord: Hashable {
    let key: Int
    let modifiers: Int
    static let optionSpace = Self(key: kVK_Space, modifiers: optionKey)
    static let controlOptionSpace = Self(key: kVK_Space, modifiers: controlKey | optionKey)
    static let controlShiftR = Self(key: kVK_ANSI_R, modifiers: controlKey | shiftKey)

    var flags: NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        if modifiers & controlKey != 0 { result.insert(.control) }
        if modifiers & optionKey != 0 { result.insert(.option) }
        if modifiers & shiftKey != 0 { result.insert(.shift) }
        return result
    }
}

extension DictationEditHotkey {
    var chord: ShortcutChord? {
        switch self {
        case .controlOptionSpace: .controlOptionSpace
        case .controlShiftR: .controlShiftR
        case .optionSpace: .optionSpace
        case .rightCommand, .none: nil
        }
    }

    func resolvingConflicts(with reserved: Set<ShortcutChord>) -> Self {
        guard let chord, reserved.contains(chord) else { return self }
        return reserved.contains(.controlShiftR) ? .none : .controlShiftR
    }
}

struct HybridGestureMachine {
    enum Action: Equatable { case start, lock, finish, cancel, none }
    let holdThreshold: TimeInterval = 0.26
    private(set) var isHandsFreeLocked = false
    private var pressedAt: TimeInterval?
    private var style: DictationTriggerStyle = .hybrid

    mutating func press(at time: TimeInterval, style: DictationTriggerStyle) -> Action {
        if isHandsFreeLocked { return finish() }
        guard pressedAt == nil else { return .none }
        self.style = style
        pressedAt = time
        isHandsFreeLocked = style == .toggle
        return .start
    }

    mutating func release(at time: TimeInterval) -> Action {
        guard let start = pressedAt, !isHandsFreeLocked else { return .none }
        if style == .hybrid && time < start + holdThreshold {
            isHandsFreeLocked = true
            return .lock
        }
        return finish()
    }

    mutating func finish() -> Action {
        guard pressedAt != nil else { return .none }
        self = Self()
        return .finish
    }

    mutating func cancel() -> Action {
        guard pressedAt != nil else { return .none }
        self = Self()
        return .cancel
    }
}

@MainActor
final class GlobalHotkeyManager {
    enum Shortcut: UInt32 { case primary = 1, edit }

    // Control-Option-Space is also macOS's “next input source” on multilingual keyboards.
    static let systemChords: Set<ShortcutChord> = {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let keys = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(keys.compactMap { key in
            guard key["kHISymbolicHotKeyEnabled"] as? Bool == true,
                  let code = key["kHISymbolicHotKeyCode"] as? Int,
                  let modifiers = key["kHISymbolicHotKeyModifiers"] as? Int else { return nil }
            return ShortcutChord(key: code, modifiers: modifiers)
        })
    }()
    var onPress: ((Shortcut, TimeInterval) -> Void)?
    var onRelease: ((TimeInterval) -> Void)?
    var onCancel: (() -> Void)?
    var isDictationActive = false

    private var primaryHotkey: DictationHotkey = .rightOption
    private var editHotkey: DictationEditHotkey = .none
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var cancelMonitor: Any?
    private var registeredKeys: [EventHotKeyRef] = []
    private var keyHandler: EventHandlerRef?
    private var heldKey: UInt16?
    private var heldFlags: NSEvent.ModifierFlags = []

    // Explicit in-app recording buttons work even with the global shortcuts disabled.
    func listenForCancelOnly() {
        guard cancelMonitor == nil else { return }
        cancelMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == kVK_Escape, self?.isDictationActive == true else { return event }
            self?.onCancel?()
            return nil
        }
    }

    func stopListeningForCancelOnly() {
        if let cancelMonitor { NSEvent.removeMonitor(cancelMonitor) }
        cancelMonitor = nil
    }

    func configure(enabled: Bool, primaryHotkey: DictationHotkey, editHotkey: DictationEditHotkey) {
        let edit: DictationEditHotkey = editHotkey.conflicts(with: primaryHotkey) ? .none : editHotkey
        guard !enabled || globalMonitor == nil || self.primaryHotkey != primaryHotkey || self.editHotkey != edit
        else { return }
        if heldKey != nil { onCancel?() }
        stop()
        guard enabled else { return }
        self.primaryHotkey = primaryHotkey
        self.editHotkey = edit
        registerChords()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
    }

    private func stop() {
        for key in registeredKeys { UnregisterEventHotKey(key) }
        registeredKeys.removeAll()
        if let keyHandler { RemoveEventHandler(keyHandler) }
        keyHandler = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        heldKey = nil
    }

    // Reserve configured chords so Option-Space does not type into the target editor.
    private func registerChords() {
        guard primaryHotkey == .optionSpace || editHotkey.chord != nil else { return }
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, owner in
            guard let event, let owner else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x4C424459, let shortcut = Shortcut(rawValue: id.id) else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(owner).takeUnretainedValue()
            let pressed = GetEventKind(event) == kEventHotKeyPressed
            let timestamp = GetEventTime(event)
            MainActor.assumeIsolated { manager.handleChord(shortcut, pressed: pressed, at: timestamp) }
            return noErr
        }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &keyHandler)
        let logger = Logger(subsystem: "com.dotsdev.LiveBuddy", category: "Shortcut")
        guard status == noErr else {
            logger.error("handler registration status=\(status, privacy: .public)")
            return
        }
        func register(_ shortcut: Shortcut, chord: ShortcutChord) {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: 0x4C424459, id: shortcut.rawValue)
            let result = RegisterEventHotKey(UInt32(chord.key), UInt32(chord.modifiers), id,
                                             GetApplicationEventTarget(), 0, &ref)
            logger.notice("shortcut=\(shortcut.rawValue, privacy: .public) registration status=\(result, privacy: .public)")
            if result == noErr, let ref { registeredKeys.append(ref) }
        }
        if primaryHotkey == .optionSpace { register(.primary, chord: .optionSpace) }
        if let chord = editHotkey.chord { register(.edit, chord: chord) }
    }

    func handleChord(_ shortcut: Shortcut, pressed: Bool, at time: TimeInterval) {
        let chord = shortcut == .edit ? (editHotkey.chord ?? .optionSpace) : .optionSpace
        if pressed {
            guard heldKey != UInt16(chord.key) else { return }
            if shortcut == .edit, heldKey == UInt16(kVK_RightOption) { onCancel?() }
            heldKey = UInt16(chord.key)
            heldFlags = chord.flags
            onPress?(shortcut, time)
        } else if heldKey == UInt16(chord.key) {
            heldKey = nil
            onRelease?(time)
        }
    }

    @discardableResult
    func handle(_ event: NSEvent) -> Bool {
        let code = event.keyCode
        if event.type == .keyDown, code == kVK_Escape, isDictationActive {
            onCancel?()
            return true
        }

        let flags = event.modifierFlags
        if let heldKey {
            let releasedChord = event.type == .keyUp && code == heldKey
            let releasedModifier = event.type == .flagsChanged && !flags.isSuperset(of: heldFlags)
            if releasedChord || releasedModifier {
                self.heldKey = nil
                onRelease?(event.timestamp)
                return releasedChord
            }
        }

        let shortcut: Shortcut
        let required: NSEvent.ModifierFlags
        if event.type == .keyDown {
            required = flags.intersection([.command, .option, .control, .shift])
            if let chord = editHotkey.chord, Int(code) == chord.key, required == chord.flags {
                shortcut = .edit
            } else if code == kVK_Space, required == .option, primaryHotkey == .optionSpace {
                shortcut = .primary
            } else {
                return false
            }
            if !event.isARepeat { handleChord(shortcut, pressed: true, at: event.timestamp) }
            return true
        } else if event.type == .flagsChanged, heldKey == nil {
            switch Int(code) {
            case kVK_RightOption where primaryHotkey == .rightOption && !flags.contains(.control):
                required = .option
                shortcut = .primary
            case kVK_RightCommand where primaryHotkey == .rightCommand || editHotkey == .rightCommand:
                required = .command
                shortcut = primaryHotkey == .rightCommand ? .primary : .edit
            case kVK_Function where primaryHotkey == .fnKey:
                required = .function
                shortcut = .primary
            default: return false
            }
            guard flags.contains(required) else { return false }
        } else {
            return false
        }
        heldKey = code
        heldFlags = required
        onPress?(shortcut, event.timestamp)
        return code == kVK_Space
    }

    deinit {
        if let cancelMonitor { NSEvent.removeMonitor(cancelMonitor) }
        for key in registeredKeys { UnregisterEventHotKey(key) }
        if let keyHandler { RemoveEventHandler(keyHandler) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }
}
