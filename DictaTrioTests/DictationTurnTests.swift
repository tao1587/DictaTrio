import AppKit
import SwiftUI
import Testing
@testable import DictaTrio

@MainActor
struct DictationTurnTests {
    private func makeClient(source: String? = "red") -> GeminiTranscribeClient {
        GeminiTranscribeClient(config: .init(apiKey: "", modelID: "test", mode: .smart, sourceText: source))
    }

    @Test func completionAndFinalMayArriveInEitherOrder() {
        for flag in ["generationComplete", "turnComplete"] {
            for completionFirst in [true, false] {
                let client = makeClient()
                defer { client.close() }
                let completion = ["serverContent": [flag: true]]
                let result = ["serverContent": ["inputTranscription": ["text": "blue"]]]
                if completionFirst { client.handle(completion) } else { client.handle(result) }
                #expect(!client.hasCompletedTranscript)
                if completionFirst { client.handle(result) } else { client.handle(completion) }
                #expect(client.hasCompletedTranscript)
                #expect(DictationOutput(client: client, completed: true, final: "blue", interim: "change red to blue")
                        == .text("blue", remainder: ""))
            }
        }
    }

    @Test func spokenDeleteCanOmitTheEmptyProtobufString() {
        let client = makeClient()
        defer { client.close() }
        var final: String?
        client.onFinalTranscript = { final = $0 }
        client.handle(["serverContent": ["interimInputTranscription": ["text": "全部删掉"]]])
        client.handle(["serverContent": ["inputTranscription": [String: String]()]])
        #expect(final == "")
        #expect(!client.hasCompletedTranscript)
        #expect(DictationOutput(client: client, completed: false, final: "", interim: "全部删掉") == .incompleteEdit)
        client.handle(["serverContent": ["generationComplete": true]])
        #expect(client.hasCompletedTranscript)
        #expect(DictationOutput(client: client, completed: true, final: "", interim: "全部删掉") == .deleteSelection)
    }

    @Test func silenceAndMetadataCannotTriggerEdits() {
        for input: [String: Any] in [[:], ["finished": true], ["text": NSNull()]] {
            let client = makeClient()
            defer { client.close() }
            client.handle(["serverContent": ["inputTranscription": input]])
            client.handle(["serverContent": ["generationComplete": true]])
            #expect(!client.hasCompletedTranscript)
            #expect(DictationOutput(client: client, completed: true, final: "", interim: "") == .incompleteEdit)
        }
        let client = makeClient()
        defer { client.close() }
        client.handle(["serverContent": ["inputTranscription": ["text": "red"]]])
        client.handle(["serverContent": ["generationComplete": true]])
        #expect(DictationOutput(client: client, completed: true, final: "red", interim: "") == .noSpeech)
    }

    @Test func plainTimeoutUsesDraftButEditTimeoutNeverPastesCommands() {
        let plain = makeClient(source: nil)
        let edit = makeClient()
        defer { plain.close(); edit.close() }
        #expect(DictationOutput(client: plain, completed: false, final: "", interim: "hello") == .text("hello", remainder: ""))
        #expect(DictationOutput(client: edit, completed: false, final: "", interim: "hello") == .incompleteEdit)
        plain.handle(["serverContent": ["inputTranscription": ["text": ""]]])
        plain.handle(["serverContent": ["turnComplete": true]])
        #expect(DictationOutput(client: plain, completed: true, final: "", interim: "hello") == .noSpeech)
    }

    @Test func editKeepsOriginalSuffixAcrossMultibyteLimit() throws {
        let beginning = String(repeating: "a", count: 65_535)
        let suffix = "🙂尾段\n  "
        let client = makeClient(source: beginning + suffix)
        defer { client.close() }
        let source = try #require(client.config.editSource)
        #expect(source.sent == beginning)
        #expect(source.remainder == suffix)
        client.handle(["serverContent": ["inputTranscription": ["text": "  result"]]])
        client.handle(["serverContent": ["turnComplete": true]])
        #expect(DictationOutput(client: client, completed: true, final: "  result", interim: "")
                == .text("  result", remainder: suffix))
    }

    @Test func sameTextInAnotherRangeIsNotTheOriginalSelection() {
        let original = FocusedContext(pid: 123, appName: "Notes", category: .emailDoc, windowTitle: "Note",
                                      selectionRange: NSRange(location: 1, length: 4))
        var other = original
        #expect(original.hasSameFocus(as: other))
        other.selectionRange = NSRange(location: 8, length: 4)
        #expect(!original.hasSameFocus(as: other))
        other = original
        other.windowTitle = "Another Note"
        #expect(!original.hasSameFocus(as: other))
        other = original
        other.accessibilityDenied = true
        #expect(!original.hasSameFocus(as: other))
    }

    @Test func pasteRestoresEveryItemAndTypeOnPrivatePasteboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let dataType = NSPasteboard.PasteboardType("com.example.content")
        let first = NSPasteboardItem()
        let second = NSPasteboardItem()
        let bytes = Data([0, 1, 255])
        first.setData(bytes, forType: dataType)
        first.setString("one", forType: .string)
        second.setString("two", forType: .string)
        try #require(board.writeObjects([first, second]))
        let result = TextInjector.deliver("selection", on: board, restoreClipboard: true, canPaste: true) {
            board.string(forType: .string) == "selection"
        }
        #expect(result == .pasted)
        try await Task.sleep(for: .milliseconds(350))
        let items = try #require(board.pasteboardItems)
        #expect(items.compactMap { $0.string(forType: .string) } == ["one", "two"])
        #expect(items.first?.data(forType: dataType) == bytes)
    }

    @Test func copyOnlyPreservesIndentationAndNewlines() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let code = "    let result = true\n"
        #expect(TextInjector.inject(code, allowPaste: false, pasteboard: board) == .copiedOnly)
        #expect(board.string(forType: .string) == code)
        #expect(TextInjector.inject(" ", allowPaste: false, pasteboard: board) == .empty)
        #expect(board.string(forType: .string) == code)
    }

    @Test func shortSpacedPhrasesSkipPolish() {
        #expect(!DictationPostProcessor.shouldProcess(" A B\nC D ", polishMode: .smartByApp,
                                                      outputLanguage: "", isVoiceEdit: false))
    }
}

