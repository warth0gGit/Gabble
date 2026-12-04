import AppKit
import Combine
import SwiftUI
import WebKit

/// IBM Warble's pages in the app window. One web view is shared by every
/// page (Today, Actions, People…); the sidebar picks which page it shows.
/// The pages talk to the app through window.webkit.messageHandlers.warble.
@MainActor
final class DashboardWeb: NSObject, ObservableObject {
    static let shared = DashboardWeb()

    /// A transcript the Meetings page asked to open (nil file: the whole list).
    struct TranscriptRequest: Equatable {
        var file: URL?
        var id = UUID()
    }

    /// A call to share, asked for by the Meetings page.
    struct ShareRequest: Identifiable {
        let note: URL
        var id: URL { note }
    }

    /// A Settings tab a page asked to open (Market's "Edit what I follow").
    struct SettingsRequest: Equatable {
        var tab: String
        var id = UUID()
    }

    /// The page showing, by the page's own name: today, actions, people,
    /// meetings, insights, market, ask or housekeeping.
    @Published private(set) var page = "today"
    /// Questions waiting in Housekeeping, for the badge on Settings.
    @Published private(set) var housekeeping = 0
    /// Market alerts you haven't seen yet, for the badge on Market.
    @Published private(set) var market = 0
    @Published var settingsRequest: SettingsRequest?
    @Published var transcriptRequest: TranscriptRequest?
    @Published var shareRequest: ShareRequest?

    let webView: DropWebView
    private var appState: AppState?
    private var calls: CallController?
    private var loadedPort: Int?
    private var ready = false
    private var dark = true
    private var voices: [[String: Any]] = []
    private var cancellables: Set<AnyCancellable> = []

    override init() {
        webView = DropWebView(frame: .zero, configuration: WKWebViewConfiguration())
        super.init()
        webView.configuration.userContentController.add(self, name: "warble")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.onDropHover = { [weak self] over in self?.call("warbleDropHover", over) }
        webView.onDrop = { [weak self] drop in self?.received(drop) }
    }

    /// Loads the pages once the server is up, and keeps them told about voices.
    func connect(appState: AppState, calls: CallController) {
        guard self.calls == nil else { return }
        self.appState = appState
        self.calls = calls
        DashboardServer.shared.$status
            .receive(on: RunLoop.main)
            .sink { [weak self] status in self?.serverChanged(status) }
            .store(in: &cancellables)
        calls.voices.$voices
            .receive(on: RunLoop.main)
            .sink { [weak self] list in
                self?.voices = list.map { ["name": $0.name, "prints": $0.prints.count] }
                self?.pushVoices()
            }
            .store(in: &cancellables)
    }

    /// Shows a page you picked (in the sidebar, or Settings › Housekeeping). The page is told it was you, so
    /// opening Market counts as seeing its new alerts.
    func show(_ name: String) {
        guard name != page else {
            // Back on the page you were on (from Settings, say): opening Market still counts as seeing it.
            if name == "market" { call("warbleGo", name, true) }
            return
        }
        page = name
        call("warbleGo", name, true)
    }

    /// Follows the window's light or dark look.
    func setDark(_ dark: Bool) {
        self.dark = dark
        call("warbleTheme", dark ? "dark" : "light")
    }

    func reload() { load() }

    private var inbox: URL? {
        appState.map { SecondBrain.inbox(vault: SecondBrain.vault(masterFolder: $0.masterFolderPath)) }
    }

    // MARK: - Loading

    private func serverChanged(_ status: DashboardServer.Status) {
        guard case .running(let port) = status, port != loadedPort else { return }
        loadedPort = port
        load()
    }

    private func load() {
        guard let port = loadedPort, let url = URL(string: "http://127.0.0.1:\(port)/?app=1#\(page)") else { return }
        ready = false
        webView.load(URLRequest(url: url))
    }

