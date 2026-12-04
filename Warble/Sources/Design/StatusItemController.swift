import AppKit
import Combine
import SwiftUI

/// The menu bar wave. Click it to start recording (the call in a watched app,
/// or a meeting in the room), click again to stop and save. Calls in watched
/// apps are picked up by themselves. Right-click (or Control-click) for a
/// small menu, with Paste into Inbox.
@MainActor
final class StatusItemController: NSObject {
    static let shared = StatusItemController()

    /// Set by the main window so the menu can reopen it.
    var openMainWindow: (() -> Void)?

    private var statusItem: NSStatusItem?
    private var appState: AppState?
    private var calls: CallController?
    private var permissions: PermissionsManager?
    private var cancellables: Set<AnyCancellable> = []
    private var animationTimer: Timer?
    private var note: NSPopover?

    func install(appState: AppState, calls: CallController, permissions: PermissionsManager) {
        guard statusItem == nil else { return }
        self.appState = appState
        self.calls = calls
        self.permissions = permissions

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(buttonClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item

        // @Published fires before the value changes, so read the new state on the next run loop turn.
        calls.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.stateChanged() }
            .store(in: &cancellables)

        stateChanged()
    }

    // MARK: - Drawing

    private var isRecording: Bool { calls?.isRecording == true }

    private func stateChanged() {
        if isRecording {
            if animationTimer == nil {
                let timer = Timer(timeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.redraw() }
                }
                RunLoop.main.add(timer, forMode: .common)
                animationTimer = timer
            }
        } else {
            animationTimer?.invalidate()
            animationTimer = nil
        }
        redraw()
    }

    private func redraw() {
        guard let button = statusItem?.button else { return }
        let time = Date().timeIntervalSinceReferenceDate
        // While recording the wave moves gently on its own.
        let level = 0.35 + 0.15 * sin(time * 2)
        button.image = MenuBarIcon.image(time: time, listening: isRecording, enabled: true, level: level)
        button.toolTip = isRecording
            ? "Recording. Click to stop and save."
            : "Calls in your watched apps are recorded by themselves. Click to record something else, like a meeting in the room. Right-click for more."
        button.setAccessibilityLabel(isRecording ? "IBM Warble, recording" : "IBM Warble")
    }

    // MARK: - Clicks

    @objc private func buttonClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            calls?.toggleTranscribing()
        }
    }

    private func showMenu() {
        guard let statusItem, let calls else { return }
        permissions?.refresh()
        let menu = NSMenu()

        let hint = NSMenuItem(title: "Calls in your watched apps are recorded by themselves", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)

        if calls.isRecording {
            let stop = NSMenuItem(title: "Stop and save this recording", action: #selector(stopCall), keyEquivalent: "")
            stop.image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: nil)
            stop.target = self
            menu.addItem(stop)
            let next = NSMenuItem(title: "New call started: save the last one, keep recording", action: #selector(nextCall), keyEquivalent: "")
            next.image = NSImage(systemSymbolName: "forward.end", accessibilityDescription: nil)
            next.target = self
            menu.addItem(next)
            let discard = NSMenuItem(title: "Discard this recording (keep nothing)", action: #selector(discardCall), keyEquivalent: "")
            discard.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            discard.target = self
            menu.addItem(discard)
        } else {
            let title = calls.canTranscribeActiveCall ? "Transcribe this call" : "Start recording"
            let start = NSMenuItem(title: title, action: #selector(startCall), keyEquivalent: "")
            start.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
            start.target = self
            menu.addItem(start)
        }

        menu.addItem(.separator())
        let paste = NSMenuItem(title: "Paste into Inbox", action: #selector(pasteIntoInbox), keyEquivalent: "")
        paste.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil)
        paste.toolTip = "Saves what you copied (files, a link or some text) to the Inbox in your notes."
        paste.target = self
        menu.addItem(paste)
        let inbox = NSMenuItem(title: "Show my Inbox", action: #selector(showInbox), keyEquivalent: "")
        inbox.image = NSImage(systemSymbolName: "tray", accessibilityDescription: nil)
        inbox.target = self
        menu.addItem(inbox)

        if let error = calls.lastError {
            menu.addItem(.separator())
            let item = NSMenuItem(title: Self.shorten(error), action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Problem")
            item.isEnabled = false
            item.toolTip = error
            menu.addItem(item)
        }

        if permissions?.allRequiredGranted == false {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Approve permissions\u{2026}", action: #selector(openWindow), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)
            item.target = self
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open IBM Warble\u{2026}", action: #selector(openWindow), keyEquivalent: ",")
        open.target = self
        menu.addItem(open)
        let quit = NSMenuItem(title: "Quit IBM Warble", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        // Attach the menu just for this click, so a normal click stays a toggle.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func stopCall() {
        calls?.stopRecording()
    }

    @objc private func nextCall() {
        calls?.startNextCall()
    }

    @objc private func discardCall() {
        let alert = NSAlert()
        alert.messageText = "Discard this recording?"
        alert.informativeText = "Nothing of this call will be kept: no transcript, no note, no audio."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Keep recording")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        calls?.discardRecording()
    }

    @objc private func startCall() {
        calls?.toggleTranscribing()
    }

    private var inboxFolder: URL? {
        appState.map { SecondBrain.inbox(vault: SecondBrain.vault(masterFolder: $0.masterFolderPath)) }
    }

    @objc private func pasteIntoInbox() {
        guard let inboxFolder else { return }
        do {
            show(note: try Inbox.paste(to: inboxFolder))
        } catch {
            show(note: error.localizedDescription)
        }
    }

    @objc private func showInbox() {
        if let inboxFolder { Inbox.show(inboxFolder) }
    }

    /// A short note under the menu bar wave that goes away by itself.
    private func show(note text: String) {
        guard let button = statusItem?.button else { return }
        note?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView:
            Text(text)
                .font(.plexCallout)
                .frame(maxWidth: 300, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
        )
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        note = popover
        Task { [weak popover] in
            try? await Task.sleep(for: .seconds(3))
            popover?.close()
        }
    }

    @objc private func openWindow() {
        NSApp.activate()
        if let openMainWindow {
            openMainWindow()
        } else {
            NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        }
    }

    private static func shorten(_ text: String) -> String {
        text.count > 60 ? String(text.prefix(57)) + "\u{2026}" : text
    }
}

/// Lets the menu bar menu reopen the main window after it has been closed.
struct OpenWindowCapture: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                StatusItemController.shared.openMainWindow = { openWindow(id: WindowID.main) }
            }
    }
}
