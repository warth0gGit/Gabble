import SwiftUI

@main
struct WarbleApp: App {
    @StateObject private var appState: AppState
    @StateObject private var permissions: PermissionsManager
    @StateObject private var lexicon: LexiconStore
    @StateObject private var dictation: DictationController
    @StateObject private var calls: CallController

    init() {
        let appState = AppState()
        let lexicon = LexiconStore()
        let permissions = PermissionsManager()
        let dictation = DictationController(appState: appState, lexicon: lexicon)
        _appState = StateObject(wrappedValue: appState)
        _lexicon = StateObject(wrappedValue: lexicon)
        _permissions = StateObject(wrappedValue: permissions)
        _dictation = StateObject(wrappedValue: dictation)
        let calls = CallController(appState: appState, lexicon: lexicon)
        _calls = StateObject(wrappedValue: calls)

        // The menu bar icon: click to turn dictation on or off, right-click for a menu.
        Task { @MainActor in
            StatusItemController.shared.install(appState: appState, dictation: dictation, calls: calls,
                                                permissions: permissions)
            // Ask Claude again for summaries Apple wrote as drafts, but never
            // while you're on a recorded call or dictating.
            calls.summaryQueue.isBusy = { [weak calls, weak dictation] in
                (calls?.isBusyForSummaries ?? false) || (dictation?.isActive ?? false)
            }
            calls.summaryQueue.start()
        }
    }

    var body: some Scene {
        // The full app window, opened from the Dock.
        Window("IBM Warble", id: WindowID.main) {
            MainWindow()
                .environmentObject(appState)
                .environmentObject(permissions)
                .environmentObject(lexicon)
                .environmentObject(dictation)
                .environmentObject(calls)
                .frame(minWidth: 900, minHeight: 560)
                .warbleTheme()
                .containerBackground(WarbleColor.background, for: .window)
                .background(OpenWindowCapture())
        }
        .defaultSize(width: 1080, height: 700)
    }
}

enum WindowID {
    static let main = "main"
}
