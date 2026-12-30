import SwiftUI
import AppKit

struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleNSView {
        DragHandleNSView()
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {}
}

final class DragHandleNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

struct CaptionView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var dictation: DictationController
    @FocusState private var chatInputFocused: Bool
    let onClose: () -> Void

    @State private var isHovered = false
    @State private var isScrolledUp = false
    @State private var scrollToBottomTrigger = 0

    private var showHeaderControls: Bool {
        appState.settings.sessionMode == .conversation
            || isHovered
            || !appState.isRunning
            || appState.statusLevel == .error
            || appState.statusLevel == .connecting
            || appState.copiedFeedbackLabel != nil
            || appState.needsChineseTargetHint
    }

    private var isPureTransparentSubtitles: Bool {
        appState.settings.sessionMode == .translate && appState.settings.backgroundOpacity <= 0.02
    }

    var body: some View {
        ZStack {
            if !isPureTransparentSubtitles {
                // Extend dark frosted glass behind the transparent titlebar so macOS clips all 4 corners natively
                VisualEffectView(
                    material: .hudWindow,
                    blendingMode: .behindWindow,
                    state: .active
                )
                .opacity(appState.settings.sessionMode == .conversation
                         ? appState.settings.liveChatBackgroundOpacity
                         : min(0.95, appState.settings.backgroundOpacity))
                .ignoresSafeArea()

                Color(red: 0.06, green: 0.07, blue: 0.10)
                    .opacity(appState.settings.sessionMode == .conversation
                             ? appState.settings.liveChatBackgroundOpacity
                             : appState.settings.backgroundOpacity)
                    .ignoresSafeArea()
            } else if isHovered || !appState.isRunning {
                // Keep 0% background genuinely clear even on hover — only show a delicate hairline guide border
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.gray.opacity(0.42), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .padding(1)
                    .allowsHitTesting(false)
            }

            WindowDragHandle()
                .ignoresSafeArea()

            if appState.settings.sessionMode == .translate {
                translateContent
            } else {
                liveChatContent
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .top) {
            ZStack(alignment: .leading) {
                WindowDragHandle()
                    .frame(height: 36)

                HStack(spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        topControls(compact: false).fixedSize()
                        topControls(compact: true).fixedSize()
                    }

                    Spacer(minLength: 6)
                        .allowsHitTesting(false)

                    settingsShortcutButton
                    closeButton
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .opacity(showHeaderControls ? 1 : 0)
                .animation(.easeInOut(duration: 0.16), value: showHeaderControls)
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .preferredColorScheme(.dark)
        .onHover { hovering in
            isHovered = hovering
            appState.isHoveringCaptionWindow = hovering
        }
        .onDisappear {
            appState.chatInputFocused = false
            appState.isHoveringCaptionWindow = false
            appState.isReadingCaptionHistory = false
        }
        .onChange(of: isScrolledUp) { _, newValue in
            appState.isReadingCaptionHistory = newValue
        }
    }

    // MARK: - Translate Subtitle Body

    private var translateContent: some View {
        VStack(spacing: 0) {
            if appState.statusLevel == .error {
                errorBanner
                    .padding(.top, 38)
                    .padding(.horizontal, 12)
            }

            if appState.needsChineseTargetHint {
                languageMismatchBanner
                    .padding(.top, appState.statusLevel == .error ? 6 : 38)
                    .padding(.horizontal, 12)
            }

            let items = appState.subtitleItems
            if items.isEmpty {
                Spacer(minLength: 0)
                VStack(spacing: 5) {
                    if appState.statusLevel == .connecting {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(appState.statusMessage)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white.opacity(0.9))
                        }
                    } else if appState.isRunning {
                        Text(appState.statusMessage)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                        Text("正在实时监听音频（目标语：\(TranslationLanguage.name(for: appState.settings.targetLanguageCode))）")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                    } else if appState.statusLevel != .error {
                        Text("点击左上角 ▶ 开始实时翻译")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        Text("向上滚动回看。点「复制」提取字幕或用语音改写。")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.58))
                    }
                }
                .multilineTextAlignment(.center)
                .allowsHitTesting(false)
                .padding(.horizontal, 16)
                .padding(.top, appState.statusLevel == .error ? 6 : 28)
                Spacer(minLength: 0)
            } else {
                ZStack(alignment: .bottomTrailing) {
                    CaptionScrollTextView(
                        items: items,
                        settings: appState.settings,
                        isScrolledUp: $isScrolledUp,
                        scrollToBottomTrigger: scrollToBottomTrigger
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, (appState.statusLevel == .error || appState.needsChineseTargetHint) ? 6 : (showHeaderControls ? 44 : 8))
                    .padding(.bottom, 6)

                    if isScrolledUp {
                        Button {
                            scrollToBottomTrigger += 1
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 10, weight: .bold))
                                Text("回到最新")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(Color.accentColor.opacity(0.9))
                                    .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 18)
                        .padding(.bottom, 10)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
        }
    }

    private var languageMismatchBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "globe")
                .foregroundStyle(.yellow)
            Text("当前目标语言为 English，播放英文视频时不会生成中文译文。")
                .font(.caption)
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("一键切为简体中文") {
                appState.switchTargetLanguageToSimplifiedChinese()
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.28))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.orange.opacity(0.65), lineWidth: 1)
                )
        )
    }

    // MARK: - Conversational Live Body

    private var liveChatContent: some View {
        VStack(spacing: 0) {
            WindowDragHandle()
                .frame(height: 40)

            if appState.statusLevel == .error {
                errorBanner
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if appState.chatMessages.isEmpty && appState.liveUserDraft.isEmpty && appState.liveModelDraft.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: "waveform.and.mic")
                                    .font(.system(size: 26))
                                    .foregroundStyle(.cyan.opacity(0.8))
                                Text("Gemini 4 Live 实时对话")
                                    .font(.headline)
                                    .foregroundStyle(.white.opacity(0.92))
                                Text(appState.isRunning
                                     ? "直接说话实时对话，或点「听写」先生成文字草稿。"
                                     : "点 ▶ 开始对话，也可以打字或听写草稿。")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.65))
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                            .padding(.horizontal, 20)
                            .allowsHitTesting(false)
                        }

                        ForEach(appState.chatMessages) { msg in
                            chatBubble(role: msg.role, text: msg.text, isDraft: false)
                                .id(msg.id.uuidString)
                        }

                        if !appState.liveUserDraft.isEmpty {
                            chatBubble(role: .user, text: appState.liveUserDraft, isDraft: true)
                                .id("draft-user")
                        }

                        if !appState.liveModelDraft.isEmpty {
                            chatBubble(role: .model, text: appState.liveModelDraft, isDraft: true)
                                .id("draft-model")
                        }

                        if appState.isRunning && appState.interactionStatus == "IN_PROGRESS" && appState.liveModelDraft.isEmpty {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Gemini 思考中…")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.8))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(.white.opacity(0.14)))
                            .id("thinking-indicator")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .onChange(of: appState.chatMessages.count) { _, _ in
                    scrollToLatestChat(proxy: proxy)
                }
                .onChange(of: appState.liveModelDraft) { _, _ in
                    scrollToLatestChat(proxy: proxy)
                }
                .onChange(of: appState.liveUserDraft) { _, _ in
                    scrollToLatestChat(proxy: proxy)
                }
            }

            Divider().overlay(.white.opacity(0.15))

            liveChatInputBar
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    private var errorBanner: some View {
        let err = appState.lastError ?? AppState.diagnoseError(appState.statusMessage)
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.yellow)

            VStack(alignment: .leading, spacing: 2) {
                Text(err.title)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                Text(err.detail)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(3)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 4)

            Button(err.actionTitle) {
                appState.performErrorAction(err.action)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)

            Button {
                appState.clearError()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help("关闭错误提示并停止")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.red.opacity(0.36))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.red.opacity(0.75), lineWidth: 1)
                )
        )
    }

    private func scrollToLatestChat(proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.18)) {
            if !appState.liveModelDraft.isEmpty {
                proxy.scrollTo("draft-model", anchor: .bottom)
            } else if !appState.liveUserDraft.isEmpty {
                proxy.scrollTo("draft-user", anchor: .bottom)
            } else if let lastID = appState.chatMessages.last?.id.uuidString {
                proxy.scrollTo(lastID, anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private func chatBubble(role: LiveChatRole, text: String, isDraft: Bool) -> some View {
        HStack {
            if role == .user { Spacer(minLength: 40) }
            VStack(alignment: role == .user ? .trailing : .leading, spacing: 2) {
                Text(role == .user ? "你" : "Gemini 4 Live")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(role == .user ? Color.cyan : Color.white.opacity(0.65))
                Text(text)
                    .font(.system(size: 14, weight: role == .model ? .medium : .regular))
                    .foregroundStyle(.white.opacity(isDraft ? 0.85 : 0.98))
                    .textSelection(.enabled)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(role == .user ? Color.cyan.opacity(0.26) : Color.white.opacity(0.14))
                    )
                    .contextMenu {
                        Button("复制消息") { TextInjector.copy(text) }
                        Button("语音改写后复制…") { dictation.rewriteForClipboard(text) }
                            .disabled(dictation.phase.isActive || isDraft)
                    }
            }
            if role == .model { Spacer(minLength: 40) }
        }
    }

    private var liveChatInputBar: some View {
        HStack(spacing: 8) {
            Button {
                appState.toggleMicMuteInChat()
            } label: {
                Image(systemName: appState.isMicMutedInChat || dictation.phase.isActive ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(appState.isMicMutedInChat ? .red : .white.opacity(0.9))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .disabled(dictation.phase.isActive || appState.settings.liveChatAudioSource == .screen)
            .help(dictation.phase.isActive ? "听写时暂停对话麦克风" : (appState.isMicMutedInChat ? "取消麦克风静音" : "静音麦克风"))

            Button {
                appState.updateSetting(\.liveChatShareScreenVideo, to: !appState.settings.liveChatShareScreenVideo)
            } label: {
                Image(systemName: appState.settings.liveChatShareScreenVideo ? "video.fill" : "video.slash")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(appState.settings.liveChatShareScreenVideo ? .green : .white.opacity(0.8))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(appState.settings.liveChatShareScreenVideo ? .green.opacity(0.25) : .white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .help(appState.settings.liveChatShareScreenVideo ? "关闭屏幕画面共享" : "开启屏幕画面共享 (1fps 发给 Gemini)")

            TextField("输入问题，回车发送…", text: $appState.chatInputText)
                .textFieldStyle(.plain)
                .focused($chatInputFocused)
                .onChange(of: chatInputFocused) { _, value in appState.chatInputFocused = value }
                .onChange(of: dictation.isDraftingChat) { _, drafting in
                    if !drafting && appState.isRunning { chatInputFocused = true }
                }
                .disabled(dictation.isDraftingChat)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.white.opacity(0.14))
                )
                .onSubmit {
                    appState.sendChatText()
                }

            if dictation.isDraftingChat {
                Button { dictation.cancelDictation() } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .help("取消听写")
            }
            Button {
                if dictation.isDraftingChat { dictation.stopAndInject() }
                else { dictation.beginChatDraft() }
            } label: {
                Label(dictation.isDraftingChat ? (dictation.phase == .recording ? "完成" : "处理中") : "听写",
                      systemImage: dictation.isDraftingChat ? "checkmark" : "waveform")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.cyan)
                    .padding(.horizontal, 9).frame(height: 26)
                    .background(.cyan.opacity(0.14), in: Capsule())
            }
            .fixedSize()
            .buttonStyle(.plain)
            .disabled(dictation.phase.isActive && (!dictation.isDraftingChat || dictation.phase != .recording))
            .help("用 Typeless 听写到草稿，确认后再发送。右键可改写整段草稿。")
            .contextMenu {
                Button("语音改写整段草稿…") { dictation.beginChatDraft(edit: true) }
                    .disabled(appState.chatInputText.isEmpty || dictation.phase.isActive)
            }

            Button {
                appState.sendChatText()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(appState.chatInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .white.opacity(0.35) : .cyan)
            }
            .buttonStyle(.plain)
            .disabled(dictation.isDraftingChat || appState.chatInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("发送文字消息")
        }
    }

    // MARK: - Top Controls Pill

    private func topControls(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Button {
                appState.toggle()
            } label: {
                Image(systemName: appState.isSessionActive ? "stop.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .foregroundStyle(appState.isSessionActive ? Color(red: 1.0, green: 0.42, blue: 0.42) : Color.green)
            .help(appState.isSessionActive ? "停止并关闭字幕框" : "开始")

            StatusDot(level: appState.statusLevel)

            Menu {
                ModeChoices(state: appState, openAfterSwitch: true)
            } label: {
                Text(appState.settings.sessionMode.shortTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .menuStyle(.borderlessButton)
            .disabled(dictation.phase.isActive)
            .fixedSize()
            .help("切换模式并结束当前会话")

            if appState.settings.sessionMode == .translate {
                // Quick Target Language Menu
                Menu {
                    Section("常用目标语言") {
                        ForEach(TranslationLanguage.featured) { lang in
                            Button {
                                appState.updateSetting(\.targetLanguageCode, to: lang.id)
                            } label: {
                                if TranslationLanguage.normalizeCode(appState.settings.targetLanguageCode) == lang.id {
                                    Label(lang.name, systemImage: "checkmark")
                                } else {
                                    Text(lang.name)
                                }
                            }
                        }
                    }
                    Divider()
                    Section("更多语言") {
                        ForEach(TranslationLanguage.all.dropFirst(TranslationLanguage.featured.count)) { lang in
                            Button {
                                appState.updateSetting(\.targetLanguageCode, to: lang.id)
                            } label: {
                                if TranslationLanguage.normalizeCode(appState.settings.targetLanguageCode) == lang.id {
                                    Label(lang.name, systemImage: "checkmark")
                                } else {
                                    Text(lang.name)
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text("→ \(TranslationLanguage.shortName(for: appState.settings.targetLanguageCode))")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(TranslationLanguage.normalizeCode(appState.settings.targetLanguageCode) == "en" ? .yellow : .cyan)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.white.opacity(0.14)))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("选择翻译目标语言")

                if compact {
                    Menu {
                        Picker("字幕", selection: appState.binding(\.subtitleDisplayMode)) {
                            ForEach(SubtitleDisplayMode.allCases) { Text($0.title).tag($0) }
                        }
                        Picker("行数", selection: appState.binding(\.visibleSubtitleLines)) {
                            ForEach([1, 2, 3, 4, 5, 6, 8, 10], id: \.self) { Text("\($0) 行").tag($0) }
                        }
                        Divider()
                        Toggle("始终置顶", isOn: appState.binding(\.alwaysOnTop))
                        Button(isPureTransparentSubtitles ? "恢复背景" : "透明背景") {
                            appState.updateSetting(\.backgroundOpacity, to: isPureTransparentSubtitles ? 0.75 : 0.0)
                        }
                        Toggle("鼠标穿透", isOn: appState.binding(\.clickThroughOverlay))
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("字幕与浮窗")
                } else {
                    // Bilingual / Translated / Original cycle pill
                    Button {
                        appState.updateSetting(\.subtitleDisplayMode, to: appState.settings.subtitleDisplayMode.next)
                    } label: {
                        Text(appState.settings.subtitleDisplayMode.shortTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .help("切换字幕显示：双语 / 仅译文 / 仅原文")

                    // Visible lines picker (1..10, default 1)
                    Menu {
                        ForEach([1, 2, 3, 4, 5, 6, 8, 10], id: \.self) { count in
                            Button {
                                appState.updateSetting(\.visibleSubtitleLines, to: count)
                            } label: {
                                if appState.settings.visibleSubtitleLines == count {
                                    Label("\(count) 行字幕", systemImage: "checkmark")
                                } else {
                                    Text("\(count) 行字幕")
                                }
                            }
                        }
                    } label: {
                        Text("\(appState.settings.visibleSubtitleLines)行")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(.white.opacity(0.14)))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("设置字幕框显示行数（默认 1 行，随时可向上滚动回看）")
                }

                Menu {
                    if let line = AppState.latestSubtitle(in: appState.subtitleItems) {
                        Section("最近一句") {
                            if let original = line.original, !original.isEmpty {
                                Button("复制原文") { appState.copySubtitleLine(original) }
                            }
                            if !line.translated.isEmpty {
                                Button("复制译文") { appState.copySubtitleLine(line.translated) }
                            }
                            let source = line.translated.isEmpty ? (line.original ?? "") : line.translated
                            Button(line.translated.isEmpty ? "语音改写原文后复制…" : "语音改写译文后复制…") {
                                dictation.rewriteForClipboard(source)
                            }
                            .disabled(dictation.phase.isActive)
                        }
                        Divider()
                    }
                    Button {
                        appState.copyCurrentSubtitles(.originalOnly)
                    } label: {
                        Label("复制全部原文", systemImage: "doc.on.doc")
                    }

                    Button {
                        appState.copyCurrentSubtitles(.translatedOnly)
                    } label: {
                        Label("复制全部译文", systemImage: "doc.on.doc")
                    }

                    Button {
                        appState.copyCurrentSubtitles(.bilingual)
                    } label: {
                        Label("复制全部双语字幕", systemImage: "doc.on.doc.fill")
                    }

                    Divider()

                    Button(role: .destructive) {
                        appState.clearSubtitles()
                    } label: {
                        Label("清空当前字幕", systemImage: "trash")
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: appState.copiedFeedbackLabel != nil ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .semibold))
                        Text(compact && appState.copiedFeedbackLabel != nil ? "完成" : (appState.copiedFeedbackLabel ?? "复制"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(appState.copiedFeedbackLabel != nil ? .green : .white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(appState.copiedFeedbackLabel != nil ? Color.green.opacity(0.22) : Color.white.opacity(0.14)))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("复制最近一句、语音改写或导出全部字幕")
            }

            if appState.isRunning && !compact {
                LiveWaveSoundBar(meter: appState.audioMeter, isActive: showHeaderControls)
                    .transition(.opacity)
            }

            Color.white.opacity(0.22)
                .frame(width: 1, height: 12)

            Button {
                appState.toggleOutputMute()
            } label: {
                let muted = appState.settings.effectiveOutputMuted || appState.settings.audioPlayerVolume == 0
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 18)
            }
            .buttonStyle(.plain)
            .foregroundStyle(appState.settings.effectiveOutputMuted ? .white.opacity(0.55) : .white)
            .help(appState.settings.effectiveOutputMuted ? "开启 AI 语音播报" : "静音 AI 语音（仅看字幕）")

            if !compact {
                Button {
                    appState.toggleAlwaysOnTop()
                } label: {
                    Image(systemName: appState.settings.alwaysOnTop ? "pin.fill" : "pin.slash")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 18)
                }
                .buttonStyle(.plain)
                .foregroundStyle(appState.settings.alwaysOnTop ? .cyan : .white.opacity(0.6))
                .help(appState.settings.alwaysOnTop ? "已置顶悬浮（点击切换为普通窗口）" : "普通窗口（点击开启置顶悬浮）")

                if appState.settings.sessionMode == .translate {
                    Button {
                        let nextOpacity = appState.settings.backgroundOpacity <= 0.02 ? 0.75 : 0.0
                        appState.updateSetting(\.backgroundOpacity, to: nextOpacity)
                    } label: {
                        Image(systemName: appState.settings.backgroundOpacity <= 0.02 ? "rectangle.dashed" : "rectangle.inset.filled")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 18)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(appState.settings.backgroundOpacity <= 0.02 ? .cyan : .white.opacity(0.8))
                    .help(appState.settings.backgroundOpacity <= 0.02 ? "当前为 0% 纯字幕无背景（点击恢复暗色底）" : "切换为 0% 纯字幕无背景")

                    Button {
                        appState.toggleOverlayClickThrough()
                    } label: {
                        Image(systemName: appState.settings.clickThroughOverlay ? "lock.fill" : "lock.open")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 18)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.8))
                    .help("锁定鼠标穿透（开启后可在顶部菜单栏解锁）")
                } else {
                    Button {
                        appState.clearChatHistory()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 18)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.8))
                    .help("清空对话记录")
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.45))
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.75)
                )
        )
    }

    private var settingsShortcutButton: some View {
        Button {
            appState.openSettingsWindow()
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.82))
        .background(
            Circle()
                .fill(Color.black.opacity(0.45))
                .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.75))
        )
        .help("打开主应用设置与日志")
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.86))
        .background(
            Circle()
                .fill(Color.black.opacity(0.45))
                .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.75))
        )
        .help("停止并关闭字幕框")
    }
}
