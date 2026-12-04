import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case calls = "Calls"
    case notes = "Notes & AI"
    case market = "Market watch"
    case words = "Names & jargon"
    case permissions = "Permissions"
    case housekeeping = "Housekeeping"

    var id: String { rawValue }
}

/// Settings, in tabs along the top. Housekeeping is one of the pages (the
/// questions the update of your notes has for you); the rest are native.
struct SettingsView: View {
    @Binding var tab: SettingsTab
    @EnvironmentObject private var permissions: PermissionsManager
    @ObservedObject private var web = DashboardWeb.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings")
                .font(.plex(28, relativeTo: .largeTitle).weight(.light))
                .foregroundStyle(WarbleColor.text)
                .padding(.horizontal, 28)
                .padding(.top, 20)
            tabBar
                .padding(.horizontal, 28)
                .padding(.top, 12)
            if tab == .housekeeping {
                WebPageArea()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        content
                    }
                    .frame(maxWidth: 980, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(WarbleColor.background)
        .onChange(of: tab, initial: true) { _, tab in
            if tab == .housekeeping { web.show("housekeeping") }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .general: GeneralSettings()
        case .calls: CallsSettings()
        case .notes: NotesSettings()
        case .market: MarketSettings()
        case .words: WordsSettings()
        case .permissions: PermissionsSettings()
        case .housekeeping: EmptyView()
        }
    }

    private var tabBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(SettingsTab.allCases) { item in
                        tabButton(item)
                    }
                }
            }
            Rectangle().fill(WarbleColor.line).frame(height: 1)
        }
    }

    private func tabButton(_ item: SettingsTab) -> some View {
        let selected = tab == item
        return Button {
            tab = item
        } label: {
            HStack(spacing: 6) {
                Text(item.rawValue)
                    .font(.plex(14).weight(selected ? .semibold : .regular))
                if let badge = badge(for: item) {
                    Text(badge)
                        .font(.plexCaption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(WarbleColor.green))
                }
            }
            .foregroundStyle(selected ? WarbleColor.text : WarbleColor.idle)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .overlay(alignment: .bottom) {
                Rectangle().fill(selected ? WarbleColor.green : Color.clear).frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func badge(for item: SettingsTab) -> String? {
        switch item {
        case .permissions: return permissions.allRequiredGranted ? nil : "!"
        case .housekeeping: return web.housekeeping > 0 ? "\(web.housekeeping)" : nil
        default: return nil
        }
    }
}

// MARK: - Building blocks

/// Settings rows on a grey card, as in the mock-ups.
struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WarbleColor.surface)
        .overlay(Rectangle().strokeBorder(WarbleColor.line, lineWidth: 1))
    }
}

/// One setting: what it is (with a line of help) on the left, the control on the right.
struct SettingsRow<Control: View>: View {
    var title: String
    var help: String? = nil
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.plex(14))
                    .foregroundStyle(WarbleColor.text)
                if let help {
                    Text(help)
                        .font(.plexCaption)
                        .foregroundStyle(WarbleColor.idle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 360, alignment: .leading)
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .overlay(alignment: .top) {
            Rectangle().fill(WarbleColor.line).frame(height: 1)
        }
    }
}

/// A name in a row of chips, with × to remove it.
struct Chip: View {
    var text: String
    var onRemove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            Text(text).font(.plex(12))
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain)
                .help("Remove \(text)")
                .accessibilityLabel("Remove \(text)")
            }
        }
        .foregroundStyle(WarbleColor.text)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(WarbleColor.background))
        .overlay(Capsule().strokeBorder(WarbleColor.line, lineWidth: 1))
    }
}

