import AVFoundation
import SwiftUI

struct DictationHome: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var dictation: DictationController
    @State private var copied = false
    @State private var micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
    @Environment(\.colorScheme) private var scheme

    private var settings: AppSettings { state.settings }
    private var active: Bool { dictation.isPracticing }
    private var hasResult: Bool { !dictation.practiceText.isEmpty }
    private var denied: Bool { micPermission == .denied || micPermission == .restricted }
    private var accent: Color {
        scheme == .dark ? Color(red: 0.30, green: 0.88, blue: 0.80) : Color(red: 0.01, green: 0.42, blue: 0.38)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                practice
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("在其他应用中输入").font(.headline)
                        Spacer()
                        Button("更改快捷键") { state.selectedSettingsTab = .dictationOptions }
                            .buttonStyle(.link).disabled(active)
                    }
                    VStack(alignment: .leading, spacing: 15) {
                        delivery
                        Divider()
                        if settings.dictationEnabled {
                            guideRow("cursorarrow.click", "把光标放进输入框", "比如聊天窗口、备忘录或邮件正文。")
                            guideRow("keyboard", gestureTitle, gestureHint)
                        } else {
                            Button("启用全局语音快捷键") { state.updateSetting(\.dictationEnabled, to: true) }
                        }
                        HStack {
                            let key = settings.dictationEnabled && settings.effectiveEditHotkey != .none ? settings.effectiveEditHotkey.title + " 打开" : ""
                            guideRow("sparkles", key + "语音改写", "把原文放进 DictaTrio，再说“改得更简洁”。")
                            Spacer()
                            Button("打开草稿") { state.selectedSettingsTab = .rewrite }.disabled(active)
                        }
                    }
                    .padding(16)
                    .background(.background, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.06)))
                }
            }
            .frame(maxWidth: 650, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .onAppear { refreshPermissions() }
        .onDisappear { dictation.leavePractice() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if micPermission != .notDetermined { dictation.leavePractice() }
        }
        .onChange(of: dictation.isPracticing) { _, practicing in
            if practicing { copied = false } else { refreshPermissions() }
        }
    }

    private var delivery: some View {
        HStack(spacing: 12) {
            if !settings.dictationAutoPaste {
                guideRow("doc.on.clipboard", "仅复制到剪贴板", "在需要输入的位置按 ⌘V 粘贴。")
                Spacer()
                Button("启用自动粘贴") {
                    state.updateSetting(\.dictationAutoPaste, to: true)
                }
            } else if dictation.voiceInputEnabled {
                let enabled = settings.dictationTemporaryInputSource
                guideRow("keyboard", dictation.usesVoiceInput ? "DictaTrio Voice 直接输入" : "保留原输入法，按应用自动输入",
                         enabled ? "听写时临时切换，说完自动切回。" : "临时切换可在更多输入框中写入，无需逐个授权。")
                Spacer()
                Button(enabled ? "关闭临时切换" : "启用临时切换") {
                    state.updateSetting(\.dictationTemporaryInputSource, to: !enabled)
                }
            } else if !dictation.accessibilityTrusted {
                guideRow("lock", "仅在已授权的应用中自动粘贴", TextInjector.permissionInstructions + " 其他应用可按 ⌘V 粘贴。")
                Spacer()
                Button("去授权") { dictation.requestAccessibilityPermission() }
                    .buttonStyle(.borderedProminent)
                    .help(TextInjector.permissionInstructions)
            } else {
                guideRow("checkmark.circle.fill", "说完自动粘贴到输入框", "无需切回 DictaTrio。不会自动发送消息。")
                Spacer()
            }
        }
        .disabled(active)
    }

    private var practice: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title).font(.system(size: 21, weight: .semibold))
                Spacer()
                waveform.accessibilityHidden(true)
            }
            if let issue = dictation.practiceIssue {
                Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.orange).font(.callout)
            }
            if active {
                let preview = dictation.displayPreviewText
                Text(preview.isEmpty ? (dictation.isVoiceEdit ? "试着说“改得更正式”" : "现在开始说话…") : preview)
                    .textSelection(.enabled)
                    .font(.system(size: 16)).lineSpacing(4)
                    .lineLimit(4)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading)
            } else if hasResult {
                TextEditor(text: $dictation.practiceText)
                    .font(.system(size: 16))
                    .scrollContentBackground(.hidden)
                    .frame(height: 68)
                    .padding(8)
                    .background(.background, in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityLabel("试说结果，可编辑")
                    .onChange(of: dictation.practiceText) { copied = false }
            } else {
                Text("试着说「明天下午三点开会，记得带电脑。」")
                    .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if active {
                    Button {
                        dictation.stopAndInject()
                    } label: {
                        Label(dictation.phase == .recording ? "完成" : "使用原文", systemImage: "checkmark")
                    }.buttonStyle(DictationButtonStyle())
                    Button("取消") { dictation.cancelDictation() }.keyboardShortcut(.cancelAction)
                } else if !state.isProviderConfigured {
                    Button("连接 Gemini") { state.selectedSettingsTab = .provider }.buttonStyle(DictationButtonStyle())
                } else if denied {
                    Button("打开麦克风设置") { state.performErrorAction(.openMicrophonePrivacy) }
                        .buttonStyle(DictationButtonStyle())
                } else {
                    Button {
                        dictation.beginPractice()
                    } label: {
                        Label(hasResult ? "再说一句" : "开始试说", systemImage: "mic.fill")
                    }.buttonStyle(DictationButtonStyle())
                    if hasResult {
                        Button("试试改写") { dictation.beginPractice(edit: true) }
                        Spacer()
                        Button {
                            TextInjector.copy(dictation.practiceText)
                            copied = true
                        } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                            .help(copied ? "已复制" : "复制结果")
                        Button { dictation.clearPractice() } label: { Image(systemName: "trash") }
                            .help("清空试说内容")
                    } else if settings.dictationEnabled {
                        Text(settings.dictationTriggerStyle == .toggle ? "或轻点 \(settings.dictationHotkey.shortTitle)" : "或按住 \(settings.dictationHotkey.shortTitle) 说话")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
            }
            .disabled(dictation.phase.isActive && !active)
            .controlSize(.large)
            .tint(Color(red: 0, green: 0.48, blue: 0.43))
            Text(footnote).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 18).fill(
                LinearGradient(colors: [Color.mint.opacity(0.15), Color.teal.opacity(0.06)],
                               startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(accent.opacity(0.17)))
    }

    private var waveform: some View {
        PracticeWaveformView(meter: dictation.audioMeter, active: active, accent: accent)
    }

    private var title: String {
        if !active {
            if denied { return "需要麦克风权限" }
            if hasResult { return "试说结果" }
            return "试试语音输入"
        }
        switch dictation.phase {
        case .recording:
            if !dictation.microphoneReady { return "正在打开麦克风…" }
            if !dictation.streamReady { return "正在聆听，连接中…" }
            return dictation.isVoiceEdit ? "说出修改要求" : "正在聆听…"
        case .polishing: return settings.dictationOutputLanguage.isEmpty ? "正在润色…" : "正在翻译…"
        default: return "正在转文字…"
        }
    }

    private var footnote: String {
        if !state.isProviderConfigured { return "先配置 Gemini API Key，再用麦克风试说。" }
        if denied { return "在「隐私与安全性 → 麦克风」中开启 DictaTrio。" }
        if active {
            if dictation.phase != .recording { return "结果会填入这里。按 Esc 取消。" }
            return "说完点「完成」，按 Esc 取消。切换应用会取消试说。"
        }
        if hasResult { return "点「试试改写」，说“改得更正式”。试说内容仅保留在此页。" }
        return "试说音频会发送给 Gemini。结果填入这里，不保存到历史。"
    }

    private var gestureTitle: String {
        let key = settings.dictationHotkey.title
        return settings.dictationTriggerStyle == .toggle ? "轻点 \(key) 开始，再按完成" : "按住 \(key) 说话，松开完成"
    }

    private var gestureHint: String {
        switch settings.dictationTriggerStyle {
        case .hybrid: "轻点可免提，再按一次或点 ✓ 完成。按 Esc 取消。"
        case .pushToTalk: "按 Esc 取消。"
        case .toggle: "也可以点浮窗的 ✓ 完成，按 Esc 取消。"
        }
    }

    private func guideRow(_ symbol: String, _ title: String, _ hint: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(accent).font(.system(size: 16))
                .frame(width: 28, height: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium))
                Text(hint).font(.callout).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private func refreshPermissions() {
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        dictation.refreshAccessibilityStatus()
    }
}
