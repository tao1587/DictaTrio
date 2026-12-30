import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var dictation: DictationController
    @Environment(\.openWindow) private var openWindow
    @State private var copied = false

    private var mode: AppMode { state.settings.appMode }
    private var settings: AppSettings { state.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ModeSwitcher()
                Spacer()
                if mode == .dictation && state.isProviderConfigured && !dictation.phase.isActive {
                    ModeAction()
                }
            }
            if !state.isProviderConfigured {
                Text("连接 Gemini 后即可使用\(mode.title)。")
                    .foregroundStyle(.secondary)
                ModeAction(expanded: true)
            } else if mode == .dictation {
                dictationControls
            } else {
                liveControls
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 336)
        .onAppear {
            state.refreshAvailableMicrophones()
            dictation.refreshAccessibilityStatus()
            copied = false
        }
        .onChange(of: dictation.lastDictatedText) { copied = false }
        .onChange(of: mode) { copied = false }
    }

    @ViewBuilder private var dictationControls: some View {
        DictationShortcuts()
            .padding(12)
            .background(mode.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        if dictation.phase.isActive {
            HStack {
                Spacer()
                ModeAction()
            }
        } else {
            Button { show(.rewrite) } label: {
                Label("语音改写", systemImage: "sparkles").frame(maxWidth: .infinity)
            }
            if (!dictation.accessibilityTrusted && !dictation.usesVoiceInput) || !settings.dictationAutoPaste {
                Button { dictation.dictateToClipboard() } label: {
                    Label("听写到剪贴板", systemImage: "mic.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(DictationButtonStyle())
                Button { show(.dictation) } label: {
                    Label("打开试说与使用指南", systemImage: "waveform").frame(maxWidth: .infinity)
                }
                .buttonStyle(.link)
            } else {
                Button { show(.dictation) } label: {
                    Label("打开试说与使用指南", systemImage: "waveform").frame(maxWidth: .infinity)
                }
                .buttonStyle(DictationButtonStyle())
            }
        }
        if settings.dictationEnabled {
            Picker("输出语言", selection: state.binding(\.dictationOutputLanguage)) {
                ForEach(AppSettings.dictationOutputLanguages, id: \.self) { name in
                    Text(name.isEmpty ? "保持原语言" : name).tag(name)
                }
            }
            if settings.dictationAutoPaste, let issue = dictation.lastPasteIssue {
                HStack {
                    Text(issue).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("检查设置") { show(.dictationOptions) }
                }
            } else if settings.dictationAutoPaste && dictation.usesVoiceInput {
                Label("DictaTrio Voice 直接输入", systemImage: "keyboard").foregroundStyle(.secondary)
            } else if settings.dictationAutoPaste && dictation.accessibilityTrusted {
                Label("说完自动粘贴到输入框", systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                HStack {
                    Label(settings.dictationAutoPaste ? "未授权的应用按 ⌘V 粘贴" : "仅复制，按 ⌘V 粘贴", systemImage: "doc.on.clipboard")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("输入设置") { show(.dictationOptions) }
                }
            }
        }
        if !dictation.lastDictatedText.isEmpty {
            HStack(spacing: 10) {
                Text(dictation.lastDictatedText)
                    .font(.callout).lineLimit(2).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    TextInjector.copy(dictation.lastDictatedText)
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copied ? Color.green : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(copied ? "已复制" : "复制上次结果")
            }
        }
    }

    @ViewBuilder private var liveControls: some View {
        ModeAction(expanded: true).controlSize(.large)
        if let error = state.lastError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error.title).lineLimit(2).help(error.detail)
                Spacer()
                Button(error.actionTitle) { state.performErrorAction(error.action) }
                Button { state.clearError() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("关闭提示")
            }
            .controlSize(.small)
        }
        VStack(alignment: .leading, spacing: 12) {
            Picker("音频来源", selection: state.binding(mode == .translate ? \.audioSource : \.liveChatAudioSource)) {
                ForEach(AudioSource.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented)
            if settings.effectiveAudioSource != .screen {
                Picker("麦克风", selection: state.binding(\.selectedMicrophoneDeviceUID)) {
                    Text("系统默认").tag(nil as String?)
                    ForEach(state.availableMicrophones) { Text($0.name).tag($0.uid as String?) }
                }
            }
            if mode == .translate {
                Picker("翻译为", selection: state.binding(\.targetLanguageCode)) {
                    ForEach(TranslationLanguage.all) { Text($0.name).tag($0.id) }
                }
                Picker("字幕", selection: state.binding(\.subtitleDisplayMode)) {
                    ForEach(SubtitleDisplayMode.allCases) { Text($0.title).tag($0) }
                }
                if settings.clickThroughOverlay {
                    Button("解除浮窗鼠标穿透") { state.toggleOverlayClickThrough() }
                }
            } else {
                Picker("音色", selection: state.binding(\.liveChatVoiceName)) {
                    ForEach(LivePresetVoice.featured) { Text($0.label).tag($0.id) }
                }
                Toggle("共享屏幕画面", isOn: state.binding(\.liveChatShareScreenVideo))
                    .toggleStyle(.switch).controlSize(.small)
            }
            HStack(spacing: 10) {
                Button { state.toggleOutputMute() } label: {
                    Image(systemName: settings.effectiveOutputMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 20)
                }
                .buttonStyle(.plain).help(settings.effectiveOutputMuted ? "开启语音" : "静音")
                Slider(value: state.binding(\.audioPlayerVolume), in: 0...1)
                    .accessibilityLabel("输出音量")
                    .disabled(settings.effectiveOutputMuted)
                Text(settings.effectiveOutputMuted ? "静音" : "\(Int(settings.audioPlayerVolume * 100))%")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 16) {
            Button { show(.transcripts) } label: { Label("历史", systemImage: "clock") }
                .help(mode.historyTitle)
            Button { show(mode.detailTab) } label: {
                Label(mode == .dictation ? "词典" : "浮窗", systemImage: mode == .dictation ? "book" : "macwindow")
            }
            Button { show(mode == .dictation ? .dictationOptions : mode.homeTab) } label: { Label("设置", systemImage: "gearshape") }
            Spacer()
            Button {
                dictation.cancelDictation()
                Task { await state.stop(); NSApp.terminate(nil) }
            } label: { Image(systemName: "power") }
            .help("退出 DictaTrio")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .font(.callout)
        .labelStyle(.titleAndIcon)
    }

    private func show(_ tab: SettingsTab) {
        state.selectedSettingsTab = tab
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "settings")
    }
}