@MainActor
struct DictationHotkeyTests {
    private func key(_ type: NSEvent.EventType, _ code: UInt16, flags: NSEvent.ModifierFlags = [],
                     at time: TimeInterval) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: time,
                                     windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                     isARepeat: false, keyCode: code))
    }

    @Test func escapeOnlyConsumesActiveDictation() throws {
        let manager = GlobalHotkeyManager()
        var cancelled = 0
        manager.onCancel = { cancelled += 1 }
        let escape = try key(.keyDown, 53, at: 1)
        #expect(!manager.handle(escape))
        manager.isDictationActive = true
        #expect(manager.handle(escape))
        #expect(cancelled == 1)
    }

    @Test func cancelBeforeStartupAndAfterConfirmationInvalidatesBothTurns() async throws {
        let state = AppState()
        state.updateSetting(\.apiKey, to: UUID().uuidString)
        state.updateSetting(\.dictationPlaySoundEffects, to: false)
        let manager = GlobalHotkeyManager()
        let controller = DictationController(appState: state, hotkeyManager: manager)

        // Drive the actual callbacks synchronously before microphone/network tasks can start.
        manager.handle(try key(.flagsChanged, 61, flags: .option, at: 1))
        manager.handle(try key(.flagsChanged, 61, at: 1.1))
        #expect(controller.phase == .recording)
        #expect(controller.isHandsFreeLocked)
        #expect(manager.handle(try key(.keyDown, 53, at: 1.2)))
        #expect(controller.phase == .idle)
        #expect(!controller.isHandsFreeLocked)

        manager.handleChord(.primary, pressed: true, at: 2)
        controller.stopAndInject()
        #expect(controller.phase == .finalizing)
        #expect(manager.handle(try key(.keyDown, 53, at: 2.4)))
        manager.handleChord(.primary, pressed: false, at: 2.5)
        await Task.yield()
        #expect(controller.phase == .idle)
        #expect(controller.context == nil)
        #expect(controller.history.isEmpty)
        #expect(!manager.isDictationActive)
    }

    @Test func rightOptionCanBecomeEditChordAndRepeatIsIgnored() throws {
        let manager = GlobalHotkeyManager()
        var presses = [GlobalHotkeyManager.Shortcut]()
        var releases = [TimeInterval]()
        var cancelled = 0
        manager.onPress = { key, _ in presses.append(key) }
        manager.onRelease = { releases.append($0) }
        manager.onCancel = { cancelled += 1 }
        manager.handle(try key(.flagsChanged, 61, flags: .option, at: 1))
        manager.handleChord(.edit, pressed: true, at: 1.1)
        manager.handleChord(.edit, pressed: true, at: 1.15)
        manager.handleChord(.edit, pressed: false, at: 1.2)
        manager.handle(try key(.flagsChanged, 61, at: 1.3))
        #expect(presses == [.primary, .edit])
        #expect(releases == [1.2])
        #expect(cancelled == 1)
    }

    @Test func handsFreeSecondPressReleasesOnlyOnce() throws {
        let manager = GlobalHotkeyManager()
        var machine = HybridGestureMachine()
        var actions = [HybridGestureMachine.Action]()
        manager.onPress = { _, time in actions.append(machine.press(at: time, style: .hybrid)) }
        manager.onRelease = { time in actions.append(machine.release(at: time)) }
        manager.handle(try key(.flagsChanged, 61, flags: .option, at: 2))
        manager.handle(try key(.flagsChanged, 61, at: 2.25))
        manager.handle(try key(.flagsChanged, 61, flags: .option, at: 5))
        manager.handle(try key(.flagsChanged, 61, at: 5.1))
        #expect(actions == [.start, .lock, .finish, .none])
    }

    @Test func settingsAndHandsFreeCapsuleLayoutInAppKit() throws {
        let state = AppState()
        state.selectedSettingsTab = .dictation
        let keys = GlobalHotkeyManager()
        let controller = DictationController(appState: state, hotkeyManager: keys)
        let settings = SettingsView().environmentObject(state).environmentObject(controller)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 780, height: 620),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: settings)
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        #expect(view.bounds.width >= 680 && view.bounds.height >= 520)
        #expect(state.selectedSettingsTab == .dictation)
        state.updateSetting(\.apiKey, to: UUID().uuidString)
        state.updateSetting(\.dictationPlaySoundEffects, to: false)
        keys.onPress?(.primary, 1)
        keys.onRelease?(1.1)
        defer { controller.cancelDictation() }
        #expect(controller.isHandsFreeLocked)
        let hud = NSHostingView(rootView: DictationHUDView(controller: controller, appState: state))
        hud.sizingOptions = []
        panel.setContentSize(.init(width: 440, height: 64))
        panel.contentView = hud
        hud.layoutSubtreeIfNeeded()
        #expect(hud.fittingSize.width <= 440)
        #expect(hud.fittingSize.height <= 64)
        #expect(!panel.isKeyWindow)
    }
}
