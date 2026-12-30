import SwiftUI

extension AppMode {
    var tint: Color {
        switch self {
        case .dictation: .teal
        case .translate: .blue
        case .conversation: .indigo
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .dictation: "1"
        case .translate: "2"
        case .conversation: "3"
        }
    }

    var detailTitle: String {
        switch self {
        case .dictation: "个人词典"
        case .translate: "字幕与浮窗"
        case .conversation: "对话浮窗"
        }
    }

    var historyTitle: String {
        switch self {
        case .dictation: "输入历史"
        case .translate: "翻译记录"
        case .conversation: "对话记录"
        }
    }
}

struct DictationButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16).frame(height: 34)
            .background(Color(red: 0.0, green: 0.43, blue: 0.39), in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

struct ModeChoices: View {
    @ObservedObject var state: AppState
    var openAfterSwitch = false

    var body: some View {
        ForEach(AppMode.allCases) { mode in
            Button {
                guard state.settings.appMode != mode else { return }
                state.selectMode(mode)
                if openAfterSwitch { state.openSettingsWindow() }
            } label: {
                Label(mode.title, systemImage: state.settings.appMode == mode ? "checkmark" : mode.symbol)
            }
            .keyboardShortcut(mode.shortcut, modifiers: .command)
            .disabled(state.isSwitchingMode)
        }
        if state.isSessionActive {
            Divider()
            Text("切换将结束并保存当前会话")
        }
    }
}

struct ModeSwitcher: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var dictation: DictationController
    private var mode: AppMode { state.settings.appMode }

    var body: some View {
        Menu {
            ModeChoices(state: state)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(mode.tint.gradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(mode.title).font(.system(size: 15, weight: .semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 5) {
                        Circle().fill(status.color).frame(width: 6, height: 6)
                        Text(status.text).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            }
            .fixedSize()
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(state.isSwitchingMode || dictation.phase.isActive)
        .help(dictation.phase.isActive ? "完成本次输入后可切换模式" : "切换模式  ⌘1 / ⌘2 / ⌘3")
        .accessibilityLabel("切换模式，当前为\(mode.title)")
    }

    private var status: (text: String, color: Color) {
        if state.isSwitchingMode { return ("正在切换", .orange) }
        if !state.isProviderConfigured { return ("待配置", .orange) }
        if mode == .dictation {
            if !state.settings.dictationEnabled { return ("已暂停", .secondary) }
            switch dictation.phase {
            case .recording: return ("正在聆听", .red)
            case .finalizing, .polishing: return ("正在处理", .orange)
            default:
                if state.settings.dictationAutoPaste && dictation.usesVoiceInput {
                    return ("输入法直输", .green)
                }
                if state.settings.dictationAutoPaste && !dictation.accessibilityTrusted {
                    return ("按应用自动输入", .green)
                }
                return (state.settings.dictationAutoPaste ? "自动粘贴已开启" : "仅复制到剪贴板", .green)
            }
        }
        switch state.statusLevel {
        case .connecting: return ("正在连接", .orange)
        case .running: return (mode == .translate ? "翻译中" : "对话中", .green)
        case .error: return ("需要处理", .orange)
        case .stopped: return ("待开始", .secondary)
        }
    }
}

struct ModeAction: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var dictation: DictationController
    @Environment(\.openWindow) private var openWindow
    var expanded = false

    private var mode: AppMode { state.settings.appMode }
    private var stopping: Bool { state.isSessionActive && mode != .dictation }

    @ViewBuilder var body: some View {
        if mode == .dictation && dictation.phase.isActive {
            HStack {
                Button("取消") { dictation.cancelDictation() }
                Button("完成输入") { dictation.stopAndInject() }.buttonStyle(.borderedProminent)
            }
        } else if !state.isProviderConfigured && !stopping {
            Button {
                state.selectedSettingsTab = .provider
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "settings")
            } label: {
                Label("配置 API", systemImage: "key.fill")
                    .frame(maxWidth: expanded ? .infinity : nil)
            }
            .buttonStyle(.borderedProminent)
        } else if mode == .dictation {
            Toggle("启用快捷键", isOn: state.binding(\.dictationEnabled))
                .toggleStyle(.switch)
                .labelsHidden()
                .help(state.settings.dictationEnabled ? "暂停语音输入" : "启用语音输入")
        } else {
            Button {
                state.toggle()
            } label: {
                Label(actionTitle, systemImage: stopping ? "stop.fill" : "play.fill")
                    .labelStyle(.titleAndIcon)
                    .frame(maxWidth: expanded ? .infinity : nil)
            }
            .disabled(state.isSwitchingMode)
            .buttonStyle(.borderedProminent)
            .tint(stopping ? .red : mode.tint)
        }
    }

    private var actionTitle: String {
        if state.statusLevel == .connecting { return "取消连接" }
        return (stopping ? "停止" : "开始") + (mode == .translate ? "翻译" : "对话")
    }
}

struct DictationShortcuts: View {
    @EnvironmentObject private var state: AppState
    private var settings: AppSettings { state.settings }

    var body: some View {
        VStack(spacing: 10) {
            switch settings.dictationTriggerStyle {
            case .hybrid:
                keyRow(settings.dictationAutoPaste ? "按住说话，松手完成" : "按住说话，松手复制", key: settings.dictationHotkey.shortTitle)
                keyRow("轻点免提，再按完成", key: settings.dictationHotkey.shortTitle)
            case .pushToTalk:
                keyRow(settings.dictationAutoPaste ? "按住说话，松手完成" : "按住说话，松手复制", key: settings.dictationHotkey.shortTitle)
            case .toggle:
                keyRow("按一下开始，再按完成", key: settings.dictationHotkey.shortTitle)
            }
            if settings.effectiveEditHotkey != .none {
                keyRow("打开 DictaTrio 改写", key: settings.effectiveEditHotkey.title)
            }
        }
        .opacity(settings.dictationEnabled ? 1 : 0.5)
    }

    private func keyRow(_ label: String, key: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
            Spacer()
            Text(key)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.background, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.primary.opacity(0.14)))
        }
    }
}
