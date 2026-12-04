import SwiftUI

@main
struct WarbleApp: App {
    @StateObject private var appState: AppState
    @StateObject private var permissions: PermissionsManager
    @StateObject private var lexicon: LexiconStore
    @StateObject private var calls: CallController

    init() {
        let appState = AppState()
        let lexicon = LexiconStore()
        let permissions = PermissionsManager()
        _appState = StateObject(wrappedValue: appState)
        _lexicon = StateObject(wrappedValue: lexicon)
        _permissions = StateObject(wrappedValue: permissions)
        let calls = CallController(appState: appState, lexicon: lexicon)
        _calls = StateObject(wrappedValue: calls)

        Task { @MainActor in
            // The menu bar wave: click to start or stop a recording, right-click for a menu.
            StatusItemController.shared.install(appState: appState, calls: calls, permissions: permissions)
            // Ask Claude again for summaries Apple wrote as drafts, but never
            // while you're on a recorded call.
            calls.summaryQueue.isBusy = { [weak calls] in
                calls?.isBusyForSummaries ?? false
            }
            calls.summaryQueue.start()
            // The pages (Today, Actions, People…) and the window that shows them.
            // Not while the unit tests run inside the app.
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                DashboardServer.shared.start(appState: appState)
                DashboardWeb.shared.connect(appState: appState, calls: calls)
            }
            if appState.recognitionModel == .parakeet {
                ParakeetStatus.shared.warmUp()
            }
        }
    }

    var body: some Scene {
        // The full app window, opened from the Dock.
        Window("IBM Warble", id: WindowID.main) {
            MainWindow()
                .environmentObject(appState)
                .environmentObject(permissions)
                .environmentObject(lexicon)
                .environmentObject(calls)
                .frame(minWidth: 960, minHeight: 600)
                .warbleTheme()
                .containerBackground(WarbleColor.background, for: .window)
                .background(OpenWindowCapture())
        }
        .defaultSize(width: 1240, height: 800)
        .commands {
            CommandGroup(after: .pasteboard) {
                Button("Paste into Inbox") { DashboardWeb.shared.pasteIntoInbox() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
            }
        }
    }
}

enum WindowID {
    static let main = "main"
}