/// Mo Tu We Th Fr Sa Su, each on or off.
struct DayPicker: View {
    @Binding var days: [Bool]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<7, id: \.self) { day in
                let on = day < days.count && days[day]
                Button {
                    if day < days.count { days[day].toggle() }
                } label: {
                    Text(DashboardSettings.dayLetters[day])
                        .font(.plex(11))
                        .frame(width: 28, height: 24)
                        .foregroundStyle(on ? Color.white : WarbleColor.text)
                        .background(on ? WarbleColor.green : WarbleColor.background)
                        .overlay(Rectangle().strokeBorder(WarbleColor.line, lineWidth: on ? 0 : 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(DashboardSettings.dayLetters[day])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// A time of day in half-hour steps.
struct TimePicker: View {
    var label: String
    @Binding var time: String

    var body: some View {
        Picker(label, selection: $time) {
            ForEach(choices, id: \.self) { value in
                Text(DashboardSettings.label(forTime: value)).tag(value)
            }
        }
        .labelsHidden()
        .fixedSize()
    }

    private var choices: [String] {
        DashboardSettings.times.contains(time) ? DashboardSettings.times : (DashboardSettings.times + [time]).sorted()
    }
}

extension Bundle {
    var versionString: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (build \(build))"
    }
}

// MARK: - General

struct GeneralSettings: View {
    @ObservedObject private var settings = DashboardSettings.shared
    @ObservedObject private var server = DashboardServer.shared
    @AppStorage(AppearanceChoice.defaultsKey) private var appearance: AppearanceChoice = .system
    @State private var notesTeam: [String] = []
    @State private var newPerson = ""
    @State private var callName = DashboardSettings.shared.callName
    @State private var saveName: Task<Void, Never>?
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginNote: String?

    private var firstName: String {
        NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
    }

    private var team: [String] { settings.team ?? notesTeam }

    private var managesTeam: Binding<Bool> {
        Binding(get: { settings.manageTeam ?? !team.isEmpty },
                set: { settings.manageTeam = $0 })
    }

    var body: some View {
        SettingsCard {
            SettingsRow(title: "Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppearanceChoice.allCases) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .onChange(of: appearance) { _, choice in choice.apply() }
            }
            SettingsRow(title: "What Warble calls you",
                        help: "As in \u{201C}Good morning, \(callName.isEmpty ? firstName : callName)\u{201D} on Today.") {
                TextField("Name", text: $callName, prompt: Text(firstName))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .onChange(of: callName) { _, value in
                        saveName?.cancel()
                        saveName = Task {
                            try? await Task.sleep(for: .milliseconds(700))
                            if !Task.isCancelled { settings.callName = value }
                        }
                    }
            }
            SettingsRow(title: "I manage a team",
                        help: "Shows My team on the Actions page. Leave it off if nobody reports to you.") {
                Toggle("I manage a team", isOn: managesTeam)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            if managesTeam.wrappedValue {
                SettingsRow(title: "My team",
                            help: settings.team == nil && !notesTeam.isEmpty ? "From your notes. Add or remove people to choose yourself." : nil) {
                    VStack(alignment: .trailing, spacing: 8) {
                        FlowLayout(spacing: 6) {
                            ForEach(team, id: \.self) { person in
                                Chip(text: person) { settings.team = team.filter { $0 != person } }
                            }
                        }
                        .frame(maxWidth: 460)
                        HStack(spacing: 6) {
                            TextField("Add someone", text: $newPerson, prompt: Text("Full name, e.g. Sam Ortiz"))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 200)
                                .onSubmit(addPerson)
                            Button("Add", action: addPerson)
                                .disabled(newPerson.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
            }
            SettingsRow(title: "Clicking the menu bar wave") {
                Text("Starts or stops a recording")
                    .font(.plexCallout)
                    .foregroundStyle(WarbleColor.idle)
            }
            SettingsRow(title: "Open IBM Warble when I log in", help: loginNote) {
                Toggle("Open IBM Warble when I log in",
                       isOn: Binding(get: { opensAtLogin }, set: { setOpensAtLogin($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingsRow(title: "Use these pages in a browser too",
                        help: "The same pages, on this Mac only, while IBM Warble is open.") {
                Button("Open in browser \u{2197}") {
                    if let url = server.browserURL { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(.link)
                .disabled(server.browserURL == nil)
            }
            SettingsRow(title: "Version") {
                Text(Bundle.main.versionString)
                    .font(.plexCallout)
                    .foregroundStyle(WarbleColor.idle)
            }
        }
        .task(id: server.port) { await loadNotesTeam() }
    }

    private func addPerson() {
        let name = newPerson.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if !team.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            settings.team = team + [name]
        }
        newPerson = ""
    }

    /// The team your notes list (Context/Org and reporting line), from the pages' server.
    private func loadNotesTeam() async {
        guard let port = server.port, let url = URL(string: "http://127.0.0.1:\(port)/info"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        notesTeam = (json["vaultTeam"] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    private func setOpensAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginNote = nil
        } catch {
            loginNote = "macOS didn't allow that: \(error.localizedDescription)"
        }
        let status = SMAppService.mainApp.status
        opensAtLogin = status == .enabled
        if status == .requiresApproval {
            loginNote = "Approve IBM Warble in System Settings \u{203A} General \u{203A} Login Items."
        }
    }
}

// MARK: - Calls

struct CallsSettings: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var calls: CallController

    var body: some View {
        SettingsCard {
            SettingsRow(title: "Ask \u{201C}Transcribe this call?\u{201D} when a call starts") {
                Toggle("Ask when a call starts", isOn: $appState.promptForCalls)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingsRow(title: "Apps to watch for calls",
                        help: "Warble picks up a call when one of these apps uses your microphone. Google Meet is found through your browser.") {
                FlowLayout(spacing: 6) {
                    ForEach(appState.callApps, id: \.self) { app in
                        Chip(text: app) { remove(app) }
                    }
                    addAppMenu
                }
                .frame(maxWidth: 520)
            }
            SettingsRow(title: "Speech engine", help: appState.recognitionModel.summary) {
                Picker("Speech engine", selection: $appState.recognitionModel) {
                    ForEach(RecognitionModel.allCases) { model in
                        Text(model.displayName).tag(model)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            if appState.recognitionModel == .parakeet {
                SettingsRow(title: "Parakeet") {
                    ParakeetStatusRow()
                }
            }
            SettingsRow(title: "Accent",
                        help: "The English you speak, even if your Mac is set to another. Apple's engine listens for it; Parakeet understands both.") {
                Picker("Accent", selection: $appState.speechAccent) {
                    ForEach(SpeechAccent.allCases) { accent in
                        Text(accent.displayName).tag(accent)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        .onChange(of: appState.recognitionModel) { _, model in
            if model == .parakeet { ParakeetStatus.shared.warmUp() }
        }
        SummarySettings(queue: calls.summaryQueue)
        FilingRulesCard(store: calls.filing)
        Text("Voice prints now live on each person's page in People, with how well Warble knows them.")
            .font(.plexCaption)
            .foregroundStyle(WarbleColor.idle)
    }

    private var addAppMenu: some View {
        Menu {
            ForEach(CallApp.builtIn.map(\.name).filter { !appState.callApps.contains($0) }, id: \.self) { name in
                Button(name) { appState.callApps.append(name) }
            }
            ForEach(CallApp.suggested.filter { !appState.callApps.contains($0.name) }, id: \.name) { app in
                Button(app.name) {
                    CallApp.addCustom(name: app.name, bundleID: app.bundlePrefixes.first ?? "")
                    appState.callApps.append(app.name)
                }
            }
            Divider()
            Button("Choose another app\u{2026}") { chooseApp() }
        } label: {
            Text("+ Add app").font(.plex(12))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func remove(_ app: String) {
        appState.callApps.removeAll { $0 == app }
        if !CallApp.builtIn.contains(where: { $0.name == app }) {
            CallApp.removeCustom(name: app)
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.prompt = "Watch This App"
        panel.message = "Choose the app you have calls in."
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        CallApp.addCustom(name: name, bundleID: id)
        if !appState.callApps.contains(name) { appState.callApps.append(name) }
    }
}

/// Shows whether the Parakeet model has downloaded yet.
struct ParakeetStatusRow: View {
    @ObservedObject private var status = ParakeetStatus.shared

    var body: some View {
        switch status.state {
        case .unknown, .downloading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Downloading (first time only)\u{2026}").font(.plexCallout)
            }
        case .ready:
            Label("Ready", systemImage: "checkmark.circle.fill")
                .font(.plexCallout)
                .foregroundStyle(.green)
        case .failed(let message):
            VStack(alignment: .trailing, spacing: 4) {
                Text("Couldn't download: \(message). Apple's engine is used until it does.")
                    .font(.plexCaption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: 320, alignment: .trailing)
                Button("Try again") { status.warmUp() }
            }
        }
    }
}

/// Who writes call summaries and action items: Claude (through Claude Code
/// on this Mac) or Apple Intelligence.
struct SummarySettings: View {
    @ObservedObject var queue: SummaryQueue
    @AppStorage(ClaudeSummariser.engineKey) private var engine = ClaudeSummariser.Engine.claude.rawValue
    @AppStorage(ClaudeSummariser.modelKey) private var model = ClaudeSummariser.Model.standard.rawValue
    @State private var claudePath: String?
    @State private var checking = true

    var body: some View {
        SettingsCard {
            SettingsRow(title: "Summaries by",
                        help: "Claude reads the whole call, catches every action and fixes misheard words. If Claude can't answer, Apple Intelligence writes the summary instead.") {
                Picker("Summaries by", selection: $engine) {
                    Text("Claude (falls back to Apple)").tag(ClaudeSummariser.Engine.claude.rawValue)
                    Text("Apple Intelligence (on this Mac)").tag(ClaudeSummariser.Engine.apple.rawValue)
                }
                .labelsHidden()
                .fixedSize()
            }
            if engine == ClaudeSummariser.Engine.claude.rawValue {
                SettingsRow(title: "Claude model") {
                    Picker("Claude model", selection: $model) {
                        ForEach(ClaudeSummariser.Model.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsRow(title: "Claude Code", help: claudeHelp) {
                    if checking {
                        ProgressView().controlSize(.small)
                    } else if claudePath != nil {
                        Label("Found", systemImage: "checkmark.circle.fill")
                            .font(.plexCallout)
                            .foregroundStyle(.green)
                    } else {
                        Button("Check again", action: check)
                    }
                }
            }
            if !queue.entries.isEmpty {
                SettingsRow(title: queue.entries.count == 1 ? "1 call waiting for Claude" : "\(queue.entries.count) calls waiting for Claude",
                            help: waitingDetail) {
                    if queue.isRetrying {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Retry now") { queue.retryNow() }
                    }
                }
            }
        }
        .onAppear(perform: check)
    }

    private var claudeHelp: String? {
        if checking || claudePath != nil {
            return "Warble uses your Claude account; the transcript is sent to Anthropic."
        }
        return "Not installed, so Apple Intelligence is used for now. To install it, open Terminal and paste: curl -fsSL https://claude.ai/install.sh | bash. Then type claude and sign in."
    }

    /// Why the calls are waiting and when Warble tries next.
    private var waitingDetail: String {
        var parts = ["Apple Intelligence wrote drafts of these summaries. Warble replaces them with Claude's when Claude answers."]
        if let problem = queue.lastProblem { parts.append("Last try: \(problem)") }
        if let next = queue.nextAttempt {
            parts.append(next <= Date() ? "Next try in a few minutes." : "Next try \(Calendar.current.isDateInToday(next) ? next.formatted(date: .omitted, time: .shortened) : next.formatted(date: .abbreviated, time: .shortened)).")
        }
        return parts.joined(separator: " ")
    }

    private func check() {
        checking = true
        Task {
            let path = await Task.detached(priority: .utility) { ClaudeSummariser.findClaude()?.path }.value
            claudePath = path
            checking = false
        }
    }
}

/// The folders Warble has learned to file calls into.
struct FilingRulesCard: View {
    @ObservedObject var store: FilingStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Folders Warble has learned")
                .font(.plex(14).weight(.semibold))
                .foregroundStyle(WarbleColor.text)
            SettingsCard {
                if store.rules.isEmpty {
                    SettingsRow(title: "None yet", help: "After your first call, Warble asks where it should go.") {
                        EmptyView()
                    }
                }
                ForEach(store.rules.sorted { $0.folder < $1.folder }) { rule in
                    SettingsRow(title: rule.folder, help: Self.describe(rule)) {
                        Button("Forget") { store.forget(rule) }
                            .buttonStyle(.link)
                            .help("Warble will ask again next time instead of filing here automatically.")
                    }
                }
            }
        }
    }

    static func describe(_ rule: FilingRule) -> String {
        var parts = ["\(rule.timesUsed) call\(rule.timesUsed == 1 ? "" : "s")"]
        if !rule.seriesIDs.isEmpty { parts.append("repeating meeting") }
        if let title = rule.titles.first { parts.append("\u{201C}\(title)\u{201D}") }
        if let people = rule.peopleSets.first, !people.isEmpty {
            parts.append("with " + people.prefix(3).map { $0.capitalized }.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Notes & AI

struct NotesSettings: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var settings = DashboardSettings.shared
    @State private var claudePath: String?
    @State private var checking = true
    @State private var dockHelp = false

    private var vault: URL { SecondBrain.vault(masterFolder: appState.masterFolderPath) }
    private var inbox: URL { SecondBrain.inbox(vault: vault) }

    var body: some View {
        SettingsCard {
            SettingsRow(title: "Notes folder",
                        help: "Your second brain, an Obsidian vault. Transcripts are saved in its Call Transcripts folder.") {
                VStack(alignment: .trailing, spacing: 4) {
                    Text(SecondBrain.tilde(vault))
                        .font(.plexCallout)
                        .foregroundStyle(WarbleColor.idle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    HStack(spacing: 10) {
                        Button("Change\u{2026}") { chooseNotesFolder() }.buttonStyle(.link)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([vault]) }.buttonStyle(.link)
                    }
                    .font(.plexCallout)
                }
            }
            SettingsRow(title: "AI", help: aiHelp) {
                if checking {
                    ProgressView().controlSize(.small)
                } else {
                    Text(claudePath != nil ? "Claude \u{00B7} found \u{2713}" : "Claude Code not found")
                        .font(.plexCallout)
                        .foregroundStyle(claudePath != nil ? WarbleColor.idle : Color.orange)
                }
            }
            SettingsRow(title: "Inbox",
                        help: "Drop documents, emails and links here. The next update of your notes reads them.") {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("Sources/Inbox")
                        .font(.plexCallout)
                        .foregroundStyle(WarbleColor.idle)
                    HStack(spacing: 10) {
                        Button("Show in Finder") { Inbox.show(inbox) }.buttonStyle(.link)
                        Button("Put it in my Dock") { dockHelp = true }.buttonStyle(.link)
                    }
                    .font(.plexCallout)
                }
            }
            SettingsRow(title: "Refresh Insights", help: "How often Warble rereads your notes to update your programs.") {
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) {
                        Picker("How often", selection: $settings.insights.everyHours) {
                            ForEach(InsightsSchedule.choices) { choice in
                                Text(choice.label).tag(choice.hours)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        if settings.insights.everyHours > 0 {
                            Text("from").font(.plexCaption).foregroundStyle(WarbleColor.idle)
                            TimePicker(label: "From", time: $settings.insights.from)
                            Text("to").font(.plexCaption).foregroundStyle(WarbleColor.idle)
                            TimePicker(label: "To", time: $settings.insights.to)
                        }
                    }
                    if settings.insights.everyHours > 0 {
                        DayPicker(days: $settings.insights.days)
                    }
                }
            }
        }
        .onAppear(perform: check)
        .alert("Put your Inbox in your Dock", isPresented: $dockHelp) {
            Button("Show my Inbox") { Inbox.reveal(inbox) }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Finder opens with your Inbox folder selected. Drag it to the right-hand end of your Dock, next to the Trash. Then drop emails from Outlook, and files from anywhere, onto it.")
        }
    }

    private var aiHelp: String {
        if checking || claudePath != nil {
            return "Claude Code on this Mac, signed in with your Claude account, reads your notes for Insights, Ask and summaries."
        }
        return "Install Claude Code and sign in: open Terminal and paste curl -fsSL https://claude.ai/install.sh | bash, then type claude."
    }

    private func check() {
        checking = true
        Task {
            let path = await Task.detached(priority: .utility) { ClaudeSummariser.findClaude()?.path }.value
            claudePath = path
            checking = false
        }
    }

    private func chooseNotesFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = vault
        panel.prompt = "Use This Folder"
        panel.message = "Choose your notes folder (your Obsidian vault). Transcripts go in its Call Transcripts folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Choosing the Call Transcripts folder itself means the notes around it.
        appState.masterFolderPath = SecondBrain.masterFolder(forVault: SecondBrain.vault(masterFolder: url.path))
    }
}

// MARK: - Market watch

struct MarketSettings: View {
    @ObservedObject private var settings = DashboardSettings.shared
    @ObservedObject private var server = DashboardServer.shared
    @State private var newTopic = ""
    @State private var status = MarketStatus()
    @State private var runNote: String?

    var body: some View {
        Text("Each morning IBM Warble searches the web for news about what you follow and saves a short briefing in your notes (the Market folder). When something needs you, Today shows a banner and Market shows a badge.")
            .font(.plexCallout)
            .foregroundStyle(WarbleColor.idle)
            .fixedSize(horizontal: false, vertical: true)
        SettingsCard {
            SettingsRow(title: "Companies and topics I follow",
                        help: "Leave it empty and Warble works out your market from your notes.") {
                VStack(alignment: .trailing, spacing: 8) {
                    FlowLayout(spacing: 6) {
                        ForEach(settings.market.follow, id: \.self) { topic in
                            Chip(text: topic) { settings.market.follow.removeAll { $0 == topic } }
                        }
                    }
                    .frame(maxWidth: 460)
                    HStack(spacing: 6) {
                        TextField("Add", text: $newTopic, prompt: Text("A company or topic"))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 200)
                            .onSubmit(addTopic)
                        Button("Add", action: addTopic)
                            .disabled(newTopic.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            SettingsRow(title: "Include IBM news") {
                Toggle("Include IBM news", isOn: $settings.market.ibmNews)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingsRow(title: "Daily sweep",
                        help: "When Warble searches the web for news. If your Mac is asleep then, it runs when you next open it. Your briefing is ready a few minutes later.") {
                HStack(spacing: 8) {
                    TimePicker(label: "Time", time: $settings.market.at)
                    DayPicker(days: $settings.market.days)
                }
            }
            SettingsRow(title: "Briefing from the cloud",
                        help: "Optional. The link of a page that a Claude scheduled task updates early each morning (with a warble-latest.md file). Warble picks it up at the sweep time, and searches the web itself if it isn't there. Leave it empty and Warble always searches itself.") {
                VStack(alignment: .trailing, spacing: 4) {
                    TextField("Cloud briefing link", text: $settings.market.cloud,
                              prompt: Text("https://claude.ai/artifact/…"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 320)
                    if cloudLinkLooksWrong {
                        Text("Paste a claude.ai artifact link, like https://claude.ai/artifact/…")
                            .font(.plexCaption)
                            .foregroundStyle(WarbleColor.recording)
                    }
                }
            }
            SettingsRow(title: "Latest briefing") {
                VStack(alignment: .trailing, spacing: 6) {
                    HStack(spacing: 8) {
                        if status.running {
                            ProgressView().controlSize(.small)
                        }
                        Text(statusText)
                            .font(.plexCallout)
                            .foregroundStyle(status.error != nil && !status.running ? WarbleColor.recording : WarbleColor.text)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Run now", action: runNow)
                            .disabled(status.running || server.port == nil)
                    }
                    if let note = runNote ?? (status.running ? nil : status.note) {
                        Text(note)
                            .font(.plexCaption)
                            .foregroundStyle(WarbleColor.idle)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: 520, alignment: .trailing)
            }
        }
        .task(id: server.port) { await watchStatus() }
    }

    private var cloudLinkLooksWrong: Bool {
        let link = settings.market.cloud.trimmingCharacters(in: .whitespacesAndNewlines)
        return !link.isEmpty && !(link.hasPrefix("https://claude.ai/artifact/") || link.hasPrefix("https://claude.ai/code/artifact/"))
    }

    private var statusText: String {
        if status.running {
            return status.how == "cloud" ? "Picking up your cloud briefing…" : "Searching the web now. It takes a few minutes."
        }
        if let error = status.error { return error }
        guard let at = status.lastAt else { return "None yet." }
        let date = Date(timeIntervalSince1970: at)
        let day = Calendar.current.isDateInToday(date) ? "Today" : date.formatted(.dateTime.weekday(.wide).day().month(.wide))
        return "\(day) at \(date.formatted(date: .omitted, time: .shortened))\(status.lastHow == "cloud" ? ", from the cloud" : "")\(status.lastAlert ? ", with an alert" : "")"
    }

    private func addTopic() {
        let topic = newTopic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topic.isEmpty else { return }
        if !settings.market.follow.contains(where: { $0.caseInsensitiveCompare(topic) == .orderedSame }) {
            settings.market.follow.append(topic)
        }
        newTopic = ""
    }

    /// Keeps the status line current: every few seconds while a sweep runs, else every 15 s.
    private func watchStatus() async {
        while !Task.isCancelled {
            if let fresh = await MarketStatus.load(port: server.port) { status = fresh }
            try? await Task.sleep(for: .seconds(status.running ? 3 : 15))
        }
    }

    private func runNow() {
        guard let port = server.port, let url = URL(string: "http://127.0.0.1:\(port)/api/market_run") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        status.running = true
        runNote = nil
        Task {
            let reply = try? await URLSession.shared.data(for: request)
            let code = (reply?.1 as? HTTPURLResponse)?.statusCode ?? 0
            if code != 200 {
                let json = reply.flatMap { try? JSONSerialization.jsonObject(with: $0.0) } as? [String: Any]
                runNote = json?["error"] as? String ?? "IBM Warble's notes service isn't responding. Try again in a moment."
            }
            try? await Task.sleep(for: .seconds(1))
            if let fresh = await MarketStatus.load(port: server.port) { status = fresh }
        }
    }
}

/// The morning sweep, as the pages' server reports it (GET /info).
struct MarketStatus: Equatable {
    var running = false
    /// "cloud" while picking up the cloud briefing, else "sweep".
    var how: String?
    var error: String?
    /// Why the cloud briefing wasn't used, when Warble searched itself instead.
    var note: String?
    var lastAt: Double?
    var lastHow: String?
    var lastAlert = false

    static func load(port: Int?) async -> MarketStatus? {
        guard let port, let url = URL(string: "http://127.0.0.1:\(port)/info"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let market = json["market"] as? [String: Any] else { return nil }
        var status = MarketStatus()
        status.running = (market["running"] as? Bool ?? false) || (market["busy"] as? Bool ?? false)
        status.how = market["how"] as? String
        status.error = market["error"] as? String
        status.note = market["note"] as? String
        if let last = market["last"] as? [String: Any] {
            status.lastAt = (last["at"] as? NSNumber)?.doubleValue
            status.lastHow = last["how"] as? String
            status.lastAlert = last["alert"] as? Bool ?? false
        }
        return status
    }
}

// MARK: - Names & jargon

struct WordsSettings: View {
    @EnvironmentObject private var lexicon: LexiconStore
    @State private var term = ""
    @State private var heard = ""
    @State private var kind = LexiconEntry.kinds[0]
    @State private var importing = false
    @State private var importText = ""

    private var canAdd: Bool { !term.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        Text("Helps transcripts spell your world right. Warble also learns these by itself when you fix a name in a transcript, and from words that keep coming up on your calls.")
            .font(.plexCallout)
            .foregroundStyle(WarbleColor.idle)
            .fixedSize(horizontal: false, vertical: true)
        SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Add a name or word")
                    .font(.plex(15).weight(.semibold))
                    .foregroundStyle(WarbleColor.text)
                HStack(spacing: 8) {
                    TextField("Name, word or acronym", text: $term, prompt: Text("Name, word or acronym, e.g. Contoso"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    TextField("Misheard as", text: $heard, prompt: Text("Warble mishears it as (optional)"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    Picker("Kind", selection: $kind) {
                        ForEach(LexiconEntry.kinds, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button("Add", action: add)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canAdd)
                }
                HStack(spacing: 4) {
                    Text("Separate several mishearings with commas.")
                    Button("Paste a list\u{2026}") { importing = true }
                        .buttonStyle(.link)
                }
                .font(.plexCaption)
                .foregroundStyle(WarbleColor.idle)
            }
            .padding(16)
        }
        if !lexicon.suggested.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Suggested (\(lexicon.suggested.count))")
                    .font(.plex(14).weight(.semibold))
                    .foregroundStyle(WarbleColor.text)
                SettingsCard {
                    ForEach(lexicon.suggested) { entry in
                        SettingsRow(title: entry.term, help: "Seen \(entry.timesSeen)\u{00D7}") {
                            HStack(spacing: 10) {
                                Button("Add") { lexicon.approve(entry) }
                                Button("Dismiss") { lexicon.remove(entry) }.buttonStyle(.link)
                            }
                        }
                    }
                }
            }
        }
        SettingsCard {
            if lexicon.confirmed.isEmpty {
                SettingsRow(title: "No names or words yet") { EmptyView() }
            }
            ForEach(lexicon.confirmed.sorted { $0.term.localizedCaseInsensitiveCompare($1.term) == .orderedAscending }) { entry in
                SettingsRow(title: entry.term, help: detail(entry)) {
                    HStack(spacing: 10) {
                        if let kind = entry.kind, !kind.isEmpty {
                            Text(kind)
                                .font(.plexCaption)
                                .foregroundStyle(WarbleColor.idle)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(WarbleColor.line))
                        }
                        Button("Remove") { lexicon.remove(entry) }
                            .buttonStyle(.link)
                            .accessibilityLabel("Remove \(entry.term)")
                    }
                }
            }
        }
        .sheet(isPresented: $importing) { importSheet }
    }

    private func detail(_ entry: LexiconEntry) -> String? {
        var parts: [String] = []
        if !entry.soundsLike.isEmpty { parts.append("Misheard as: " + entry.soundsLike.joined(separator: ", ")) }
        if !entry.meaning.isEmpty { parts.append(entry.meaning) }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    private func add() {
        guard canAdd else { return }
        let misheard = heard.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        lexicon.add(term: term, soundsLike: misheard, kind: kind)
        term = ""
        heard = ""
    }

    private var importSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste your names and words").font(.plexHeadline)
            Text("One per line. Add a meaning after a dash, e.g. \u{201C}KPI - key performance indicator\u{201D}.")
                .font(.plexCallout)
                .foregroundStyle(.secondary)
            TextEditor(text: $importText)
                .font(.plexBody.monospaced())
                .frame(minHeight: 200)
            HStack {
                Spacer()
                Button("Cancel") {
                    importing = false
                    importText = ""
                }
                Button("Add them") {
                    lexicon.importList(importText)
                    importText = ""
                    importing = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

// MARK: - Permissions

struct PermissionsSettings: View {
    @EnvironmentObject private var permissions: PermissionsManager

    var body: some View {
        Text("IBM Warble needs three permissions from macOS. If one is off, its row shows Allow, or Reopen Warble after you switch it on. Open Settings takes you straight to the right switch.")
            .font(.plexCallout)
            .foregroundStyle(WarbleColor.idle)
            .fixedSize(horizontal: false, vertical: true)
        SettingsCard {
            ForEach(PermissionsManager.Kind.shown) { kind in
                row(kind, permissions.status(kind))
            }
        }
        HStack(spacing: 10) {
            Button("Check again") { permissions.refresh() }
            Text("Accessibility and Input Monitoring are no longer needed now that dictation is gone.")
                .font(.plexCaption)
                .foregroundStyle(WarbleColor.idle)
        }
    }

    private func row(_ kind: PermissionsManager.Kind, _ status: PermissionsManager.Status) -> some View {
        HStack(alignment: .top, spacing: 12) {
            statusIcon(status)
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.title)
                    .font(.plex(14).weight(.semibold))
                    .foregroundStyle(WarbleColor.text)
                Text("\(kind.explanation) \(status.label)")
                    .font(.plexCaption)
                    .foregroundStyle(WarbleColor.idle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            switch status {
            case .granted:
                Button("Open Settings") { permissions.openSettings(for: kind) }
                    .buttonStyle(.link)
            case .needsRelaunch:
                VStack(alignment: .trailing, spacing: 4) {
                    Button("Reopen Warble") { relaunch() }
                        .buttonStyle(.borderedProminent)
                    Button("Open Settings") { permissions.openSettings(for: kind) }
                        .buttonStyle(.link)
                }
            case .denied:
                Button("Open Settings") { permissions.openSettings(for: kind) }
            case .notAsked:
                Button("Allow") { permissions.request(kind) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .overlay(alignment: .top) {
            Rectangle().fill(WarbleColor.line).frame(height: 1)
        }
    }

    private func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    @ViewBuilder
    private func statusIcon(_ status: PermissionsManager.Status) -> some View {
        switch status {
        case .granted:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.plexTitle2)
        case .denied:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red).font(.plexTitle2)
        case .notAsked:
            Image(systemName: "circle.dashed").foregroundStyle(.secondary).font(.plexTitle2)
        case .needsRelaunch:
            Image(systemName: "arrow.clockwise.circle.fill").foregroundStyle(.orange).font(.plexTitle2)
        }
    }
}
