import XCTest
@testable import Warble

final class SecondBrainTests: XCTestCase {
    func testNotesFolderIsAroundCallTranscripts() {
        XCTAssertEqual(SecondBrain.vault(masterFolder: "/Users/sam/Documents/Notes/Call Transcripts").path,
                       "/Users/sam/Documents/Notes")
        XCTAssertEqual(SecondBrain.vault(masterFolder: "/Users/sam/Documents/Notes/call transcripts/").path,
                       "/Users/sam/Documents/Notes")
        // A master folder that isn't Call Transcripts is the notes folder itself.
        XCTAssertEqual(SecondBrain.vault(masterFolder: "/Users/sam/Documents/Warble").path,
                       "/Users/sam/Documents/Warble")
        XCTAssertEqual(SecondBrain.vault(masterFolder: "~/Documents/Notes/Call Transcripts").path,
                       NSHomeDirectory() + "/Documents/Notes")
    }

    func testMasterFolderAndInboxForANotesFolder() {
        let vault = URL(fileURLWithPath: "/Users/sam/Notes", isDirectory: true)
        XCTAssertEqual(SecondBrain.masterFolder(forVault: vault), "/Users/sam/Notes/Call Transcripts")
        XCTAssertEqual(SecondBrain.inbox(vault: vault).path, "/Users/sam/Notes/Sources/Inbox")
        XCTAssertEqual(SecondBrain.vault(masterFolder: SecondBrain.masterFolder(forVault: vault)).path, vault.path)
    }
}

final class InboxTests: XCTestCase {
    private var noon: Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12))!
    }

    func testStartsALinksFile() {
        XCTAssertEqual(Inbox.withLinks(["https://example.com/a"], in: "", now: noon),
                       "# Links\n\n## To read\n- https://example.com/a (added 2026-12-04)\n")
    }

    func testAddsToTheEndOfToRead() {
        let before = "# Links\n\n## To read\n- https://example.com/old (added 2026-12-01)\n\n## Read\n- https://example.com/done\n"
        XCTAssertEqual(Inbox.withLinks(["https://example.com/new"], in: before, now: noon),
                       "# Links\n\n## To read\n- https://example.com/old (added 2026-12-01)\n"
                       + "- https://example.com/new (added 2026-12-04)\n\n## Read\n- https://example.com/done\n")
    }

    func testAddsAToReadSectionWhenThereIsNone() {
        XCTAssertEqual(Inbox.withLinks(["https://example.com/x"], in: "# Links\n\nSome notes\n", now: noon),
                       "# Links\n\nSome notes\n\n## To read\n- https://example.com/x (added 2026-12-04)\n")
    }

    func testOnlyLinks() {
        XCTAssertEqual(Inbox.onlyLinks("https://example.com/a"), ["https://example.com/a"])
        XCTAssertEqual(Inbox.onlyLinks(" https://example.com/a\nhttp://example.org/b?c=1 "),
                       ["https://example.com/a", "http://example.org/b?c=1"])
        XCTAssertNil(Inbox.onlyLinks("Read this: https://example.com/a"))
        XCTAssertNil(Inbox.onlyLinks(""))
        XCTAssertNil(Inbox.onlyLinks("example.com"))
    }

    func testCopiesFilesWithoutOverwriting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("warble-inbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Deck.pdf")
        try Data("one".utf8).write(to: source)
        let inbox = root.appendingPathComponent("Sources/Inbox", isDirectory: true)

        XCTAssertEqual(try Inbox.add(files: [source], to: inbox), ["Deck.pdf"])
        XCTAssertEqual(try Inbox.add(files: [source], to: inbox), ["Deck 2.pdf"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "The original stays where it was")
    }
}

final class CustomCallAppTests: XCTestCase {
    func testAddAndRemoveYourOwnApp() {
        let defaults = UserDefaults(suiteName: "warble-tests-\(UUID().uuidString)")!
        XCTAssertTrue(CallApp.custom(in: defaults).isEmpty)

        CallApp.addCustom(name: "Chime", bundleID: "com.Amazon.Amazon-Chime", in: defaults)
        XCTAssertEqual(CallApp.custom(in: defaults).map(\.name), ["Chime"])
        XCTAssertEqual(CallApp.custom(in: defaults).first?.bundlePrefixes, ["com.amazon.amazon-chime"])

        // Adding it again replaces it rather than listing it twice.
        CallApp.addCustom(name: "Chime", bundleID: "com.amazon.chime2", in: defaults)
        XCTAssertEqual(CallApp.custom(in: defaults).count, 1)

        CallApp.removeCustom(name: "Chime", in: defaults)
        XCTAssertTrue(CallApp.custom(in: defaults).isEmpty)
    }

    func testSuggestedAppsAreNotBuiltIn() {
        let builtIn = Set(CallApp.builtIn.map(\.name))
        XCTAssertTrue(builtIn.contains("Microsoft Teams"))
        XCTAssertTrue(CallApp.suggested.allSatisfy { !builtIn.contains($0.name) })
    }
}

final class DashboardServerTests: XCTestCase {
    func testReadsThePortLine() {
        XCTAssertEqual(DashboardServer.port(in: "Reading notes\nWARBLE-DASHBOARD-PORT 8801\n"), 8801)
        XCTAssertNil(DashboardServer.port(in: "WARBLE-DASHBOARD-PORT \n"))
        XCTAssertNil(DashboardServer.port(in: "Reading notes"))
    }
}

@MainActor
final class DashboardSettingsTests: XCTestCase {
    func testSavesAndReadsBackKeepingKeysItDoesNotKnow() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("warble-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("warble-settings.json")
        try Data(#"{"futureSetting": 7, "callName": "Jo"}"#.utf8).write(to: file)

        let settings = DashboardSettings(fileURL: file)
        XCTAssertEqual(settings.callName, "Jo")
        XCTAssertNil(settings.manageTeam)
        settings.manageTeam = true
        settings.team = ["Sam Ortiz"]
        settings.insights.everyHours = 4
        settings.market.follow = ["Contoso"]

        let again = DashboardSettings(fileURL: file)
        XCTAssertEqual(again.callName, "Jo")
        XCTAssertEqual(again.manageTeam, true)
        XCTAssertEqual(again.team, ["Sam Ortiz"])
        XCTAssertEqual(again.insights.everyHours, 4)
        XCTAssertEqual(again.market.follow, ["Contoso"])

        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        XCTAssertEqual(json?["futureSetting"] as? Int, 7)
        XCTAssertEqual((json?["insights"] as? [String: Any])?["days"] as? [Int], [1, 1, 1, 1, 1, 0, 0])
    }

    func testTimesAreHalfHours() {
        XCTAssertEqual(DashboardSettings.times.first, "05:00")
        XCTAssertEqual(DashboardSettings.times.last, "23:00")
        XCTAssertTrue(DashboardSettings.times.contains("07:30"))
    }
}
