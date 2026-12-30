import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum TextInjectionResult: Equatable {
    case pasted, copiedOnly, empty
}

@MainActor
enum TextInjector {
    static var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }
    static var canPostKeys: Bool { isAccessibilityTrusted && CGPreflightPostEventAccess() }

    static var usesProtectionOverride: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    static var permissionInstructions: String {
        usesProtectionOverride
            ? "在「系统与应用保护覆盖」打开 DictaTrio 详情，点「＋」添加目标应用。需要自动输入时选择 Always。"
            : "请前往系统设置 → 隐私与安全性 → 辅助功能，开启 DictaTrio。"
    }

    @discardableResult
    static func requestAccessibilityPrompt() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        let section = usesProtectionOverride ? "Privacy" : "Privacy_Accessibility"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(section)") {
            NSWorkspace.shared.open(url)
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// An explicit, local test. Only the chosen app and a verifiably empty field are eligible.
    static func testPaste(into app: NSRunningApplication, useInputMethod: Bool = false) async -> String {
        let name = app.localizedName ?? "目标应用"
        let pid = app.processIdentifier
        guard !app.isTerminated, pid != ProcessInfo.processInfo.processIdentifier else { return "请先打开目标应用。" }
        // Let the menu dismiss before handing focus to the chosen app. Activation
        // can report false for an already active app, so verify the frontmost PID.
        try? await Task.sleep(for: .milliseconds(150))
        if !app.isActive, !app.isTerminated, let url = app.bundleURL {
            let options = NSWorkspace.OpenConfiguration()
            options.activates = true
            options.createsNewApplicationInstance = false
            NSApp.yieldActivation(to: app)
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: options)
        }
        for _ in 0..<15 where !app.isActive { try? await Task.sleep(for: .milliseconds(60)) }
        try? await Task.sleep(for: .milliseconds(180))
        let target = FocusedContextInspector.frontmost()
        guard !Task.isCancelled, target.pid == pid else { return "目标应用已切换，请重试。" }
        let field = await FocusedContextInspector.inspect(target, checkEmpty: true)
        guard !field.accessibilityDenied else { return "请在系统设置中允许 DictaTrio 操作\(name)。" }
        guard field.isEmptyInput, await FocusedContextInspector.checkInput(field) == .ready else {
            return "请先在\(name)中点一下空白输入框，再试一次。"
        }
        let sample = "DictaTrio"
        if useInputMethod {
            guard let turn = VoiceInputTurn(pid: pid, temporarilySwitch: true) else { return "未能切换到 DictaTrio Voice。" }
            defer { turn.finish() }
            guard await turn.prepare() else { return "输入法尚未连接到此输入框，请重新聚焦后再试。" }
            guard await FocusedContextInspector.checkInput(field) == .ready, await turn.insert(sample) else {
                return "输入位置已改变，或输入法未确认写入。"
            }
            try? await Task.sleep(for: .milliseconds(150))
        } else if insert(sample, into: field, restoreClipboard: true, testing: true) != .pasted {
            return "\(name)的输入框未接受自动输入，请换一个输入框测试。"
        }
        try? await Task.sleep(for: .milliseconds(350))
        let updated = await FocusedContextInspector.inspect(target, checkEmpty: true)
        if let before = field.focusedElement, let after = updated.focusedElement, CFEqual(before, after),
           updated.characterCount == sample.utf16.count && updated.selectionRange?.location == sample.utf16.count {
            return "\(name)\(useInputMethod ? "输入法" : "粘贴")测试通过。按 ⌘Z 可撤销测试文字。"
        }
        return "请在\(name)中确认是否出现「DictaTrio」。"
    }

    /// A scoped grant can allow writing a field without granting global key synthesis.
    /// Only change the selection, never the entire value of the editor.
    private static func setSelectedText(_ text: String, in field: FocusedContext) -> Bool {
        guard field.isFrontmost, field.acceptsInput, !field.accessibilityDenied, !field.secure,
              let element = field.focusedElement else { return false }
        let attribute = kAXSelectedTextAttribute as CFString
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, attribute, &writable) == .success, writable.boolValue,
              field.isFrontmost else { return false }
        return AXUIElementSetAttributeValue(element, attribute, text as CFString) == .success
    }

    static func insert(_ text: String, into field: FocusedContext, restoreClipboard: Bool,
                       testing: Bool = false) -> TextInjectionResult {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
        if canPostKeys && field.isFrontmost {
            return inject(text, restoreClipboard: restoreClipboard, allowPaste: true, target: field.pid)
        }
        if setSelectedText(text, in: field) {
            if !restoreClipboard { copy(text) }
            return .pasted
        }
        if testing { return .empty }
        return inject(text, allowPaste: false)
    }

    static func inject(_ text: String, restoreClipboard: Bool = true, allowPaste: Bool, target: pid_t? = nil,
                       pasteboard: NSPasteboard = .general) -> TextInjectionResult {
        deliver(text, on: pasteboard, restoreClipboard: restoreClipboard, canPaste: allowPaste && canPostKeys) {
            guard let target, NSWorkspace.shared.frontmostApplication?.processIdentifier == target else { return false }
            return postKey(kVK_ANSI_V, flags: .maskCommand, target: target)
        }
    }

    static func deliver(_ text: String, on pasteboard: NSPasteboard, restoreClipboard: Bool,
                        canPaste: Bool, requestPaste: () -> Bool) -> TextInjectionResult {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
        let savedItems = canPaste && restoreClipboard ? snapshotPasteboard(pasteboard) : nil
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let writtenChangeCount = pasteboard.changeCount
        guard canPaste, requestPaste() else { return .copiedOnly }
        if let savedItems {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                guard pasteboard.changeCount == writtenChangeCount else { return }
                restorePasteboard(pasteboard, items: savedItems)
            }
        }
        return .pasted
    }

    private static func postKey(_ key: Int, flags: CGEventFlags, target: pid_t) -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false)
        else { return false }
        down.flags = flags
        up.flags = flags
        down.postToPid(target)
        up.postToPid(target)
        return true
    }

    private typealias ClipboardSnapshot = [[NSPasteboard.PasteboardType: Data]]
    private static let maxClipboardSnapshotBytes = 8 * 1024 * 1024

    private static func snapshotPasteboard(_ pasteboard: NSPasteboard) -> ClipboardSnapshot? {
        var snapshot: ClipboardSnapshot = []
        var totalBytes = 0
        for item in pasteboard.pasteboardItems ?? [] {
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                guard let data = item.data(forType: type) else { return nil }
                totalBytes += data.count
                if totalBytes > maxClipboardSnapshotBytes { return nil }
                dict[type] = data
            }
            snapshot.append(dict)
        }
        return snapshot
    }

    private static func restorePasteboard(_ pasteboard: NSPasteboard, items: ClipboardSnapshot) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict { item.setData(data, forType: type) }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