    /// The server may still be starting: try again shortly.
    private func retryLoad() {
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !ready, DashboardServer.shared.port != nil { load() }
        }
    }

    // MARK: - Talking to the page

    /// Calls window.<function>(arguments…) in the page, once it's ready.
    private func call(_ function: String, _ arguments: Any...) {
        guard ready, JSONSerialization.isValidJSONObject(arguments),
              let data = try? JSONSerialization.data(withJSONObject: arguments),
              let list = String(data: data, encoding: .utf8) else { return }
        let args = String(list.dropFirst().dropLast())
        webView.evaluateJavaScript("window.\(function) && window.\(function)(\(args))", completionHandler: nil)
    }

    private func pushVoices() {
        call("warbleVoices", voices)
    }

    /// A short message at the bottom of the page.
    func toast(_ message: String, problem: Bool = false) {
        call("warbleToast", message, problem)
    }

    private func handle(_ command: String, _ body: [String: Any]) {
        switch command {
        case "ready":
            ready = true
            call("warbleTheme", dark ? "dark" : "light")
            pushVoices()
            call("warbleGo", page)
        case "page":
            if let name = body["page"] as? String, name != page { page = name }
        case "counts":
            housekeeping = (body["housekeeping"] as? NSNumber)?.intValue ?? 0
            market = (body["market"] as? NSNumber)?.intValue ?? 0
        case "settings":
            if let tab = body["tab"] as? String { settingsRequest = SettingsRequest(tab: tab) }
        case "open":
            if let text = body["url"] as? String, let url = URL(string: text) { NSWorkspace.shared.open(url) }
        case "share":
            if let path = body["path"] as? String { shareRequest = ShareRequest(note: URL(fileURLWithPath: path)) }
        case "transcript":
            transcriptRequest = TranscriptRequest(file: (body["path"] as? String).map { URL(fileURLWithPath: $0) })
        case "transcripts":
            transcriptRequest = TranscriptRequest(file: nil)
        case "voice":
            if let action = body["action"] as? String, let name = body["name"] as? String {
                // After the page's click has finished, so the dialog doesn't hold up the page.
                Task { self.voice(action, name) }
            }
        case "inboxPaste":
            pasteIntoInbox()
        case "inboxShow":
            if let inbox { Inbox.show(inbox) }
        default:
            break
        }
    }

    // MARK: - Inbox

    func pasteIntoInbox() {
        guard let inbox else { return }
        do {
            toast(try Inbox.paste(to: inbox))
        } catch {
            toast(error.localizedDescription, problem: true)
        }
    }

    private func received(_ drop: DropWebView.Drop) {
        guard let inbox else { return }
        switch drop {
        case .files(let files):
            do {
                let names = try Inbox.add(files: files, to: inbox)
                toast(names.count == 1 ? "Added \(names[0]) to your Inbox." : "Added \(names.count) files to your Inbox.")
            } catch {
                toast("Couldn't add that to your Inbox: \(error.localizedDescription)", problem: true)
            }
        case .promises(let promises):
            // Emails dragged from Outlook or Mail arrive as promised files.
            try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            for promise in promises {
                promise.receivePromisedFiles(atDestination: inbox, options: [:], operationQueue: Self.promiseQueue) { file, error in
                    let name = file.lastPathComponent
                    let problem = error?.localizedDescription
                    Task { @MainActor in DashboardWeb.shared.promiseArrived(name, problem: problem) }
                }
            }
        }
    }

    private static let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private func promiseArrived(_ name: String, problem: String?) {
        if let problem {
            toast("Couldn't add that to your Inbox: \(problem)", problem: true)
        } else {
            toast("Added \(name) to your Inbox.")
        }
    }

    // MARK: - Voices (People › Voice ▾)

    private func voice(_ action: String, _ name: String) {
        guard let store = calls?.voices else { return }
        switch action {
        case "rename":
            guard let new = Ask.text(title: "Rename \(name)",
                                     message: "Warble uses the new name for their voice from now on.",
                                     value: name, button: "Rename"),
                  new != name else { return }
            store.rename(from: name, to: new)
            toast("Renamed \(name) to \(new).")
        case "merge":
            let others = store.voices.map(\.name)
                .filter { $0.caseInsensitiveCompare(name) != .orderedSame }
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            guard !others.isEmpty else {
                toast("There's no one else to merge \(name) into.")
                return
            }
            guard let target = Ask.choice(title: "Merge \(name) into…",
                                          message: "For two names that are the same person. Warble keeps what it knows of both voices.",
                                          options: others, button: "Merge") else { return }
            store.merge(name, into: target)
            toast("Merged \(name) into \(target).")
        case "forget":
            guard let voice = store.voices.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
                  Ask.confirm(title: "Forget \(name)'s voice?",
                              message: "Warble will ask who they are on your next call with them. Their notes and calls stay as they are.",
                              button: "Forget") else { return }
            store.forget(voice)
            toast("Forgot \(name)'s voice.")
        default:
            break
        }
    }
}

