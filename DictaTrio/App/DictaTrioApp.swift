import SwiftUI

@main
struct DictaTrioApp: App {
    @StateObject private var appState: AppState
    @StateObject private var dictationController: DictationController
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        let state = AppState()
        let dictation = DictationController(appState: state)
        _appState = StateObject(wrappedValue: state)
        _dictationController = StateObject(wrappedValue: dictation)
        AppBootstrap.sharedState = state
        AppBootstrap.sharedDictation = dictation
    }

    var body: some Scene {
        Window("DictaTrio", id: "settings") {
            SettingsWindowContainer()
                .environmentObject(appState)
                .environmentObject(dictationController)
                .frame(minWidth: 680, minHeight: 520)
        }
        .defaultSize(width: 800, height: 600)
        .commands {
            CommandMenu("模式") {
                ModeChoices(state: appState).disabled(dictationController.phase.isActive)
            }
        }

        MenuBarExtra(
            "DictaTrio",
            systemImage: menuSymbol
        ) {
            MenuBarView()
                .environmentObject(appState)
                .environmentObject(dictationController)
        }
        .menuBarExtraStyle(.window)
    }

    private var menuSymbol: String {
        if dictationController.phase.isActive { return "mic.circle.fill" }
        switch appState.settings.appMode {
        case .dictation: return appState.settings.dictationEnabled ? "mic" : "mic.slash"
        case .translate: return appState.isSessionActive ? "captions.bubble.fill" : "captions.bubble"
        case .conversation: return appState.isSessionActive ? "waveform.circle.fill" : "waveform"
        }
    }
}

private struct SettingsWindowContainer: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        SettingsView()
            .onAppear {
                AppBootstrap.openSettingsWindow = {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "settings")
                }
            }
    }
}

@MainActor
enum AppBootstrap {
    static var sharedState: AppState?
    static var sharedDictation: DictationController?
    static var openSettingsWindow: (() -> Void)?
}

extension Notification.Name {
    static let openSettingsWindow = Notification.Name("DictaTrioOpenSettingsWindow")
    static let closeSettingsWindow = Notification.Name("DictaTrioCloseSettingsWindow")
    static let resetCaptionWindowLayout = Notification.Name("DictaTrioResetCaptionWindowLayout")
}
