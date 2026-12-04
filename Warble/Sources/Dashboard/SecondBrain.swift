import AppKit
import Combine
import Foundation

/// Where IBM Warble's second brain lives: your notes folder (an Obsidian
/// vault), its Inbox, and the dashboard's own files. The dashboard server
/// gets the same paths from the app when it starts.
enum SecondBrain {
    /// The folder in your notes that transcripts are saved in.
    static let transcriptsFolderName = "Call Transcripts"

    /// Your notes folder. Warble saves transcripts in its "Call Transcripts"
    /// folder, so when the master folder is that folder, your notes are the
    /// folder around it; otherwise the master folder is the notes folder.
    static func vault(masterFolder: String) -> URL {
        let master = URL(fileURLWithPath: (masterFolder as NSString).expandingTildeInPath, isDirectory: true)
            .standardizedFileURL
        if master.lastPathComponent.caseInsensitiveCompare(transcriptsFolderName) == .orderedSame {
            return master.deletingLastPathComponent()
        }
        return master
    }

    /// The master folder (where transcripts go) for a notes folder you chose.
    static func masterFolder(forVault vault: URL) -> String {
        vault.appendingPathComponent(transcriptsFolderName, isDirectory: true).path
    }

    /// Sources/Inbox in your notes: documents, emails and links waiting to be read.
    static func inbox(vault: URL) -> URL {
        vault.appendingPathComponent("Sources", isDirectory: true)
            .appendingPathComponent("Inbox", isDirectory: true)
    }

    /// "~/Documents/Obsidian Vault/Second Brain", for showing a path.
    static func tilde(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    /// The dashboard's own files: insights, the order of your actions, its
    /// settings. The earlier stand-alone dashboard kept them in
    /// ~/.claude/second-brain, so that folder is used when it's there.
    static var home: URL {
        let fm = FileManager.default
        let legacy = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/second-brain", isDirectory: true)
        var isFolder: ObjCBool = false
        if fm.fileExists(atPath: legacy.path, isDirectory: &isFolder), isFolder.boolValue {
            return legacy
        }
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return support.appendingPathComponent("Warble/second-brain", isDirectory: true)
    }
}

/// How often Warble rereads your notes to update Insights (Settings › Notes & AI).
struct InsightsSchedule: Equatable {
    /// Hours between refreshes; 0 means only when you click Refresh.
    var everyHours: Double = 2
    /// "07:30" to "18:30", in 24-hour time.
    var from = "07:30"
    var to = "18:30"
    /// Monday first.
    var days: [Bool] = [true, true, true, true, true, false, false]

    struct Choice: Identifiable, Hashable {
        let hours: Double
        let label: String
        var id: Double { hours }
    }

    static let choices: [Choice] = [
        Choice(hours: 1, label: "Every hour"), Choice(hours: 2, label: "Every 2 hours"),
        Choice(hours: 4, label: "Every 4 hours"), Choice(hours: 6, label: "Twice a day"),
        Choice(hours: 24, label: "Once a day"), Choice(hours: 0, label: "Only when I click Refresh"),
    ]
}

/// What Market watch follows and when it looks (Settings › Market watch).
struct MarketSchedule: Equatable {
    var follow: [String] = []
    var ibmNews = true
    var at = "06:00"
    var days: [Bool] = [true, true, true, true, true, false, false]
    /// Optional: the link of a page a Claude scheduled task updates each
    /// morning (with warble-latest.md). Empty: Warble searches the web itself.
    var cloud = ""
}

/// Settings the dashboard pages use, kept in warble-settings.json in the
/// dashboard's folder. The server reads that file fresh each time, so a
/// change shows on the pages at once.
@MainActor
final class DashboardSettings: ObservableObject {
    static let shared = DashboardSettings()

    /// Shows My team on the Actions page. Nil until you choose: then the
    /// pages show it when your notes list a team.
    @Published var manageTeam: Bool? { didSet { save() } }
    /// The people on your team. Nil: the team listed in your notes.
    @Published var team: [String]? { didSet { save() } }
    /// What Today calls you ("Good morning, Jonny"). Empty: your first name.
    @Published var callName = "" { didSet { save() } }
    @Published var insights = InsightsSchedule() { didSet { save() } }
    @Published var market = MarketSchedule() { didSet { save() } }

    let fileURL: URL
    private var loading = false
    /// Everything in the file, so keys this version doesn't know are kept.
    private var stored: [String: Any] = [:]

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? SecondBrain.home.appendingPathComponent("warble-settings.json")
        load()
    }

    func load() {
        loading = true
        defer { loading = false }
        guard let data = try? Data(contentsOf: fileURL),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        stored = json
        manageTeam = json["manageTeam"] as? Bool
        team = (json["team"] as? [Any])?.compactMap { $0 as? String }
        callName = json["callName"] as? String ?? ""
        if let s = json["insights"] as? [String: Any] {
            var schedule = InsightsSchedule()
            if let every = (s["everyHours"] as? NSNumber)?.doubleValue { schedule.everyHours = every }
            if let from = s["from"] as? String { schedule.from = from }
            if let to = s["to"] as? String { schedule.to = to }
            if let days = Self.days(s["days"]) { schedule.days = days }
            insights = schedule
        }
        if let m = json["market"] as? [String: Any] {
            var schedule = MarketSchedule()
            if let follow = m["follow"] as? [Any] { schedule.follow = follow.compactMap { $0 as? String } }
            if let ibm = m["ibmNews"] as? Bool { schedule.ibmNews = ibm }
            if let at = m["at"] as? String { schedule.at = at }
            if let days = Self.days(m["days"]) { schedule.days = days }
            if let cloud = m["cloud"] as? String { schedule.cloud = cloud }
            market = schedule
        }
    }

    private static func days(_ value: Any?) -> [Bool]? {
        guard let list = value as? [Any], list.count == 7 else { return nil }
        return list.map { ($0 as? NSNumber)?.boolValue ?? false }
    }

    private func save() {
        guard !loading else { return }
        var json = stored
        if let manageTeam { json["manageTeam"] = manageTeam } else { json.removeValue(forKey: "manageTeam") }
        if let team { json["team"] = team } else { json.removeValue(forKey: "team") }
        let name = callName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { json.removeValue(forKey: "callName") } else { json["callName"] = name }
        json["insights"] = [
            "everyHours": insights.everyHours,
            "from": insights.from,
            "to": insights.to,
            "days": insights.days.map { $0 ? 1 : 0 },
        ] as [String: Any]
        json["market"] = [
            "follow": market.follow,
            "ibmNews": market.ibmNews,
            "at": market.at,
            "days": market.days.map { $0 ? 1 : 0 },
            "cloud": market.cloud.trimmingCharacters(in: .whitespacesAndNewlines),
        ] as [String: Any]
        stored = json
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("IBM Warble couldn't save the dashboard settings: \(error.localizedDescription)")
        }
    }

    // MARK: - Times

    /// Half-hour steps through the working day, as "07:30".
    static let times: [String] = (10...46).map { half in String(format: "%02d:%02d", half / 2, half % 2 * 30) }

    /// "7:30 AM" (or "07:30" on a Mac set to 24-hour time) for "07:30".
    static func label(forTime time: String) -> String {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return time }
        var components = DateComponents()
        components.hour = parts[0]
        components.minute = parts[1]
        guard let date = Calendar.current.date(from: components) else { return time }
        return date.formatted(date: .omitted, time: .shortened)
    }

    static let dayLetters = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
}
