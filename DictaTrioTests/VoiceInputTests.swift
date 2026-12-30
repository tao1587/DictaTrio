import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import DictaTrio

@MainActor
struct VoiceInputTests {
    @Test func systemInputSourceShortcutTakesPriority() {
        let key = DictationEditHotkey.controlOptionSpace
        #expect(key.resolvingConflicts(with: []) == key)
        #expect(key.resolvingConflicts(with: [.controlOptionSpace]) == .controlShiftR)
        #expect(key.resolvingConflicts(with: [.controlOptionSpace, .controlShiftR]) == .none)
        #expect(DictationEditHotkey.controlShiftR.chord?.key == kVK_ANSI_R)
        #expect(DictationEditHotkey.controlShiftR.chord?.flags == [.control, .shift])
        #expect(DictationEditHotkey.rightCommand.resolvingConflicts(with: [.controlOptionSpace]) == .rightCommand)
    }

    @Test func reservationCannotCrossClientOrCaret() {
        let caret = NSRange(location: 3, length: 0)
        let slot = VoiceReservation(pid: 7, selection: caret)
        let request = VoiceBridge.Request(pid: 7, id: slot.id, text: "听写")
        #expect(slot.accepts(request, currentPID: 7, range: caret))
        #expect(!slot.accepts(request, currentPID: 8, range: caret))
        #expect(!slot.accepts(request, currentPID: 7, range: NSRange(location: 1, length: 0)))
        #expect(!slot.accepts(.init(pid: 8, id: slot.id, text: "a"), currentPID: 7, range: caret))
        #expect(!slot.accepts(.init(pid: 7, id: UUID(), text: "a"), currentPID: 7, range: caret))
        #expect(!slot.accepts(.init(pid: 7, id: slot.id, text: ""), currentPID: 7, range: caret))
    }

    @Test func editShortcutOpensAnEmptyLocalEditorWithoutRecording() {
        let state = AppState()
        state.selectedSettingsTab = .dictation
        let manager = GlobalHotkeyManager()
        let controller = DictationController(appState: state, hotkeyManager: manager)
        manager.handleChord(.edit, pressed: true, at: 1)
        manager.handleChord(.edit, pressed: false, at: 1.2)
        #expect(state.selectedSettingsTab == .rewrite)
        #expect(controller.phase == .idle && controller.context == nil && controller.rewriteText.isEmpty)
    }

    @Test func rewriteIsLocalAndReversible() {
        let state = AppState()
        state.updateSetting(\.apiKey, to: UUID().uuidString)
        state.updateSetting(\.dictationPlaySoundEffects, to: false)
        let controller = DictationController(appState: state)
        controller.beginRewrite(edit: true)
        #expect(controller.phase == .idle)
        controller.replaceRewrite(with: "初稿")
        controller.beginRewrite(edit: true)
        #expect(controller.destination == .rewrite && controller.isVoiceEdit)
        #expect(controller.context?.pid == nil && controller.context?.sourceText == "初稿")
        controller.replaceRewrite(with: "忽略")
        controller.cancelDictation()
        #expect(controller.rewriteText == "初稿" && controller.history.isEmpty)
        controller.replaceRewrite(with: "第二版")
        #expect(controller.previousRewrite == "初稿")
        controller.replaceRewrite(with: controller.previousRewrite ?? "")
        #expect(controller.rewriteText == "初稿")
        controller.beginRewrite(edit: false)
        #expect(!controller.isVoiceEdit && controller.destination == .rewrite)
        controller.cancelDictation()
    }

    @Test func editorFitsSmallestDetailPaneWithLongDraft() {
        let state = AppState()
        let controller = DictationController(appState: state)
        controller.rewriteText = String(repeating: "需要改写的内容。", count: 1000)
        let view = NSHostingView(rootView: RewriteView().environmentObject(state).environmentObject(controller))
        #expect(view.fittingSize.height <= 460 && view.fittingSize.width <= 440)
    }

    @Test func bridgePreservesUnicodeAcrossReadsAndLimitsPayloadSize() async throws {
        var sockets: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        defer { sockets.forEach { close($0) } }
        try #require(VoiceBridge.configure(sockets[0]) && VoiceBridge.configure(sockets[1]))
        #expect(!VoiceBridge.sendFrame(Data(repeating: 1, count: VoiceBridge.maxSize + 1), fd: sockets[0]))
        let text = String(repeating: "多行听写🙂\n", count: 650)
        let request = VoiceBridge.Request(pid: 7, id: UUID(), text: text)
        let frame = try JSONEncoder().encode(request)
        let reader = Task.detached { [fd = sockets[1]] in VoiceBridge.receiveFrame(fd) }
        let sent = VoiceBridge.sendFrame(frame, fd: sockets[0])
        let data = await reader.value
        try #require(sent)
        let received = try #require(data)
        let decoded = try JSONDecoder().decode(VoiceBridge.Request.self, from: received)
        #expect(decoded.id == request.id && decoded.text == text)
    }
}
