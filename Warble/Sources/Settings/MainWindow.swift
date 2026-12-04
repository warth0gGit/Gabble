import SwiftUI

/// The places in the IBM Warble window. The sidebar pages are shown by the
/// dashboard web view; Settings is native, and Transcripts opens from Meetings.
enum Page: String, CaseIterable, Identifiable {
    case today, actions, people, meetings, insights, market, ask
    case settings, transcripts

    var id: String { rawValue }

    static let sidebar: [Page] = [.today, .actions, .people, .meetings, .insights, .market, .ask]

    var title: String {
        switch self {
        case .today: return "Today"
        case .actions: return "Actions"
        case .people: return "People"
        case .meetings: return "Meetings"
        case .insights: return "Insights"
        case .market: return "Market"
        case .ask: return "Ask"
        case .settings: return "Settings"
        case .transcripts: return "Transcripts"
        }
    }

    var icon: String {
        switch self {
        case .today: return "scope"
        case .actions: return "checkmark.square"
        case .people: return "person.2"
        case .meetings: return "doc.text"
        case .insights: return "lightbulb"
        case .market: return "chart.line.uptrend.xyaxis"
        case .ask: return "bubble.left.and.bubble.right"
        case .settings: return "gearshape"
        case .transcripts: return "text.quote"
        }
    }

    /// Shown by the dashboard web view.
    var isWeb: Bool { Page.sidebar.contains(self) }
}

struct MainWindow: View {
    /// "Version 1.0 (build 50)", from the app's own Info.plist.
    static var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "Version \(version) (build \(build))"
    }

    @EnvironmentObject private var permissions: PermissionsManager
    @ObservedObject private var web = DashboardWeb.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var page: Page = .today
    @State private var settingsTab: SettingsTab = .general
    /// What the Transcripts list is searching for.
    @State private var transcriptQuery = ""
    /// The call Meetings asked to open in Transcripts.
    @State private var transcriptFocus: URL?

    var body: some View {
        VStack(spacing: 0) {
            BrandHeader()
            HStack(spacing: 0) {
                sidebar
                Rectangle().fill(WarbleColor.line).frame(width: 1)
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(WarbleColor.background)
        .onAppear {
            AppearanceChoice.saved.apply()
            permissions.refresh()
            InstallLocationCheck.warnIfNeeded()
            // The first time IBM Warble opens, show what to switch on.
            if !TestRun.isActive, !permissions.allRequiredGranted,
               !UserDefaults.standard.bool(forKey: "shownPermissionsOnce") {
                UserDefaults.standard.set(true, forKey: "shownPermissionsOnce")
                settingsTab = .permissions
                page = .settings
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
        }
        .onChange(of: colorScheme, initial: true) { _, scheme in
            web.setDark(scheme == .dark)
        }
        .onChange(of: page) { _, page in
            if page.isWeb { web.show(page.rawValue) }
        }
        .onChange(of: web.page) { _, name in followPage(name) }
        .onChange(of: web.settingsRequest) { _, request in
            guard let request, let tab = SettingsTab(rawValue: request.tab) else { return }
            settingsTab = tab
            page = .settings
        }
        .onChange(of: web.transcriptRequest) { _, request in
            guard let request else { return }
            transcriptQuery = ""
            transcriptFocus = request.file
            page = .transcripts
        }
        .sheet(item: $web.shareRequest) { request in
            ShareCallSheet(note: request.note)
        }
    }

    /// The page moved by itself (a link on it): keep the sidebar in step.
    private func followPage(_ name: String) {
        if name == "housekeeping" {
            if page != .settings || settingsTab != .housekeeping {
                settingsTab = .housekeeping
                page = .settings
            }
        } else if let shown = Page(rawValue: name), shown.isWeb, shown != page,
                  page.isWeb || (page == .settings && settingsTab == .housekeeping) {
            page = shown
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Page.sidebar) { item in
                sidebarButton(item, badge: item == .market && web.market > 0 ? "\(web.market)" : nil)
            }
            Spacer(minLength: 16)
            Rectangle().fill(WarbleColor.line).frame(height: 1)
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
            sidebarButton(.settings, badge: settingsBadge)
            Text(Self.versionText)
                .font(.plexCaption2)
                .foregroundStyle(WarbleColor.idle)
                .padding(.horizontal, 12)
                .padding(.top, 8)
        }
        .padding(10)
        .frame(width: 214)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(WarbleColor.surface)
    }

    /// "!" while a permission is missing, else how many Housekeeping questions wait.
    private var settingsBadge: String? {
        if !permissions.allRequiredGranted { return "!" }
        return web.housekeeping > 0 ? "\(web.housekeeping)" : nil
    }

    private func sidebarButton(_ item: Page, badge: String? = nil) -> some View {
        let selected = page == item || (item == .meetings && page == .transcripts)
        return Button {
            page = item
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.icon)
                    .font(.system(size: 15))
                    .frame(width: 20)
                Text(item.title)
                    .font(.plex(15))
                Spacer(minLength: 4)
                if let badge {
                    Text(badge)
                        .font(.plexCaption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(selected ? Color.white.opacity(0.25) : WarbleColor.green))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .foregroundStyle(selected ? Color.white : WarbleColor.text)
            .background(RoundedRectangle(cornerRadius: 4).fill(selected ? WarbleColor.green : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Pages

    @ViewBuilder
    private var detail: some View {
        switch page {
        case .settings:
            SettingsView(tab: $settingsTab)
        case .transcripts:
            VStack(spacing: 0) {
                backBar
                TranscriptsView(query: $transcriptQuery, focus: transcriptFocus)
            }
        default:
            WebPageArea()
        }
    }

    private var backBar: some View {
        HStack {
            Button {
                page = .meetings
            } label: {
                Label("Meetings", systemImage: "chevron.left")
                    .font(.plexCallout)
            }
            .buttonStyle(.link)
            Spacer()
            Text("Fix speakers, move calls between folders and search every word said.")
                .font(.plexCaption)
                .foregroundStyle(WarbleColor.idle)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(WarbleColor.line).frame(height: 1)
        }
    }
}