extension DashboardWeb: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let command = body["cmd"] as? String else { return }
        handle(command, body)
    }
}

extension DashboardWeb: WKNavigationDelegate {
    /// The pages stay in the window; anything else (a web link, a note in
    /// Obsidian) opens in its own app.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if url.host == "127.0.0.1" || ["about", "blob", "data"].contains(url.scheme ?? "") {
            decisionHandler(.allow)
        } else {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        retryLoad()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        load()
    }
}

extension DashboardWeb: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { NSWorkspace.shared.open(url) }
        return nil
    }
}

/// The pages' web view. It also takes files and emails dropped on it (from
/// Finder, Outlook or Mail) for your Inbox. Drags inside the page, like
/// reordering your actions, are left to the page.
final class DropWebView: WKWebView {
    enum Drop {
        case files([URL])
        case promises([NSFilePromiseReceiver])
    }

    var onDropHover: ((Bool) -> Void)?
    var onDrop: ((Drop) -> Void)?
    private var takingDrop = false

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        let promised = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        registerForDraggedTypes(registeredDraggedTypes + [.fileURL] + promised)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// Files or promised files, dragged in from another app.
    private func isForInbox(_ info: NSDraggingInfo) -> Bool {
        if let source = info.draggingSource as AnyObject?, source === self { return false }
        let types = info.draggingPasteboard.types ?? []
        if types.contains(.fileURL) { return true }
        let promised = Set(NSFilePromiseReceiver.readableDraggedTypes)
        return types.contains { promised.contains($0.rawValue) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        takingDrop = isForInbox(sender)
        guard takingDrop else { return super.draggingEntered(sender) }
        onDropHover?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        takingDrop ? .copy : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        guard takingDrop else {
            super.draggingExited(sender)
            return
        }
        takingDrop = false
        onDropHover?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard takingDrop else { return super.performDragOperation(sender) }
        takingDrop = false
        onDropHover?(false)
        let board = sender.draggingPasteboard
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !files.isEmpty {
            onDrop?(.files(files))
            return true
        }
        if let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
           !promises.isEmpty {
            onDrop?(.promises(promises))
            return true
        }
        return false
    }
}

/// Shows the shared web view in SwiftUI. Only one page area shows at a time,
/// so the web view moves to whichever one is on screen.
struct DashboardPage: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        attach(to: holder)
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
        if DashboardWeb.shared.webView.superview !== holder { attach(to: holder) }
    }

    static func dismantleNSView(_ holder: NSView, coordinator: Coordinator) {
        let webView = DashboardWeb.shared.webView
        if webView.superview === holder { webView.removeFromSuperview() }
    }

    private func attach(to holder: NSView) {
        let webView = DashboardWeb.shared.webView
        webView.removeFromSuperview()
        webView.frame = holder.bounds
        webView.autoresizingMask = [.width, .height]
        holder.addSubview(webView)
    }
}

/// Where a page shows: the web view, or what's happening while it starts.
struct WebPageArea: View {
    @ObservedObject private var server = DashboardServer.shared

    var body: some View {
        ZStack {
            DashboardPage()
            switch server.status {
            case .running:
                EmptyView()
            case .starting:
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Opening your notes…")
                        .font(.plexCallout)
                        .foregroundStyle(WarbleColor.idle)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(WarbleColor.background)
            case .failed(let message):
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 24))
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.plexCallout)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                        .textSelection(.enabled)
                    Button("Try again") { server.restart() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(WarbleColor.background)
            }
        }
    }
}

/// Small questions asked in an alert: a new name, a choice, a yes or no.
@MainActor
enum Ask {
    static func text(title: String, message: String, value: String, button: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = value
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func choice(title: String, message: String, options: [String], button: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
        menu.addItems(withTitles: options)
        alert.accessoryView = menu
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return menu.titleOfSelectedItem
    }

    static func confirm(title: String, message: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
