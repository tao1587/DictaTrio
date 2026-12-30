import AppKit
import Combine
import SwiftUI

/// Native-style frosted snap preview window shown when dragging the floating window to screen edges.
@MainActor
private final class SnapPreviewWindow: NSWindow {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)

        let container = NSVisualEffectView()
        container.material = .hudWindow
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 16
        container.layer?.borderWidth = 2
        container.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        container.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        contentView = container
    }
}

private enum ScreenSnapZone: Equatable {
    case leftHalf
    case rightHalf
    case topMaximize
    case bottomSubtitleDock
    case topLeftQuarter
    case topRightQuarter
    case bottomLeftQuarter
    case bottomRightQuarter

    func frame(in visibleFrame: NSRect, isConversationMode: Bool, preferredTranslateHeight: CGFloat) -> NSRect {
        let gap: CGFloat = 6
        let inset = visibleFrame.insetBy(dx: gap, dy: gap)
        let halfW = (inset.width - gap) / 2
        let halfH = (inset.height - gap) / 2

        switch self {
        case .leftHalf:
            return NSRect(x: inset.minX, y: inset.minY, width: halfW, height: inset.height)
        case .rightHalf:
            return NSRect(x: inset.minX + halfW + gap, y: inset.minY, width: halfW, height: inset.height)
        case .topMaximize:
            return inset
        case .bottomSubtitleDock:
            let dockWidth = min(max(inset.width * 0.78, 560), 1120)
            let dockHeight: CGFloat = isConversationMode ? 380 : preferredTranslateHeight
            return NSRect(
                x: inset.midX - dockWidth / 2,
                y: inset.minY + 8,
                width: dockWidth,
                height: min(dockHeight, inset.height * 0.75)
            )
        case .topLeftQuarter:
            return NSRect(x: inset.minX, y: inset.minY + halfH + gap, width: halfW, height: halfH)
        case .topRightQuarter:
            return NSRect(x: inset.minX + halfW + gap, y: inset.minY + halfH + gap, width: halfW, height: halfH)
        case .bottomLeftQuarter:
            return NSRect(x: inset.minX, y: inset.minY, width: halfW, height: halfH)
        case .bottomRightQuarter:
            return NSRect(x: inset.minX + halfW + gap, y: inset.minY, width: halfW, height: halfH)
        }
    }
}

