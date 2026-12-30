import AppKit
import ApplicationServices

enum AppContextCategory: String, Sendable {
    case chatIM, emailDoc, codeIDE, browser, general
}

enum InputCheck: Equatable {
    case ready, permissionDenied, noField, protectedField, focusChanged

    func copyHint(appName: String) -> String {
        let app = appName.isEmpty ? "目标应用" : appName
        let reason: String
        switch self {
        case .permissionDenied: reason = "请授权 DictaTrio 操作\(app)"
        case .noField: reason = "未找到\(app)的输入框"
        case .protectedField: reason = "受保护的输入框"
        case .focusChanged: reason = "\(app)的输入位置已变"
        case .ready: reason = "\(app)未接受自动输入"
        }
        return "\(reason) · 已复制，按 ⌘V 粘贴"
    }
}

struct FocusedContext {
    let pid: pid_t?
    let appName: String
    let category: AppContextCategory
    var windowTitle: String?
    var sourceText: String?  // Only supplied by an editor inside DictaTrio.
    var selectionRange: NSRange?
    var caretScreenRect: CGRect?
    var accessibilityDenied = false
    var focusedElement: AXUIElement?
    var secure = false
    var acceptsInput = false
    var characterCount: Int?

    var isEmptyInput: Bool {
        acceptsInput && !secure && !accessibilityDenied && focusedElement != nil &&
            selectionRange == NSRange(location: 0, length: 0) && characterCount == 0
    }

    var isFrontmost: Bool {
        pid != nil && pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    func hasSameFocus(as other: FocusedContext) -> Bool {
        guard !accessibilityDenied, !other.accessibilityDenied, !secure, !other.secure,
              pid != nil, pid == other.pid, windowTitle == other.windowTitle,
              selectionRange == other.selectionRange else { return false }
        switch (focusedElement, other.focusedElement) {
        case (let lhs?, let rhs?): return CFEqual(lhs, rhs)
        case (nil, nil): return true
        default: return false
        }
    }

    func canInsert(into other: FocusedContext) -> Bool {
        acceptsInput && other.acceptsInput && focusedElement != nil && hasSameFocus(as: other)
    }

    func checkInput(against current: FocusedContext) -> InputCheck {
        guard let pid, pid == current.pid else { return .focusChanged }
        if accessibilityDenied || current.accessibilityDenied { return .permissionDenied }
        if secure || current.secure { return .protectedField }
        guard focusedElement != nil, acceptsInput else { return .noField }
        return canInsert(into: current) ? .ready : .focusChanged
    }
}

@MainActor
enum FocusedContextInspector {
    static func classify(bundleID: String?, appName: String) -> AppContextCategory {
        let id = (bundleID ?? "").lowercased()
        let name = appName.lowercased()
        func matches(_ identifiers: [String], names: [String]) -> Bool {
            identifiers.contains { id == $0 || id.hasPrefix($0 + ".") } || names.contains(name)
        }
        if matches(["com.apple.mobilesms", "com.apple.ichat", "com.tencent.xinwechat", "com.tencent.qq",
                    "com.tinyspeck.slackmacgap", "com.hnc.discord", "com.microsoft.teams", "com.microsoft.teams2",
                    "org.telegram", "ru.keepcoder.telegram", "net.whatsapp", "org.whispersystems.signal-desktop",
                    "com.bytedance.macos.feishu", "com.bytedance.macos.lark", "com.alibaba.dingtalkmac"],
                   names: ["微信", "wechat", "weixin", "messages", "信息", "slack", "飞书", "lark", "telegram", "discord", "whatsapp"]) {
            return .chatIM
        }
        if matches(["com.apple.mail", "com.apple.notes", "com.apple.iwork.pages", "com.apple.textedit",
                    "com.microsoft.outlook", "com.microsoft.word", "com.microsoft.onenote", "notion.id",
                    "md.obsidian", "com.readdle.smartemail-macos", "org.mozilla.thunderbird"],
                   names: ["mail", "邮件", "pages", "notion", "obsidian", "notes", "备忘录", "microsoft word"]) {
            return .emailDoc
        }
        if matches(["com.apple.dt.xcode", "com.apple.terminal", "com.googlecode.iterm2", "com.microsoft.vscode",
                    "com.microsoft.vscodeinsiders", "com.todesktop.230313mzl4w4u92", "com.jetbrains",
                    "com.sublimetext", "dev.zed.zed", "com.mitchellh.ghostty", "dev.warp.warp-stable"],
                   names: ["xcode", "cursor", "visual studio code", "terminal", "终端", "iterm2", "warp", "zed", "orca", "ghostty", "windsurf"]) {
            return .codeIDE
        }
        if matches(["com.apple.safari", "com.google.chrome", "org.mozilla.firefox", "com.brave.browser",
                    "com.microsoft.edgemac", "company.thebrowser.browser", "org.chromium.chromium", "com.vivaldi.vivaldi"],
                   names: ["safari", "google chrome", "firefox", "brave browser", "microsoft edge", "arc"]) {
            return .browser
        }
        return .general
    }

    static func appKitCaretRect(_ quartz: CGRect, primaryHeight: CGFloat, screens: [CGRect]) -> CGRect? {
        guard primaryHeight > 0, quartz.width >= 0, quartz.height > 0,
              quartz.minX.isFinite, quartz.maxY.isFinite, quartz.width.isFinite else { return nil }
        // Editors often expose a zero-width insertion point with a real line height.
        let rect = CGRect(x: quartz.minX, y: primaryHeight - quartz.maxY,
                          width: max(1, quartz.width), height: quartz.height)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard screens.contains(where: { $0.contains(center) }) else { return nil }
        return rect
    }

