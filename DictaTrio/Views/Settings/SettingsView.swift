import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var dictation: DictationController
    @State private var selectedTranscript: TranscriptSession?
    @State private var isCheckingToken = false
    @State private var isTokenValid: Bool? = nil
    @State private var tokenCheckError: String? = nil
    @State private var showAPIKeyPlaintext = false

    @State private var confirmClearHistory = false
    @State private var pasteCheckResult: String?
    @State private var checkingPaste = false
    @State private var pasteTargets: [NSRunningApplication] = []
    @State private var speechAuthorized = OnDeviceSpeechRecognizer.isAuthorized

    private func sidebarItem(_ tab: SettingsTab, _ name: String, _ symbol: String) -> some View {
        let selected = appState.selectedSettingsTab == tab
        return Button {
            appState.selectedSettingsTab = tab
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .frame(width: 22)
                    .foregroundStyle(selected ? Color.primary : .secondary)
                Text(name).fontWeight(selected ? .semibold : .regular)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(selected ? mode.tint.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 9))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var mode: AppMode { appState.settings.appMode }

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                ModeSwitcher()
                    .padding(.horizontal, 18).padding(.vertical, 16)
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        sidebarItem(mode.homeTab, mode == .dictation ? "试说与使用指南" : "常用设置",
                                    mode == .dictation ? "waveform" : "slider.horizontal.3")
                        if mode == .dictation {
                            sidebarItem(.dictationOptions, "输入设置", "slider.horizontal.3")
                        }
                        if mode == .dictation || appState.selectedSettingsTab == .rewrite {
                            sidebarItem(.rewrite, "语音改写", "sparkles")
                        }
                        sidebarItem(mode.detailTab, mode.detailTitle, mode == .dictation ? "book" : "macwindow")
                        sidebarItem(.transcripts, mode.historyTitle, "clock")
                        Text("应用").font(.caption.bold()).foregroundStyle(.secondary)
                            .padding(.top, 18).padding(.leading, 12).padding(.bottom, 4)
                        sidebarItem(.provider, "API 与模型", "key")
                        sidebarItem(.logs, "运行日志", "list.bullet.rectangle")
                    }
                    .padding(.horizontal, 10)
                }
                Divider()
                HStack {
                    if mode == .dictation && appState.isProviderConfigured && !dictation.phase.isActive {
                        Text("启用快捷键").font(.callout)
                        Spacer()
                    }
                    if !dictation.isPracticing {
                        ModeAction(expanded: true)
                    } else {
                        Label("正在试说", systemImage: "waveform").foregroundStyle(.secondary)
                    }
                }
                .controlSize(.regular)
                .padding(16)
            }
            .navigationSplitViewColumnWidth(min: 206, ideal: 214, max: 240)
        } detail: {
            Group {
                switch appState.selectedSettingsTab {
                case .dictation: DictationHome()
                case .dictationOptions: dictationForm
                case .rewrite: RewriteView()
                case .dictionary: dictionaryForm
                case .floatingWindow: floatingForm
                case .provider: providerForm
                case .caption: captionForm
                case .liveChat: liveChatForm
                case .transcripts:
                    if mode == .dictation {
                        Form { dictationHistorySection }.formStyle(.grouped)
                    } else {
                        TranscriptsView(selectedSession: $selectedTranscript)
                    }
                case .logs: logsView
                }
            }
            .id(mode)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
            .navigationTitle(pageTitle)
            .toolbar {
                if appState.selectedSettingsTab == .transcripts && selectedTranscript != nil {
                    ToolbarItem(placement: .navigation) {
                        Button { selectedTranscript = nil } label: { Image(systemName: "chevron.left") }
                            .help("返回列表")
                    }
                }
            }
        }
        .onChange(of: mode) { _, _ in
            selectedTranscript = nil
            showAPIKeyPlaintext = false
        }
        .onChange(of: appState.selectedSettingsTab) { _, tab in
            if tab != .transcripts { selectedTranscript = nil }
            if tab != .provider { showAPIKeyPlaintext = false }
        }
    }

    private var pageTitle: String {
        switch appState.selectedSettingsTab {
        case .dictation, .caption, .liveChat: mode.title
        case .dictationOptions: "输入设置"
        case .rewrite: "语音改写"
        case .dictionary, .floatingWindow: mode.detailTitle
        case .transcripts: mode.historyTitle
        case .provider: "API 与模型"
        case .logs: "运行日志"
        }
    }

    private var launchSection: some View {
        Section("启动与快捷键") {
            Toggle("打开 DictaTrio 时自动开始\(mode == .translate ? "翻译" : "对话")",
                   isOn: appState.binding(mode == .translate ? \.autoStartTranslation : \.autoStartConversation))
            if appState.settings.dictationEnabled {
                Toggle("在翻译和对话中也启用听写快捷键", isOn: appState.binding(\.dictationAcrossModes))
            }
        }
    }

    // MARK: - Fast Voice Dictation Form

    private var dictationForm: some View {
        Form {
            Section("说完后") {
                Toggle("自动输入到当前光标", isOn: appState.binding(\.dictationAutoPaste))
                if appState.settings.dictationAutoPaste {
                    if dictation.voiceInputEnabled {
                        Toggle("听写时临时切换到 DictaTrio Voice", isOn: appState.binding(\.dictationTemporaryInputSource))
                        Text("适用于支持系统输入法的输入框，无需逐个授权。完成或取消后切回原输入法。也可在菜单栏手动选择 DictaTrio Voice。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !dictation.accessibilityTrusted && !dictation.usesVoiceInput {
                        HStack {
                            Label("使用其他输入法时，按应用授权", systemImage: "lock")
                            Spacer()
                            Button("去授权") { dictation.requestAccessibilityPermission() }
                        }
                        Text(TextInjector.permissionInstructions).font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("自动输入后保留原剪贴板", isOn: appState.binding(\.dictationRestoreClipboard))
                    Text("只填入开始说话时的输入框。光标移动后，按 ⌘V 粘贴。")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text(pasteCheckResult ?? "在已授权应用的空白输入框中试填「DictaTrio」。")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        VStack(alignment: .trailing) {
                            if dictation.voiceInputEnabled { testMenu(useInputMethod: true) }
                            testMenu(useInputMethod: false)
                        }
                    }
                } else {
                    Text("仅复制结果，按 ⌘V 粘贴。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("快捷键") {
                Picker("听写键", selection: appState.binding(\.dictationHotkey)) {
                    ForEach(DictationHotkey.allCases) { Text($0.title).tag($0) }
                }
                Picker("触发方式", selection: appState.binding(\.dictationTriggerStyle)) {
                    ForEach(DictationTriggerStyle.allCases) { Text($0.title).tag($0) }
                }
                if appState.settings.dictationTriggerStyle == .hybrid {
                    Text("轻点少于 0.26 秒可免提。点 ✓ 完成，按 Esc 取消。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("专属改写键", selection: appState.binding(\.dictationEditHotkey)) {
                    ForEach(DictationEditHotkey.allCases) { Text($0.title).tag($0) }
                }
                if appState.settings.dictationEditHotkey.conflicts(with: appState.settings.dictationHotkey) {
                    Text("快捷键相同，当前只响应语音输入键。").font(.caption).foregroundStyle(.orange)
                } else if appState.settings.dictationEditHotkey != appState.settings.effectiveEditHotkey {
                    let key = appState.settings.effectiveEditHotkey
                    Text(key == .none ? "此组合键已被系统占用，请换一个改写键。" : "此组合键已被系统占用，实际使用 \(key.title)。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("改写键打开 DictaTrio 草稿。在草稿中再按一次，说出修改要求。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("识别与输出") {
                Picker("麦克风", selection: appState.binding(\.selectedMicrophoneDeviceUID)) {
                    Text("系统默认").tag(nil as String?)
                    ForEach(appState.availableMicrophones) { device in
                        Text(device.name).tag(device.uid as String?)
                    }
                }
                Picker("转录模式", selection: appState.binding(\.dictationMode)) {
                    ForEach(DictationTranscriptionMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("识别语言", selection: appState.binding(\.dictationLanguageHint)) {
                    ForEach(DictationLanguageHint.presets, id: \.id) { Text($0.name).tag($0.id) }
                }
                Picker("语境润色", selection: appState.binding(\.dictationContextPolishMode)) {
                    ForEach(DictationContextPolishMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("输出语言", selection: appState.binding(\.dictationOutputLanguage)) {
                    ForEach(AppSettings.dictationOutputLanguages, id: \.self) { language in
                        Text(language.isEmpty ? "保持原语言" : language).tag(language)
                    }
                }
                Toggle("端侧即时预览（Apple 神经网络引擎）", isOn: appState.binding(\.dictationOnDevicePreview))
                Toggle("听写优先使用端侧识别", isOn: appState.binding(\.dictationLocalFastMode))
                if appState.settings.dictationLocalFastMode {
                    Text("端侧识别不可用或未识别出文字时，音频可能发送给 Gemini。语音改写、翻译和指定的润色任务也会使用 Gemini。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if (appState.settings.dictationOnDevicePreview || appState.settings.dictationLocalFastMode) && !speechAuthorized {
                    HStack {
                        Label("启用端侧识别需授予系统语音识别权限", systemImage: "waveform.badge.mic")
                            .font(.caption)
                        Spacer()
                        Button("去授权") {
                            Task { speechAuthorized = await OnDeviceSpeechRecognizer.requestAuthorization() }
                        }
                    }
                }
            }
            Section {
                DisclosureGroup("更多选项") {
                    Picker("浮窗位置", selection: appState.binding(\.dictationHUDPosition)) {
                        ForEach(DictationHUDPosition.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("在翻译和对话中也启用听写快捷键", isOn: appState.binding(\.dictationAcrossModes))
                    Toggle("完成后预热连接 95 秒", isOn: appState.binding(\.dictationPrewarmConnection))
                    Toggle("播放提示音", isOn: appState.binding(\.dictationPlaySoundEffects))
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            appState.refreshAvailableMicrophones()
            refreshPasteTargets()
            dictation.refreshAccessibilityStatus()
            speechAuthorized = OnDeviceSpeechRecognizer.isAuthorized
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPasteTargets()
            dictation.refreshAccessibilityStatus()
            speechAuthorized = OnDeviceSpeechRecognizer.isAuthorized
        }
    }

    private func testMenu(useInputMethod: Bool) -> some View {
        Menu(checkingPaste ? "测试中…" : (useInputMethod ? "测试输入法" : "测试粘贴")) {
            ForEach(pasteTargets, id: \.processIdentifier) { app in
                Button(app.localizedName ?? "应用") {
                    checkingPaste = true
                    Task {
                        pasteCheckResult = await TextInjector.testPaste(into: app, useInputMethod: useInputMethod)
                        checkingPaste = false
                    }
                }
            }
        }
        .fixedSize()
        .disabled(checkingPaste || dictation.phase.isActive || pasteTargets.isEmpty)
    }

    private func refreshPasteTargets() {
        pasteTargets = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0 != .current && !$0.isTerminated }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    private var dictionaryForm: some View {
        let parsed = DictionaryRuleParser.cached(appState.settings.dictationCustomVocabulary)
        return Form {
            Section {
                LabeledContent("识别词", value: "\(parsed.vocabularyTerms.count) / 1,000")
                LabeledContent("替换规则", value: "\(parsed.replacementRules.count)")
            }
            Section("个人词典") {
                TextEditor(text: appState.binding(\.dictationCustomVocabulary))
                    .font(.body).frame(minHeight: 180)
                Text("用换行、逗号或分号分隔，最多 1,000 个识别词。可直接填写专有名词，或用箭头指定替换。")
                Text("Gemini, SwiftUI\ndicta trio -> DictaTrio\n我的邮箱 → name@example.com")
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
    }

    private var dictationHistorySection: some View {
        Section {
            if dictation.history.isEmpty {
                Text("暂无输入记录").foregroundStyle(.secondary)
            }
            ForEach(dictation.history) { entry in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(entry.isVoiceEdit ? "改写" : "听写")
                            Text(entry.appName)
                            Text(entry.date, format: .dateTime.month().day().hour().minute())
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        Text(entry.text).lineLimit(4).textSelection(.enabled)
                    }
                    Spacer()
                    Button("改写") {
                        dictation.replaceRewrite(with: entry.text)
                        appState.selectedSettingsTab = .rewrite
                    }.disabled(dictation.phase.isActive)
                    Button("复制") { TextInjector.copy(entry.text) }
                }
            }
        } header: {
            HStack {
                Text("最近 20 条输入 · 仅保存在本机")
                Spacer()
                Button("清空", role: .destructive) { confirmClearHistory = true }
                    .disabled(dictation.history.isEmpty)
                    .confirmationDialog("清空本机的全部语音输入记录？", isPresented: $confirmClearHistory) {
                        Button("清空输入历史", role: .destructive) { dictation.clearHistory() }
                    }
            }
        }
    }

    // MARK: - Provider Form

    private var providerForm: some View {
        Form {
            Section("所有模式共用") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Gemini API Key")
                        .font(.subheadline.weight(.medium))

                    Group {
                        if showAPIKeyPlaintext {
                            TextField("输入或粘贴 GEMINI_API_KEY", text: appState.binding(\.apiKey))
                        } else {
                            SecureField("输入或粘贴 GEMINI_API_KEY", text: appState.binding(\.apiKey))
                        }
                    }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)

                    HStack(spacing: 8) {
                        Button {
                            if let pasted = NSPasteboard.general.string(forType: .string)?
                                .trimmingCharacters(in: .whitespacesAndNewlines),
                               !pasted.isEmpty {
                                appState.updateSetting(\.apiKey, to: pasted)
                            }
                        } label: {
                            Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            showAPIKeyPlaintext.toggle()
                        } label: {
                            Label(showAPIKeyPlaintext ? "隐藏" : "显示", systemImage: showAPIKeyPlaintext ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.bordered)

                        Spacer()

                        if isCheckingToken {
                            ProgressView()
                                .controlSize(.small)
                        } else if let isValid = isTokenValid {
                            Image(systemName: isValid ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .foregroundColor(isValid ? .green : .red)
                                .help(tokenCheckError ?? (isValid ? "API Key 有效" : "验证失败"))
                        }

                        Button("验证 Key") {
                            Task {
                                isCheckingToken = true
                                isTokenValid = nil
                                tokenCheckError = nil
                                do {
                                    try await appState.verifyGeminiToken()
                                    isTokenValid = true
                                    appState.clearError()
                                } catch {
                                    isTokenValid = false
                                    tokenCheckError = error.localizedDescription
                                }
                                isCheckingToken = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(appState.settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCheckingToken)
                    }
                }
                .padding(.vertical, 4)

                if let error = tokenCheckError, !error.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                } else if isTokenValid == true {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("连接成功")
                            .font(.caption)
                            .foregroundStyle(.green)
                        Spacer()
                        Button(mode == .dictation ? "前往试说" : "返回" + mode.title) {
                            appState.selectedSettingsTab = mode.homeTab
                        }
                    }
                } else if let err = appState.lastError, err.action == .openAPIKeySettings {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(err.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
                            Text(err.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }

            }
            Section(mode.title) {
                switch mode {
                case .translate:
                    Picker("模型", selection: appState.binding(\.translateModelID)) {
                        ForEach(LiveSessionMode.translate.presetModels, id: \.self) { Text($0).tag($0) }
                    }
                case .conversation:
                    Picker("模型", selection: appState.binding(\.liveChatModelID)) {
                        ForEach(LiveSessionMode.conversation.presetModels, id: \.self) { Text($0).tag($0) }
                    }
                case .dictation:
                    Picker("模型", selection: appState.binding(\.dictationModelID)) {
                        ForEach(AppSettings.dictationPresetModels, id: \.self) { Text($0).tag($0) }
                    }
                }
                Text("首选模型不可用时，自动尝试兼容版本。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: appState.settings.apiKey) { _, _ in
            isTokenValid = nil
            tokenCheckError = nil
        }
    }

    // MARK: - Caption / Translate Form

    private var captionForm: some View {
        Form {
            Section("翻译与音频") {
                Picker("字幕显示模式", selection: appState.binding(\.subtitleDisplayMode)) {
                    ForEach(SubtitleDisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Picker("音频来源", selection: appState.binding(\.audioSource)) {
                    ForEach(AudioSource.allCases) { source in
                        Text(source.title).tag(source)
                    }
                }
                .pickerStyle(.segmented)

                if appState.settings.audioSource == .microphone || appState.settings.audioSource == .both {
                    Picker("麦克风", selection: appState.binding(\.selectedMicrophoneDeviceUID)) {
                        Text("系统默认").tag(nil as String?)
                        ForEach(appState.availableMicrophones) { device in
                            Text(device.name).tag(device.uid as String?)
                        }
                    }
                    .onAppear { appState.refreshAvailableMicrophones() }
                }

                Picker("目标语言", selection: appState.binding(\.targetLanguageCode)) {
                    ForEach(TranslationLanguage.all) { language in
                        Text(language.name).tag(language.id)
                    }
                }

                Stepper(
                    "显示 \(appState.settings.visibleSubtitleLines) 行字幕",
                    value: appState.binding(\.visibleSubtitleLines),
                    in: 1...10
                )

                HStack(spacing: 8) {
                    Text("复制当前字幕")
                    Spacer()
                    Button("原文") { appState.copyCurrentSubtitles(.originalOnly) }
                        .buttonStyle(.bordered)
                    Button("译文") { appState.copyCurrentSubtitles(.translatedOnly) }
                        .buttonStyle(.bordered)
                    Button("双语") { appState.copyCurrentSubtitles(.bilingual) }
                        .buttonStyle(.borderedProminent)
                }

                Picker("同传输出音色", selection: appState.binding(\.translateVoiceName)) {
                    Text("自动克隆原声（默认）").tag("")
                    ForEach(LivePresetVoice.featured) { voice in
                        Text(voice.label).tag(voice.id)
                    }
                }

                Toggle("过滤语气词和口吃重复", isOn: appState.binding(\.filterFillerWords))

                Toggle("原声已是目标语时仍复述", isOn: appState.binding(\.echoTargetLanguage))

                HStack {
                    Text("译文语音播报")
                    Spacer()
                    Button {
                        appState.updateSetting(\.audioPlayerMuted, to: !appState.settings.audioPlayerMuted)
                    } label: {
                        Image(systemName: appState.settings.audioPlayerMuted || appState.settings.audioPlayerVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .frame(width: 20)
                    }
                    .buttonStyle(.plain)

                    Slider(value: appState.binding(\.audioPlayerVolume), in: 0...1)
                        .disabled(appState.settings.audioPlayerMuted)
                        .frame(width: 110)

                    Text(appState.settings.audioPlayerMuted ? "静音" : "\(Int(appState.settings.audioPlayerVolume * 100))%")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }

            launchSection
            Section {
                DisclosureGroup("翻译术语与风格") {
                    TextEditor(text: appState.binding(\.userPrompt)).font(.body).frame(minHeight: 84)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var floatingForm: some View {
        Form {
            Section("浮窗行为") {
                Toggle("始终置顶", isOn: appState.binding(\.alwaysOnTop))
                Toggle("拖到屏幕边缘时自动贴边", isOn: appState.binding(\.edgeSnapEnabled))
                if mode == .translate {
                    Toggle("鼠标穿透", isOn: appState.binding(\.clickThroughOverlay))
                    Toggle("静音一段时间后自动停止", isOn: appState.binding(\.autoHideOnSilence))
                    if appState.settings.autoHideOnSilence {
                        Picker("等待时长", selection: appState.binding(\.autoHideSilenceSeconds)) {
                            ForEach([10, 15, 30, 60], id: \.self) { Text("\($0) 秒").tag(Double($0)) }
                        }
                    }
                }
                Button("重置位置与大小") {
                    NotificationCenter.default.post(name: .resetCaptionWindowLayout, object: nil)
                }
            }
            if mode == .translate {
                subtitleStyle
            } else {
                Section("外观") {
                    HStack {
                        Text("背景不透明度")
                        Slider(value: appState.binding(\.liveChatBackgroundOpacity), in: 0.72...0.95)
                        Text("\(Int(appState.settings.liveChatBackgroundOpacity * 100))%").monospacedDigit()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var subtitleStyle: some View {
        Section("字幕样式") {
            HStack {
                Text("主字幕字号")
                Slider(value: appState.binding(\.subtitleFontSize), in: 14...56, step: 1)
                Text("\(Int(appState.settings.subtitleFontSize)) pt")
                    .monospacedDigit()
                    .frame(width: 48, alignment: .trailing)
            }
            if appState.settings.subtitleDisplayMode == .bilingual {
                HStack {
                    Text("原文字号比例")
                    Slider(value: appState.binding(\.originalFontScale), in: 0.55...1.0, step: 0.05)
                    Text("\(Int(appState.settings.originalFontScale * 100))%")
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
            }
            HStack {
                Text("背景不透明度")
                Slider(value: appState.binding(\.backgroundOpacity), in: 0.0...0.95)
                Text(appState.settings.backgroundOpacity <= 0.02 ? "纯字幕" : "\(Int(appState.settings.backgroundOpacity * 100))%")
                    .monospacedDigit()
                    .frame(width: 52, alignment: .trailing)
            }
            Toggle("平滑滚动并自动断行", isOn: appState.binding(\.smoothSubtitlePacing))
            Picker("字体", selection: appState.binding(\.subtitleFontName)) {
                ForEach(SubtitleFontName.allCases) { font in
                    Text(font.displayName).tag(font)
                }
            }
            Toggle("字幕居中对齐", isOn: appState.binding(\.subtitleCentered))
            HStack(spacing: 12) {
                Text("样式")
                Spacer()
                Toggle(isOn: appState.binding(\.subtitleIsBold)) {
                    Text("B").font(.system(size: 14, weight: .bold))
                }.toggleStyle(.button)
                Toggle(isOn: appState.binding(\.subtitleIsItalic)) {
                    Text("I").font(.system(size: 14, weight: .regular).italic())
                }.toggleStyle(.button)
                Toggle(isOn: appState.binding(\.subtitleIsUnderline)) {
                    Text("U").font(.system(size: 14, weight: .regular)).underline()
                }.toggleStyle(.button)
            }
            HStack(spacing: 8) {
                Text("译文颜色")
                Spacer()
                ForEach(SubtitleColor.presets, id: \.name) { preset in
                    colorSwatch(preset.color, selected: appState.settings.subtitleColor == preset.color) {
                        appState.updateSetting(\.subtitleColor, to: preset.color)
                    }
                }
            }
            if appState.settings.subtitleDisplayMode == .bilingual {
                HStack(spacing: 8) {
                    Text("原文颜色")
                    Spacer()
                    ForEach(SubtitleColor.presets, id: \.name) { preset in
                        colorSwatch(preset.color, selected: appState.settings.originalSubtitleColor == preset.color) {
                            appState.updateSetting(\.originalSubtitleColor, to: preset.color)
                        }
                    }
                }
            }
            VStack(alignment: appState.settings.subtitleCentered ? .center : .leading, spacing: 4) {
                if appState.settings.subtitleDisplayMode != .translatedOnly {
                    Text("Welcome back! Today we are exploring Gemini 4 Live.")
                        .font(.system(size: CGFloat(appState.settings.subtitleFontSize * appState.settings.originalFontScale)))
                        .italic(appState.settings.subtitleIsItalic)
                        .foregroundStyle(appState.settings.originalSubtitleColor.swiftUIColor)
                }
                if appState.settings.subtitleDisplayMode != .originalOnly {
                    Text("欢迎回来！今天我们来体验 Gemini 4 Live 实时双语字幕。")
                        .font(.system(size: CGFloat(appState.settings.subtitleFontSize)))
                        .bold(appState.settings.subtitleIsBold)
                        .italic(appState.settings.subtitleIsItalic)
                        .underline(appState.settings.subtitleIsUnderline)
                        .foregroundStyle(appState.settings.subtitleColor.swiftUIColor)
                }
            }
            .frame(maxWidth: .infinity, alignment: appState.settings.subtitleCentered ? .center : .leading)
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(red: 0.06, green: 0.07, blue: 0.10).opacity(appState.settings.backgroundOpacity))
            )
        }
    }

    // MARK: - Live Chat Form

    private var liveChatForm: some View {
        Form {
            Section("语音与共享") {
                Picker("对话音频来源", selection: appState.binding(\.liveChatAudioSource)) {
                    ForEach(AudioSource.allCases) { source in
                        Text(source.title).tag(source)
                    }
                }
                .pickerStyle(.segmented)

                if appState.settings.liveChatAudioSource == .microphone || appState.settings.liveChatAudioSource == .both {
                    Picker("麦克风", selection: appState.binding(\.selectedMicrophoneDeviceUID)) {
                        Text("系统默认").tag(nil as String?)
                        ForEach(appState.availableMicrophones) { device in
                            Text(device.name).tag(device.uid as String?)
                        }
                    }
                    .onAppear { appState.refreshAvailableMicrophones() }
                }

                Picker("预设音色", selection: appState.binding(\.liveChatVoiceName)) {
                    ForEach(LivePresetVoice.featured) { voice in
                        Text(voice.label).tag(voice.id)
                    }
                }

                Picker("思考深度 (Thinking Level)", selection: appState.binding(\.liveChatThinkingLevel)) {
                    ForEach(LiveThinkingLevel.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }

                Toggle("共享屏幕画面 (1fps)", isOn: appState.binding(\.liveChatShareScreenVideo))
                Toggle("启用 Google 搜索实时联网", isOn: appState.binding(\.liveChatEnableGoogleSearch))
                Toggle("静音 Gemini 语音输出（仅看文字回复）", isOn: appState.binding(\.liveChatMuted))
            }

            launchSection
            Section("对话角色与偏好") {
                TextEditor(text: appState.binding(\.liveChatSystemPrompt))
                    .font(.body)
                    .frame(minHeight: 100)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Logs View

    private var logsView: some View {
        VStack(spacing: 0) {
            HStack {
                Text("运行日志")
                    .font(.headline)
                Spacer()
                Button {
                    appState.clearLogs()
                } label: {
                    Label("清空", systemImage: "trash")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(appState.logs) { entry in
                            LogRow(entry: entry)
                                .id(entry.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
                .onChange(of: appState.logs.last?.id) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id, anchor: .bottom)
                }
            }
        }
    }

    private func colorSwatch(_ color: SubtitleColor, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(color.swiftUIColor)
                .frame(width: 18, height: 18)
                .overlay(
                    Circle()
                        .stroke(Color.primary, lineWidth: selected ? 2 : 0)
                        .frame(width: 22, height: 22)
                )
        }
        .buttonStyle(.plain)
    }
}

struct LogRow: View {
    let entry: LogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(entry.level == .error ? Color.red : Color.secondary.opacity(0.55))
                .frame(width: 7, height: 7)
                .padding(.top, 6)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.timestamp, style: .time)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(entry.message)
                    .font(.callout)
                    .textSelection(.enabled)
                    .foregroundStyle(entry.level == .error ? .red : .primary)
            }
        }
    }
}

#Preview {
    let state = AppState()
    return SettingsView()
        .environmentObject(state)
        .environmentObject(DictationController(appState: state))
}
