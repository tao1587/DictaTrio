import AppKit
import Combine
import SwiftUI

private final class NonActivatingDictationPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PillHostingView: NSHostingView<DictationHUDView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class DictationHUDController {
    private let panel: NonActivatingDictationPanel
    private var observation: AnyCancellable?
    private var followTask: Task<Void, Never>?

    init(controller: DictationController, appState: AppState) {
        panel = NonActivatingDictationPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 62),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        let hosting = PillHostingView(rootView: DictationHUDView(controller: controller, appState: appState))
        hosting.sizingOptions = []
        panel.contentView = hosting
        observation = Publishers.CombineLatest4(controller.$phase, controller.$context, controller.$destination,
                                                  appState.$settings.map(\.dictationHUDPosition).removeDuplicates())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase, context, destination, position in
                self?.update(destination == .practice ? .idle : phase, context: context, position: position)
            }
    }

    private func update(_ phase: DictationPhase, context: FocusedContext?, position: DictationHUDPosition) {
        followTask?.cancel()
        followTask = nil
        panel.ignoresMouseEvents = !phase.isActive
        guard phase.isVisible else { panel.orderOut(nil); return }
        let caret = position == .nearCursor ? context?.caretScreenRect : nil
        let size = phase.isActive
            ? CGSize(width: context?.sourceText == nil ? 440 : 500, height: 64)
            : CGSize(width: 350, height: 54)
        place(size: size, caret: caret)
        panel.orderFrontRegardless()

        guard phase == .recording, position == .nearCursor, let context, context.pid != nil,
              !context.accessibilityDenied, let element = context.focusedElement else { return }
        followTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard context.isFrontmost else { continue }
                let caretRect = await FocusedContextInspector.caretScreenRect(for: element)
                guard !Task.isCancelled, context.isFrontmost else { return }
                if let caretRect {
                    self?.place(size: size, caret: caretRect)
                }
            }
        }
    }

    private func place(size: CGSize, caret: CGRect?) {
        let screens = NSScreen.screens
        let caretScreen = caret.flatMap { rect in
            screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }
        }
        guard let screen = caretScreen ?? screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main ?? screens.first else { return }
        let frame = Self.pillFrame(size: size, caret: caretScreen == nil ? nil : caret, visibleFrame: screen.visibleFrame)
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true, animate: panel.isVisible && panel.frame.size != frame.size)
    }

    static func pillFrame(size: CGSize, caret: CGRect?, visibleFrame: CGRect) -> CGRect {
        let bounds = visibleFrame.insetBy(dx: 12, dy: 12)
        let width = min(size.width, bounds.width)
        let height = min(size.height, bounds.height)
        let x = (caret?.midX ?? bounds.midX) - width / 2
        var y = visibleFrame.minY + 26
        if let caret {
            y = caret.maxY + 10
            if y + height > bounds.maxY { y = caret.minY - height - 10 }
        }
        return CGRect(x: min(max(x, bounds.minX), bounds.maxX - width),
                      y: min(max(y, bounds.minY), bounds.maxY - height), width: width, height: height)
    }
}

struct DictationHUDView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var appState: AppState

    var body: some View {
        HStack(spacing: 10) {
            if controller.phase.isActive {
                action("xmark", label: "取消 · Esc", tint: .white.opacity(0.16)) { controller.cancelDictation() }
            } else {
                Image(systemName: statusIcon).foregroundStyle(accent).font(.title3)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    title
                        .foregroundStyle(accent)
                        .layoutPriority(2)
                    if controller.phase.isActive {
                        if let selection = controller.context?.sourceText {
                            Text("✨ 改写 (\(selection.count)字)").layoutPriority(1)
                        } else {
                            Text(appState.settings.dictationMode.shortTitle)
                        }
                        if let app = controller.context?.appName, !app.isEmpty {
                            Text(app).foregroundStyle(.white.opacity(0.68))
                        }
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if controller.phase.isActive {
                if controller.phase == .recording {
                    LiveWaveSoundBar(meter: controller.audioMeter, isActive: true)
                } else {
                    ProgressView().controlSize(.small)
                }
                let label = controller.phase == .recording ? "完成" : "跳过润色"
                action("checkmark", label: label, tint: .teal) { controller.stopAndInject() }
            }
        }
        .padding(.horizontal, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(Capsule().fill(Color(red: 0.065, green: 0.075, blue: 0.105).opacity(0.96)))
        .overlay(Capsule().strokeBorder(accent.opacity(0.42), lineWidth: 1))
        .preferredColorScheme(.dark)
    }

    private func action(_ icon: String, label: String, tint: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 32, height: 32)
                .background(Circle().fill(tint))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var title: some View {
        switch controller.phase {
        case .recording:
            if controller.isHandsFreeLocked {
                TimelineView(.periodic(from: controller.recordingStartedAt, by: 1)) { tick in
                    let elapsed = max(0, Int(tick.date.timeIntervalSince(controller.recordingStartedAt)))
                    Text("🔒 免提 \(elapsed / 60):\(String(format: "%02d", elapsed % 60))").monospacedDigit()
                }
            } else {
                Text("正在聆听")
            }
        case .finalizing: Text("正在转录…")
        case .polishing: Text(appState.settings.dictationOutputLanguage.isEmpty ? "正在润色…" : "正在译写…")
        case .done(let message), .warning(let message): Text(message)
        case .error: Text("语音输入异常")
        case .idle: EmptyView()
        }
    }

    private var detail: String {
        switch controller.phase {
        case .recording, .finalizing, .polishing:
            if !controller.displayPreviewText.isEmpty { return controller.displayPreviewText }
            if controller.phase != .recording { return "Esc 取消" }
            if controller.destination == .clipboard {
                return controller.isVoiceEdit ? "说出修改要求，点 ✓ 复制改写结果" : "说完点 ✓ 复制文字 · Esc 取消"
            }
            if controller.isDraftingChat { return controller.isVoiceEdit ? "说出修改要求，点 ✓ 更新草稿" : "点 ✓ 填入草稿，回车后才发送" }
            if controller.isVoiceEdit { return "请说出修改指令…" }
            return controller.isHandsFreeLocked ? "再按一次完成 · Esc 取消" : "松手完成 · Esc 取消"
        case .done: return controller.destination == .inputField ? controller.lastDictatedText : ""
        case .error(let message): return message
        default: return ""
        }
    }

    private var statusIcon: String {
        switch controller.phase {
        case .done: "checkmark.circle.fill"
        case .warning: "exclamationmark.circle.fill"
        default: "xmark.octagon.fill"
        }
    }

    private var accent: Color {
        switch controller.phase {
        case .recording: .cyan
        case .finalizing, .polishing: .yellow
        case .done: .green
        case .warning: .orange
        case .error: .red
        case .idle: .secondary
        }
    }
}
