import SwiftUI

struct TranscriptsView: View {
    @EnvironmentObject private var appState: AppState
    @Binding var selectedSession: TranscriptSession?
    @State private var searchText = ""
    @State private var viewMode: TranscriptViewMode = .both

    @State private var confirmingClear = false
    private var mode: AppMode { appState.settings.appMode }
    private var sessions: [TranscriptSession] {
        appState.transcriptSessions.filter { $0.effectiveMode == mode.liveMode }
    }

    private var filteredSessions: [TranscriptSession] {
        if searchText.isEmpty {
            return sessions
        }
        return sessions.filter {
            $0.fullText.localizedCaseInsensitiveContains(searchText)
            || $0.targetLanguage.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        if let session = selectedSession {
            detailContent(session)
        } else {
            listView
        }
    }

    // MARK: - List View

    private var listView: some View {
        VStack(spacing: 0) {
            listHeader
            Divider()

            if sessions.isEmpty {
                emptyState
            } else {
                VStack(spacing: 0) {
                    searchBar
                    sessionList
                }
            }
        }
    }

    private var listHeader: some View {
        HStack {
            Text("\(sessions.count) 条记录")
                .font(.headline)
            Spacer()
            if sessions.contains(where: { $0.endedAt != nil }) {
                Button(role: .destructive) {
                    confirmingClear = true
                } label: {
                    Label("清空", systemImage: "trash")
                }
                .foregroundStyle(.red)
                .confirmationDialog("清空所有已结束的" + mode.historyTitle + "？", isPresented: $confirmingClear, titleVisibility: .visible) {
                    Button("清空", role: .destructive) {
                        if let liveMode = mode.liveMode { appState.deleteTranscriptHistory(for: liveMode) }
                        selectedSession = nil
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.system(size: 13))
            TextField("搜索记录…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var sessionList: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(filteredSessions) { session in
                    SessionCard(session: session)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                selectedSession = session
                            }
                        }
                        .contextMenu {
                            Button("复制全文") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(session.fullText, forType: .string)
                            }
                            Divider()
                            Button("删除", role: .destructive) {
                                appState.deleteTranscriptSession(session)
                                if selectedSession?.id == session.id {
                                    selectedSession = nil
                                }
                            }
                        }
                }

                if filteredSessions.isEmpty && !searchText.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 24))
                            .foregroundStyle(.quaternary)
                        Text("未找到 \"\(searchText)\"")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "text.bubble")
                .font(.system(size: 40))
                .foregroundStyle(.quaternary)
            Text("暂无记录")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("结束会话后，可在这里查看、复制或分享记录。")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }




    private func viewModeName(_ mode: TranscriptViewMode, chat: Bool) -> String {
        switch mode {
        case .both: "全部"
        case .original: chat ? "我的提问" : "原文"
        case .translated: chat ? "Gemini" : "译文"
        }
    }

    private func detailContent(_ session: TranscriptSession) -> some View {
        VStack(spacing: 0) {
            // Session metadata
            VStack(spacing: 8) {
                HStack {
                    Label(session.displayTitle, systemImage: "calendar")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Label(session.formattedDuration, systemImage: "clock")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Label(session.targetLanguage, systemImage: "globe")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Label(session.audioSource, systemImage: "waveform")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(session.lines.count) 条 · \(session.wordCount) 词")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                
                Divider()
                    .padding(.vertical, 4)
                
                HStack(spacing: 12) {
                    Picker("", selection: $viewMode) {
                        ForEach(TranscriptViewMode.allCases) { mode in
                            Text(viewModeName(mode, chat: session.effectiveMode == .conversation)).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 220)

                    Spacer()

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(session.textForMode(viewMode), forType: .string)
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)

                    ShareLink(item: session.textForMode(viewMode)) {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))

            Divider()

            // Transcript lines
            if session.lines.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 28))
                        .foregroundStyle(.quaternary)
                    Text("暂无内容")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if session.endedAt == nil {
                        Text("会话进行中")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(session.lines) { line in
                            TranscriptLineRow(line: line, mode: viewMode)
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
            }
        }
    }
}

// MARK: - Session Card

struct SessionCard: View {
    let session: TranscriptSession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(session.displayTitle)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(session.formattedDuration)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !session.lines.isEmpty {
                Text(session.lines.prefix(2).map(\.text).joined(separator: " "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 10) {
                Text(session.effectiveMode.shortTitle)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(session.effectiveMode == .conversation ? Color.cyan.opacity(0.2) : Color.secondary.opacity(0.18)))
                Label(session.targetLanguage, systemImage: "globe")
                Label(session.audioSource, systemImage: "waveform")
                Spacer()
                Text("\(session.lines.count) 条")

                if session.endedAt == nil {
                    Text("进行中")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.red))
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
    }
}

// MARK: - Transcript Line Row

struct TranscriptLineRow: View {
    let line: TranscriptLine
    let mode: TranscriptViewMode

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(line.timestamp, style: .time)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 60, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                switch mode {
                case .both:
                    if let originalText = line.originalText, !originalText.isEmpty {
                        Text(originalText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Text(line.text)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                case .original:
                    Text(line.originalText ?? line.text)
                        .font(.callout)
                        .foregroundStyle(.primary)
                case .translated:
                    Text(line.text)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                }
            }
        }
    }
}