    static func frontmost() -> FocusedContext {
        let app = NSWorkspace.shared.frontmostApplication
        let name = app?.localizedName ?? ""
        return FocusedContext(pid: app?.processIdentifier, appName: name,
                              category: classify(bundleID: app?.bundleIdentifier, appName: name))
    }

    static func inspect(_ target: FocusedContext, checkEmpty: Bool = false) async -> FocusedContext {
        // macOS can grant access to individual apps. The target's AX response
        // determines whether this specific field is available.
        guard let pid = target.pid else { return target }
        var context = target
        guard TextInjector.usesProtectionOverride || TextInjector.isAccessibilityTrusted else {
            context.accessibilityDenied = true
            return context
        }
        let result = await Task.detached(priority: .userInitiated) {
            readAX(pid: pid, checkEmpty: checkEmpty)
        }.value
        guard !Task.isCancelled, context.isFrontmost else { return context }
        // On macOS 27.3 a trusted process may still lack access to this particular app.
        if result.accessibilityDenied {
            context.accessibilityDenied = true
            return context
        }
        context.windowTitle = result.title
        context.focusedElement = result.element
        context.secure = result.secure
        context.acceptsInput = result.acceptsInput
        context.characterCount = result.characterCount
        context.selectionRange = result.selectionRange
        if let bounds = result.bounds {
            context.caretScreenRect = appKitCaretRect(bounds, primaryHeight: NSScreen.screens.first?.frame.height ?? 0,
                                                     screens: NSScreen.screens.map(\.frame))
        }
        return context
    }

    /// Fast HUD caret follow: queries only selection range + bounds on an already-inspected element (2 AX calls vs 6).
    static func caretScreenRect(for element: AXUIElement) async -> CGRect? {
        let box = SendableAXElement(element: element)
        let bounds: CGRect? = await Task.detached(priority: .userInitiated) {
            let el = box.element
            AXUIElementSetMessagingTimeout(el, 0.08)
            var rangeRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
                  let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID() else { return nil }
            var boundsRef: CFTypeRef?
            var rect = CGRect.zero
            guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                             rangeRef, &boundsRef) == .success,
                  let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID(),
                  AXValueGetValue(boundsRef as! AXValue, .cgRect, &rect) else { return nil }
            return rect
        }.value
        guard !Task.isCancelled, let bounds else { return nil }
        return appKitCaretRect(bounds, primaryHeight: NSScreen.screens.first?.frame.height ?? 0,
                               screens: NSScreen.screens.map(\.frame))
    }

    private nonisolated struct SendableAXElement: @unchecked Sendable {
        let element: AXUIElement
    }

    /// Recheck the actual field, including plain dictation where no text was selected.
    static func checkInput(_ target: FocusedContext) async -> InputCheck {
        guard target.isFrontmost else { return .focusChanged }
        let initial = target.checkInput(against: target)
        guard initial == .ready else { return initial }
        let current = await inspect(frontmost())
        guard !Task.isCancelled, target.isFrontmost else { return .focusChanged }
        return target.checkInput(against: current)
    }

    // AX references are immutable handles. Only compare their identity back on the main actor.
    private nonisolated struct AXSnapshot: @unchecked Sendable {
        var element: AXUIElement?
        var characterCount: Int?
        var acceptsInput = false
        var title: String?
        var selectionRange: NSRange?
        var bounds: CGRect?
        var secure = false
        var accessibilityDenied = false
    }

    private nonisolated static func readAX(pid: pid_t, checkEmpty: Bool) -> AXSnapshot {
        var result = AXSnapshot()
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
            if status == .apiDisabled { result.accessibilityDenied = true }
            return status == .success ? value : nil
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        if let window = attribute(app, kAXFocusedWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID() {
            let windowElement = window as! AXUIElement
            AXUIElementSetMessagingTimeout(windowElement, 0.12)
            result.title = attribute(windowElement, kAXTitleAttribute) as? String
        }
        guard let focused = attribute(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return result }
        let element = focused as! AXUIElement
        result.element = element
        AXUIElementSetMessagingTimeout(element, 0.12)
        result.secure = attribute(element, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole
        guard !result.secure else { return result }
        if checkEmpty { result.characterCount = attribute(element, kAXNumberOfCharactersAttribute) as? Int }
        let role = attribute(element, kAXRoleAttribute) as? String ?? ""
        result.acceptsInput = [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole,
                               "AXWebArea", "AXTextEntryArea"].contains(role)
        guard let range = attribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(range) == AXValueGetTypeID() else { return result }
        var selection = CFRange()
        if AXValueGetValue(range as! AXValue, .cfRange, &selection) {
            result.selectionRange = NSRange(location: selection.location, length: selection.length)
            if role != kAXStaticTextRole { result.acceptsInput = true }
        }
        var bounds: CFTypeRef?
        var rect = CGRect.zero
        if AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                     range, &bounds) == .success,
           let bounds, CFGetTypeID(bounds) == AXValueGetTypeID(),
           AXValueGetValue(bounds as! AXValue, .cgRect, &rect) {
            result.bounds = rect
        }
        return result
    }
}
