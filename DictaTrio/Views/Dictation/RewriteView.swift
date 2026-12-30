import SwiftUI

struct RewriteView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var dictation: DictationController
    @State private var copied = false
    @State private var pasteIssue = false
    @FocusState private var focused: Bool

    private var empty: Bool { dictation.rewriteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var active: Bool { dictation.destination == .rewrite && dictation.phase.isActive }

    var body: some View {
        GeometryReader { geometry in
            content
                .frame(width: min(geometry.size.width, 720), height: geometry.size.height)
                .frame(maxWidth: .infinity)
        }
        .onAppear { focused = true }
        .onChange(of: dictation.rewriteText) { copied = false; pasteIssue = false }
        .onDisappear { if active { dictation.cancelDictation() } }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("改写草稿", systemImage: "sparkles").font(.title2.weight(.semibold))
                Spacer()
                Button("粘贴原文") {
                    guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
                        pasteIssue = true
                        return
                    }
                    dictation.replaceRewrite(with: text)
                }
                if !dictation.history.isEmpty {
                    Button("上次听写") { dictation.replaceRewrite(with: dictation.lastDictatedText) }
                }
            }
            .disabled(dictation.phase.isActive)
            VStack(alignment: .leading, spacing: 10) {
                Color.clear
                    .frame(minHeight: 100, maxHeight: .infinity)
                    .overlay(alignment: .topLeading) {
                        TextEditor(text: $dictation.rewriteText)
                            .font(.system(size: 16)).lineSpacing(4)
                            .scrollContentBackground(.hidden).focused($focused)
                            .accessibilityLabel("改写原文和结果").disabled(active)
                        if dictation.rewriteText.isEmpty {
                            Text("在这里输入、粘贴，或点下方的「听写原文」。")
                                .font(.system(size: 16)).foregroundStyle(.tertiary)
                                .padding(.horizontal, 5).allowsHitTesting(false)
                        }
                    }
                Divider()
                HStack {
                    Text("\(dictation.rewriteText.count) 字").monospacedDigit().foregroundStyle(.secondary)
                    if let previous = dictation.previousRewrite {
                        Button("恢复上一版") { dictation.replaceRewrite(with: previous) }.buttonStyle(.link)
                    }
                    Spacer()
                    Button("清空") { dictation.replaceRewrite(with: "") }.disabled(empty)
                    Button {
                        TextInjector.copy(dictation.rewriteText)
                        copied = true
                    } label: { Label(copied ? "已复制" : "复制结果", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    .disabled(empty)
                }.disabled(dictation.phase.isActive)
            }
            .padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(active ? Color.teal : .primary.opacity(0.09)))
            if pasteIssue { Text("剪贴板里没有文字。").foregroundStyle(.secondary) }
            if active {
                HStack {
                    Button(dictation.phase == .recording ? "完成" : "处理中…") { dictation.stopAndInject() }
                        .buttonStyle(DictationButtonStyle()).disabled(dictation.phase != .recording)
                    Button("取消") { dictation.cancelDictation() }.keyboardShortcut(.cancelAction)
                    Text(dictation.displayPreviewText).lineLimit(2).foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 12) {
                    Button {
                        dictation.beginRewrite(edit: !empty)
                    } label: {
                        Label(empty ? "听写原文" : "语音改写", systemImage: empty ? "mic.fill" : "sparkles")
                    }.buttonStyle(DictationButtonStyle())
                    if !empty { Button("继续听写") { dictation.beginRewrite(edit: false) } }
                    Spacer()
                    if state.settings.monitorsDictation, state.settings.effectiveEditHotkey != .none {
                        Text(state.settings.effectiveEditHotkey.title).foregroundStyle(.secondary)
                    }
                }
                .disabled(dictation.phase.isActive)
            }
            Text("点「语音改写」后说“精简成三点”或“翻译成英文”。草稿会随指令交给 Gemini，结果留在这里。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
    }
}