/// Real resizable macOS NSWindow supporting native 8-way resizing, green-button Window Tiling,
/// always-on-top floating mode, and macOS/Windows-style screen-edge snap preview.
@MainActor
final class CaptionPanelController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let snapPreview = SnapPreviewWindow()
    private weak var appState: AppState?
    private var cancellables: Set<AnyCancellable> = []
    private var resetObserver: NSObjectProtocol?
    private var mouseUpMonitor: Any?

    private var isProgrammaticFrameUpdate = false
    private var lastTranslateHeight: CGFloat = 122
    private var lastChatHeight: CGFloat = 400
    private var lastMode: LiveSessionMode
    private var lastVisibleLines: Int
    private var lastFontSize: Double
    private var lastDisplayMode: SubtitleDisplayMode

    // Edge snap state
    private var activeSnapZone: ScreenSnapZone?
    private var activeSnapScreenFrame: NSRect?
    private var isCurrentlySnapped = false
    private var preSnapSize: NSSize?
    private var dragStartOrigin: NSPoint?
    private var dragEndCheckTimer: Timer?

    init(appState: AppState, dictation: DictationController) {
        self.appState = appState
        self.lastMode = appState.settings.sessionMode
        self.lastVisibleLines = appState.settings.visibleSubtitleLines
        self.lastFontSize = appState.settings.subtitleFontSize
        self.lastDisplayMode = appState.settings.subtitleDisplayMode

        let screenBounds = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let recommendedTranslateH = appState.settings.recommendedTranslateWindowHeight()
        let defaultHeight: CGFloat = appState.settings.sessionMode == .conversation ? 400 : recommendedTranslateH
        let defaultFrame = NSRect(
            x: screenBounds.midX - 380,
            y: screenBounds.minY + 72,
            width: 760,
            height: defaultHeight
        )

        let savedFrame = appState.settings.subtitleScreenFrame.map {
            NSRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
        }
        var initial = Self.clampFrameToVisibleScreens(savedFrame ?? defaultFrame, fallback: defaultFrame)
        if appState.settings.sessionMode == .translate && savedFrame == nil {
            initial.size.height = recommendedTranslateH
        }
        lastTranslateHeight = max(86, recommendedTranslateH)
        if appState.settings.sessionMode == .conversation {
            lastChatHeight = max(300, initial.height)
        }

        window = NSWindow(
            contentRect: initial,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()

        window.title = "DictaTrio"
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 440, height: 86)
        window.maxSize = NSSize(width: 3840, height: 2160)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isMovable = true
        window.isMovableByWindowBackground = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self

        let hostingView = NSHostingView(
            rootView: CaptionView(onClose: { [weak self, weak appState] in
                self?.hide(animated: false)
                Task { @MainActor in
                    appState?.clearError()
                    await appState?.stop()
                }
            })
            .environmentObject(appState)
            .environmentObject(dictation)
        )
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = hostingView

        bindAppState(appState)
        applyWindowBehavior()

        resetObserver = NotificationCenter.default.addObserver(
            forName: .resetCaptionWindowLayout,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resetLayout()
            }
        }

        mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            self?.handleMouseUpAfterDrag()
            return event
        }
    }

    deinit {
        dragEndCheckTimer?.invalidate()
        if let resetObserver {
            NotificationCenter.default.removeObserver(resetObserver)
        }
        if let mouseUpMonitor {
            NSEvent.removeMonitor(mouseUpMonitor)
        }
    }

    func show() {
        applyWindowBehavior()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            window.animator().alphaValue = 1
        }
        window.alphaValue = 1
        window.orderFrontRegardless()
    }

    func bringToFront() {
        show()
    }

    func hide(animated: Bool = true) {
        hideSnapPreview()
        guard window.isVisible else { return }
        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                window.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.appState?.shouldShowCaptionWindow == false {
                        self.window.orderOut(nil)
                    }
                    self.window.alphaValue = 1
                }
            })
        } else {
            window.orderOut(nil)
            window.alphaValue = 1
        }
    }

    func resetLayout() {
        isCurrentlySnapped = false
        preSnapSize = nil
        hideSnapPreview()
        let screen = NSScreen.main ?? NSScreen.screens.first
        let bounds = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = min(780, bounds.width - 40)
        let height: CGFloat = appState?.settings.sessionMode == .conversation
            ? 400
            : (appState?.settings.recommendedTranslateWindowHeight() ?? 122)
        let frame = NSRect(
            x: bounds.midX - width / 2,
            y: bounds.minY + 64,
            width: width,
            height: height
        )
        setWindowFrameProgrammatically(frame, animate: true)
        saveFrame()
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide(animated: false)
        Task { @MainActor [weak appState] in
            appState?.clearError()
            await appState?.stop()
        }
        return false
    }

    func windowWillMove(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate else { return }
        dragStartOrigin = window.frame.origin
    }

    func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate else { return }

        let isMouseDown = (NSEvent.pressedMouseButtons & 1) != 0
        if isMouseDown {
            ensureDragEndMonitorRunning()
            // If dragging away from a previously snapped/tiled state, restore pre-snap size smoothly
            if isCurrentlySnapped, let start = dragStartOrigin, let restoreSize = preSnapSize {
                let dist = hypot(window.frame.origin.x - start.x, window.frame.origin.y - start.y)
                if dist > 20 {
                    isCurrentlySnapped = false
                    let mouse = NSEvent.mouseLocation
                    let restored = NSRect(
                        x: mouse.x - restoreSize.width / 2,
                        y: window.frame.maxY - restoreSize.height,
                        width: restoreSize.width,
                        height: restoreSize.height
                    )
                    setWindowFrameProgrammatically(restored, animate: false)
                    dragStartOrigin = restored.origin
                }
            }

            if appState?.settings.edgeSnapEnabled == true {
                updateEdgeSnapPreview()
            } else {
                hideSnapPreview()
            }
        } else {
            saveFrame()
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate else { return }
        isCurrentlySnapped = false
        if appState?.settings.sessionMode == .conversation {
            lastChatHeight = window.frame.height
        } else {
            lastTranslateHeight = window.frame.height
        }
        saveFrame()
    }

    // MARK: - Edge Snapping (macOS / Windows-style)

    private func updateEdgeSnapPreview() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? window.screen ?? NSScreen.main else {
            hideSnapPreview()
            return
        }

        let visible = screen.visibleFrame
        let full = screen.frame
        let edgeMargin: CGFloat = 12
        let cornerMargin: CGFloat = 46

        let nearLeft = mouse.x <= visible.minX + edgeMargin || mouse.x <= full.minX + edgeMargin
        let nearRight = mouse.x >= visible.maxX - edgeMargin || mouse.x >= full.maxX - edgeMargin
        let nearTop = mouse.y >= visible.maxY - edgeMargin
        let nearBottom = mouse.y <= visible.minY + edgeMargin || mouse.y <= full.minY + edgeMargin

        let inCornerLeft = mouse.x <= visible.minX + cornerMargin
        let inCornerRight = mouse.x >= visible.maxX - cornerMargin
        let inCornerTop = mouse.y >= visible.maxY - cornerMargin
        let inCornerBottom = mouse.y <= visible.minY + cornerMargin

        let detectedZone: ScreenSnapZone?
        if (nearLeft || nearTop) && inCornerLeft && inCornerTop {
            detectedZone = .topLeftQuarter
        } else if (nearRight || nearTop) && inCornerRight && inCornerTop {
            detectedZone = .topRightQuarter
        } else if (nearLeft || nearBottom) && inCornerLeft && inCornerBottom {
            detectedZone = .bottomLeftQuarter
        } else if (nearRight || nearBottom) && inCornerRight && inCornerBottom {
            detectedZone = .bottomRightQuarter
        } else if nearLeft {
            detectedZone = .leftHalf
        } else if nearRight {
            detectedZone = .rightHalf
        } else if nearTop {
            detectedZone = .topMaximize
        } else if nearBottom {
            detectedZone = .bottomSubtitleDock
        } else {
            detectedZone = nil
        }

        guard let zone = detectedZone else {
            hideSnapPreview()
            return
        }

        let isChat = appState?.settings.sessionMode == .conversation
        let prefH = appState?.settings.recommendedTranslateWindowHeight() ?? 122
        let targetRect = zone.frame(in: visible, isConversationMode: isChat, preferredTranslateHeight: prefH)

        if activeSnapZone != zone || activeSnapScreenFrame != visible {
            activeSnapZone = zone
            activeSnapScreenFrame = visible
            snapPreview.setFrame(targetRect, display: true, animate: snapPreview.isVisible)
            if !snapPreview.isVisible {
                snapPreview.alphaValue = 0
                snapPreview.order(.below, relativeTo: window.windowNumber)
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.14
                    snapPreview.animator().alphaValue = 1
                }
            }
        }
    }

    private func ensureDragEndMonitorRunning() {
        guard dragEndCheckTimer == nil else { return }
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    self.dragEndCheckTimer?.invalidate()
                    self.dragEndCheckTimer = nil
                    self.handleMouseUpAfterDrag()
                } else if self.appState?.settings.edgeSnapEnabled == true {
                    self.updateEdgeSnapPreview()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragEndCheckTimer = timer
    }

    private func handleMouseUpAfterDrag() {
        dragEndCheckTimer?.invalidate()
        dragEndCheckTimer = nil
        defer { dragStartOrigin = nil }

        if let zone = activeSnapZone, let visible = activeSnapScreenFrame {
            let isChat = appState?.settings.sessionMode == .conversation
            let prefH = appState?.settings.recommendedTranslateWindowHeight() ?? 122
            let targetRect = zone.frame(in: visible, isConversationMode: isChat, preferredTranslateHeight: prefH)
            hideSnapPreview()

            if !isCurrentlySnapped {
                preSnapSize = window.frame.size
            }
            isCurrentlySnapped = true
            setWindowFrameProgrammatically(targetRect, animate: true)
            saveFrame()
            return
        }

        // Gentle magnetic alignment flush to screen edge when released close to border
        if dragStartOrigin != nil, appState?.settings.edgeSnapEnabled == true, let screen = window.screen ?? NSScreen.main {
            let aligned = magneticallyAlign(window.frame, to: screen.visibleFrame, threshold: 16)
            if !aligned.equalTo(window.frame) {
                setWindowFrameProgrammatically(aligned, animate: true)
            }
            saveFrame()
        }
    }

    private func magneticallyAlign(_ frame: NSRect, to bounds: NSRect, threshold: CGFloat) -> NSRect {
        var result = frame
        let pad: CGFloat = 6
        if abs(frame.minX - bounds.minX) <= threshold {
            result.origin.x = bounds.minX + pad
        } else if abs(frame.maxX - bounds.maxX) <= threshold {
            result.origin.x = bounds.maxX - frame.width - pad
        }
        if abs(frame.minY - bounds.minY) <= threshold {
            result.origin.y = bounds.minY + pad
        } else if abs(frame.maxY - bounds.maxY) <= threshold {
            result.origin.y = bounds.maxY - frame.height - pad
        }
        return result
    }

    private func hideSnapPreview() {
        activeSnapZone = nil
        activeSnapScreenFrame = nil
        if snapPreview.isVisible {
            snapPreview.orderOut(nil)
        }
    }

    // MARK: - Reactive Settings Binding

    private func bindAppState(_ appState: AppState) {
        let modes = appState.$settings.map(\.appMode).removeDuplicates()
        let session = Publishers.CombineLatest4(
            appState.$isRunning, appState.$isRestarting, appState.$statusLevel, modes
        )
        let visibility = session.map { isRunning, isRestarting, statusLevel, mode -> Bool in
            let active = isRunning || isRestarting || statusLevel == .connecting
            return mode != .dictation && (active || statusLevel == .error)
        }
        visibility
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] shouldShow in
                guard let self else { return }
                if shouldShow {
                    self.show()
                } else {
                    self.hide(animated: true)
                }
            }
            .store(in: &cancellables)

        appState.$settings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newSettings in
                guard let self else { return }
                self.applyWindowBehavior()
                if newSettings.sessionMode != self.lastMode {
                    self.handleModeChange(from: self.lastMode, to: newSettings.sessionMode)
                    self.lastMode = newSettings.sessionMode
                } else if newSettings.sessionMode == .translate,
                          (newSettings.visibleSubtitleLines != self.lastVisibleLines
                            || newSettings.subtitleDisplayMode != self.lastDisplayMode
                            || newSettings.subtitleFontSize != self.lastFontSize) {
                    self.lastVisibleLines = newSettings.visibleSubtitleLines
                    self.lastDisplayMode = newSettings.subtitleDisplayMode
                    self.lastFontSize = newSettings.subtitleFontSize
                    self.resizeTranslateWindowForLineCount(newSettings)
                }
            }
            .store(in: &cancellables)
    }

    private func resizeTranslateWindowForLineCount(_ settings: AppSettings) {
        guard !isCurrentlySnapped else { return }
        let targetHeight = settings.recommendedTranslateWindowHeight()
        var frame = window.frame
        if abs(frame.height - targetHeight) > 3 {
            // Keep bottom edge anchored so adding lines expands upward nicely above the bottom bar
            frame.size.height = targetHeight
            let clamped = Self.clampFrameToVisibleScreens(frame, fallback: frame)
            lastTranslateHeight = clamped.height
            setWindowFrameProgrammatically(clamped, animate: true)
            saveFrame()
        }
    }

    private func applyWindowBehavior() {
        guard let settings = appState?.settings else { return }
        window.level = settings.alwaysOnTop ? .floating : .normal
        let clickThrough = settings.sessionMode == .translate && settings.clickThroughOverlay
        window.ignoresMouseEvents = clickThrough

        let shouldHaveShadow = settings.sessionMode == .conversation || settings.backgroundOpacity > 0.02
        if window.hasShadow != shouldHaveShadow {
            window.hasShadow = shouldHaveShadow
            window.invalidateShadow()
        }
    }

    private func handleModeChange(from oldMode: LiveSessionMode, to newMode: LiveSessionMode) {
        guard !isCurrentlySnapped else { return }
        var frame = window.frame
        if oldMode == .translate {
            lastTranslateHeight = max(110, frame.height)
        } else {
            lastChatHeight = max(300, frame.height)
        }

        let targetHeight = newMode == .conversation ? max(lastChatHeight, 380) : max(lastTranslateHeight, 165)
        if abs(frame.height - targetHeight) > 4 {
            frame.size.height = targetHeight
            let clamped = Self.clampFrameToVisibleScreens(frame, fallback: frame)
            setWindowFrameProgrammatically(clamped, animate: true)
            saveFrame()
        }
    }

    private func setWindowFrameProgrammatically(_ rect: NSRect, animate: Bool) {
        guard !rect.equalTo(window.frame) else { return }
        isProgrammaticFrameUpdate = true
        window.setFrame(rect, display: true, animate: animate)
        isProgrammaticFrameUpdate = false
    }

    private static func clampFrameToVisibleScreens(_ frame: NSRect, fallback: NSRect) -> NSRect {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return fallback }
        let matched = screens.first(where: { $0.visibleFrame.intersects(frame) }) ?? NSScreen.main ?? screens[0]
        let bounds = matched.visibleFrame

        var result = frame
        result.size.width = min(max(result.size.width, 440), bounds.width - 12)
        result.size.height = min(max(result.size.height, 86), bounds.height - 12)
        result.origin.x = min(max(result.origin.x, bounds.minX + 6), bounds.maxX - result.size.width - 6)
        result.origin.y = min(max(result.origin.y, bounds.minY + 6), bounds.maxY - result.size.height - 6)
        return result
    }

    private func saveFrame() {
        appState?.saveSubtitleScreenFrame(window.frame)
    }
}
