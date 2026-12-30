import AppKit
import AVFoundation
import OSLog
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var captionPanel: CaptionPanelController?
    private var dictationHUD: DictationHUDController?
    private weak var appState: AppState?
    private var observers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if let state = AppBootstrap.sharedState, let dictation = AppBootstrap.sharedDictation {
            configure(with: state, dictation: dictation)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let appState else { return true }
        if appState.settings.appMode == .dictation {
            appState.selectedSettingsTab = .dictation
            openSettings()
        } else if !appState.shouldShowCaptionWindow {
            openSettings()
        } else {
            captionPanel?.bringToFront()
        }
        return true
    }

    func configure(with appState: AppState, dictation: DictationController) {
        guard self.appState !== appState else { return }
        self.appState = appState
        captionPanel = CaptionPanelController(appState: appState, dictation: dictation)
        dictationHUD = DictationHUDController(controller: dictation, appState: appState)
        dictation.startMonitoring()

        observers.append(
            NotificationCenter.default.addObserver(
                forName: .openSettingsWindow,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.openSettings()
                }
            }
        )

        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isRunningTests {
            let mode = appState.settings.appMode.rawValue
            let microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            let globalKeys = dictation.accessibilityTrusted
            Logger(subsystem: "com.dotsdev.LiveBuddy", category: "Startup")
                .notice("mode=\(mode, privacy: .public) micAuthorized=\(microphone, privacy: .public) globalKeyAccess=\(globalKeys, privacy: .public)")
            if appState.isProviderConfigured && appState.settings.shouldAutoStart {
                Task { await appState.start() }
            } else {
                if !appState.isProviderConfigured && appState.settings.appMode != .dictation {
                    appState.selectedSettingsTab = .provider
                }
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        if let open = AppBootstrap.openSettingsWindow {
            open()
            return
        }
        if let window = NSApp.windows.first(where: { $0.title == "DictaTrio" }) {
            window.makeKeyAndOrderFront(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppBootstrap.sharedDictation?.cancelDictation()
        appState?.flushPendingPersistence()
        Task { await appState?.stop() }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }
}
