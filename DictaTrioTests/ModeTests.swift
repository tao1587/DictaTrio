import AppKit
import ApplicationServices
import SwiftUI
import Testing
@testable import DictaTrio

@MainActor
struct ModeTests {
    @Test func firstLaunchAndLegacyModeSelection() throws {
        func decode(_ json: String) throws -> AppSettings {
            try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        }
        let fresh = try decode("{}")
        #expect(fresh.appMode == .dictation && fresh.monitorsDictation)
        #expect(fresh.dictationAutoPaste && fresh.dictationRestoreClipboard)
        #expect(!fresh.shouldAutoStart && !fresh.dictationAcrossModes)
        let upgraded = try decode(#"{"sessionMode":"translate","dictationEnabled":true}"#)
        #expect(upgraded.appMode == .dictation)
        #expect(upgraded.dictationAcrossModes && upgraded.dictationAutoPaste)
        let translation = try decode(#"{"sessionMode":"translate","dictationEnabled":false}"#)
        #expect(translation.appMode == .translate && !translation.monitorsDictation)
        let chat = try decode(#"{"sessionMode":"conversation","dictationEnabled":true,"backgroundOpacity":0}"#)
        #expect(chat.appMode == .conversation && chat.monitorsDictation)
        #expect(chat.backgroundOpacity == 0 && chat.liveChatBackgroundOpacity == 0.72)
    }

    @Test func selectedModeAndIndependentPreferencesRoundTrip() throws {
        var settings = AppSettings()
        settings.autoStartTranslation = true
        settings.dictationAutoPaste = false
        settings.backgroundOpacity = 0.2
        settings.liveChatBackgroundOpacity = 0.9
        for mode in [AppMode.translate, .conversation, .dictation] {
            settings.appMode = mode
            let data = try JSONEncoder().encode(settings)
            let restored = try JSONDecoder().decode(AppSettings.self, from: data)
            #expect(restored.appMode == mode)
            #expect(restored.shouldAutoStart == (mode == .translate))
            #expect(restored.monitorsDictation == (mode == .dictation))
            #expect(!restored.dictationAutoPaste)
            #expect(restored.liveChatBackgroundOpacity == 0.9 && restored.backgroundOpacity == 0.2)
        }
        settings.appMode = .translate
        settings.dictationAcrossModes = true
        #expect(settings.monitorsDictation)
        settings.dictationEnabled = false
        #expect(!settings.monitorsDictation)
    }

    @Test func selectingModeOpensOnlyItsOwnHomeWithoutStartingCapture() async {
        let state = AppState()
        state.updateSetting(\.autoStartConversation, to: true)
        for (mode, tab) in [(AppMode.translate, SettingsTab.caption), (.conversation, .liveChat), (.dictation, .dictation)] {
            state.selectedSettingsTab = .logs
            state.selectMode(mode)
            #expect(state.settings.appMode == mode)
            #expect(state.selectedSettingsTab == tab)
            #expect(!state.isSessionActive && !state.shouldShowCaptionWindow)
        }
        await state.start()
        #expect(state.selectedSettingsTab == .dictation)
        #expect(!state.isSessionActive && state.transcriptSessions.isEmpty)
    }

    @Test func practiceRequiresProviderAndStaysInsideItsPage() async {
        let state = AppState()
        let controller = DictationController(appState: state)
        controller.beginPractice()
        #expect(state.selectedSettingsTab == .provider && controller.phase == .idle)
        state.updateSetting(\.apiKey, to: UUID().uuidString)
        state.updateSetting(\.dictationPlaySoundEffects, to: false)
        state.selectedSettingsTab = .dictation
        controller.beginPractice(edit: true)
        #expect(!controller.isPracticing)
        controller.beginPractice()
        #expect(controller.phase == .recording && controller.isPracticing && controller.isHandsFreeLocked)
        #expect(controller.context?.pid == nil && !controller.isVoiceEdit)
        controller.stopAndInject()
        #expect(controller.phase == .finalizing)
        controller.leavePractice()
        controller.practiceText = "原文"
        controller.beginPractice(edit: true)
        #expect(controller.isVoiceEdit && controller.context?.sourceText == "原文")
        controller.cancelDictation()
        #expect(controller.practiceText == "原文")
        controller.clearPractice()
        state.selectMode(.conversation)
        controller.beginPractice()
        await Task.yield()
        #expect(controller.phase == .idle && controller.context == nil)
        #expect(!controller.isPracticing && controller.practiceText.isEmpty && controller.history.isEmpty)
    }

    @Test func automaticInputRequiresSameAccessibleFieldAndCaret() {
        var target = FocusedContext(pid: 123, appName: "Editor", category: .general,
                                    windowTitle: "A", selectionRange: NSRange(location: 3, length: 0))
        #expect(!target.canInsert(into: target))
        target.focusedElement = AXUIElementCreateApplication(123)
        target.acceptsInput = true
        #expect(target.canInsert(into: target))
        var changed = target
        changed.focusedElement = AXUIElementCreateSystemWide()
        #expect(!target.canInsert(into: changed))
        changed = target
        changed.selectionRange?.location = 4
        #expect(!target.canInsert(into: changed))
        changed = target
        changed.windowTitle = "B"
        #expect(!target.canInsert(into: changed))
        changed = target
        changed.secure = true
        #expect(!target.canInsert(into: changed))
        changed = FocusedContext(pid: 321, appName: target.appName, category: .general,
                                 windowTitle: target.windowTitle, selectionRange: target.selectionRange,
                                 focusedElement: target.focusedElement, acceptsInput: true)
        #expect(!target.canInsert(into: changed))
        changed = target
        changed.accessibilityDenied = true
        #expect(!target.canInsert(into: changed))
    }

    @Test func pasteTestRejectsExistingTextSelectionsAndSecureFields() {
        var field = FocusedContext(pid: 123, appName: "Editor", category: .general,
                                   selectionRange: NSRange(location: 0, length: 0),
                                   focusedElement: AXUIElementCreateApplication(123), acceptsInput: true)
        #expect(!field.isEmptyInput)
        field.characterCount = 0
        #expect(field.isEmptyInput)
        field.characterCount = 1
        #expect(!field.isEmptyInput)
        field.characterCount = 0
        field.selectionRange?.length = 1
        #expect(!field.isEmptyInput)
        field.selectionRange?.length = 0
        field.secure = true
        #expect(!field.isEmptyInput)
    }

    @Test func perAppPermissionFeedbackDistinguishesFocusAndUnsupportedFields() {
        let field = FocusedContext(pid: 123, appName: "Editor", category: .general,
                                   selectionRange: NSRange(location: 0, length: 0),
                                   focusedElement: AXUIElementCreateApplication(123), acceptsInput: true)
        #expect(field.checkInput(against: field) == .ready)
        var now = field
        now.accessibilityDenied = true
        #expect(field.checkInput(against: now) == .permissionDenied)
        #expect(now.checkInput(against: field) == .permissionDenied)
        #expect(InputCheck.permissionDenied.copyHint(appName: field.appName).contains("Editor"))
        now = field
        now.selectionRange?.location = 1
        #expect(field.checkInput(against: now) == .focusChanged)
        now = field
        now.acceptsInput = false
        #expect(now.checkInput(against: now) == .noField)
        now = field
        now.secure = true
        #expect(field.checkInput(against: now) == .protectedField)
        for reason in [InputCheck.focusChanged, .protectedField, .noField, .ready] {
            let message = reason.copyHint(appName: field.appName)
            #expect(!message.contains("授权") && message.contains("⌘V"))
        }
    }

    @Test func pasteIntoAppKitFieldAndRestoreClipboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let field = NSTextView(frame: .init(x: 0, y: 0, width: 300, height: 60))
        field.isRichText = false
        field.string = "今天。"
        field.setSelectedRange(NSRange(location: 2, length: 0))
        board.setString("previous", forType: .string)
        let inserted = TextInjector.deliver("开会", on: board, restoreClipboard: true, canPaste: true) {
            field.readSelection(from: board, type: .string)
        }
        #expect(inserted == .pasted && field.string == "今天开会。")
        try await Task.sleep(for: .milliseconds(350))
        #expect(board.string(forType: .string) == "previous")
        field.setSelectedRange(NSRange(location: 2, length: 2))
        let replaced = TextInjector.deliver("休息", on: board, restoreClipboard: true, canPaste: true) {
            field.readSelection(from: board, type: .string)
        }
        #expect(replaced == .pasted && field.string == "今天休息。")
        board.clearContents()
        board.setString("new copy", forType: .string)
        try await Task.sleep(for: .milliseconds(350))
        #expect(board.string(forType: .string) == "new copy")
    }

    @Test func failedOrDisabledPasteKeepsTextForManualPaste() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var requests = 0
        for allowed in [false, true] {
            let result = TextInjector.deliver("保留", on: board, restoreClipboard: true, canPaste: allowed) {
                requests += 1
                return false
            }
            #expect(result == .copiedOnly && board.string(forType: .string) == "保留")
        }
        #expect(requests == 1)
    }

    @Test func menuDictationWorksWithoutGlobalShortcutsOrExternalTarget() async {
        let state = AppState()
        state.updateSetting(\.apiKey, to: UUID().uuidString)
        state.updateSetting(\.dictationPlaySoundEffects, to: false)
        state.updateSetting(\.dictationEnabled, to: false)
        let controller = DictationController(appState: state)
        controller.dictateToClipboard()
        #expect(controller.destination == .clipboard && controller.isHandsFreeLocked)
        #expect(!controller.isVoiceEdit && controller.context?.pid == nil)
        controller.cancelDictation()
        await Task.yield()
        #expect(controller.history.isEmpty && controller.phase == .idle)
    }

    @Test func singleModeMenusFitCompactWindow() {
        let state = AppState()
        state.updateSetting(\.apiKey, to: UUID().uuidString)
        let controller = DictationController(appState: state)
        for mode in AppMode.allCases {
            state.selectMode(mode)
            let view = NSHostingView(rootView: MenuBarView().environmentObject(state).environmentObject(controller))
            let size = view.fittingSize
            #expect(size.width == 336 && size.height > 150 && size.height < 500)
        }
    }

    @Test func sharedMicRoutesCompleteAndPartialPacketsExclusively() async {
        let (live, liveSink) = AsyncStream<Data>.makeStream()
        let (voice, voiceSink) = AsyncStream<Data>.makeStream()
        let chunker = PCM16Chunker { liveSink.yield($0) }
        let speech = Data(repeating: 1, count: 3_200)
        let tail = Data(repeating: 2, count: 414)
        let meeting = Data(repeating: 3, count: 3_200)
        chunker.append(meeting + Data([4, 5]))
        chunker.routeDictation { voiceSink.yield($0) }
        chunker.append(speech + tail)
        chunker.routeDictation(to: nil, flush: true)
        chunker.routeDictation { voiceSink.yield($0) }
        chunker.append(tail)
        chunker.routeDictation(to: nil, flush: false)
        chunker.append(meeting)
        liveSink.finish()
        voiceSink.finish()
        var livePackets: [Data] = [], voicePackets: [Data] = []
        for await packet in live { livePackets.append(packet) }
        for await packet in voice { voicePackets.append(packet) }
        #expect(livePackets == [meeting, meeting])
        #expect(voicePackets == [speech, tail])
    }

    @Test func chatButtonsDoNotSendOrOverwriteDraftOnCancel() async {
        let state = AppState()
        state.updateSetting(\.apiKey, to: UUID().uuidString)
        state.updateSetting(\.dictationPlaySoundEffects, to: false)
        state.selectMode(.conversation)
        state.chatInputText = "保留草稿"
        state.isMicMutedInChat = true
        let controller = DictationController(appState: state)
        #expect(!state.settings.monitorsDictation)
        controller.beginChatDraft()
        #expect(controller.isDraftingChat && !controller.isVoiceEdit)
        state.sendChatText()
        #expect(state.chatInputText == "保留草稿" && state.chatMessages.isEmpty)
        controller.cancelDictation()
        controller.beginChatDraft(edit: true)
        #expect(controller.context?.sourceText == state.chatInputText && controller.isVoiceEdit)
        controller.stopAndInject()
        state.selectMode(.translate)
        await Task.yield()
        #expect(controller.phase == .idle && !controller.isDraftingChat)
        #expect(state.chatInputText == "保留草稿" && state.isMicMutedInChat)
        #expect(state.chatMessages.isEmpty && controller.history.isEmpty)
    }

    @Test func subtitleRewriteUsesLatestStableLineAndNoExternalField() async {
        let line = SubtitleRenderItem(id: "1", original: "Hello", translated: "你好", isDraft: false)
        let partial = SubtitleRenderItem(id: "2", original: "Next", translated: "", isDraft: true)
        #expect(AppState.latestSubtitle(in: []) == nil)
        #expect(AppState.latestSubtitle(in: [partial]) == partial)
        #expect(AppState.latestSubtitle(in: [line, partial]) == line)
        let state = AppState()
        state.updateSetting(\.apiKey, to: UUID().uuidString)
        state.updateSetting(\.dictationPlaySoundEffects, to: false)
        state.selectMode(.translate)
        let controller = DictationController(appState: state)
        controller.rewriteForClipboard(line.translated)
        #expect(controller.destination == .clipboard && controller.isVoiceEdit)
        #expect(controller.context?.pid == nil && controller.context?.sourceText == "你好")
        controller.cancelDictation()
        await Task.yield()
        #expect(controller.phase == .idle && controller.history.isEmpty)
    }
}
