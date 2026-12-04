import AppKit
import Combine
import Foundation

/// Runs IBM Warble's pages (Today, Actions, People, Meetings, Insights, Ask,
/// Housekeeping): a small web server, written in Python and bundled with the
/// app, that reads your notes. It listens on this Mac only (127.0.0.1), is
/// shown in the app window, and stops when Warble quits.
@MainActor
final class DashboardServer: ObservableObject {
    enum Status: Equatable {
        case starting
        case running(port: Int)
        case failed(String)
    }

    static let shared = DashboardServer()

    @Published private(set) var status: Status = .starting
    /// The notes folder the pages are reading.
    @Published private(set) var vault: URL?

    var port: Int? {
        if case .running(let port) = status { return port }
        return nil
    }

    /// The pages in your web browser (Settings › General › Open in browser).
    var browserURL: URL? {
        port.flatMap { URL(string: "http://127.0.0.1:\($0)/") }
    }

    private var process: Process?
    private var masterFolder = ""
    private var cancellables: Set<AnyCancellable> = []
    /// Which start this is, so a server that was stopped on purpose isn't restarted.
    private var generation = 0
    private var crashes = 0
    private var output = ""

    /// Starts the pages, and restarts them on another notes folder when the
    /// master folder changes.
    func start(appState: AppState) {
        guard cancellables.isEmpty else { return }
        appState.$masterFolderPath
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] path in
                self?.crashes = 0
                self?.launch(masterFolder: path)
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.stop() }
            .store(in: &cancellables)
    }

    /// Starts the pages again (the Try again button).
    func restart() {
        crashes = 0
        launch(masterFolder: masterFolder)
    }

    func stop() {
        generation += 1
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func launch(masterFolder: String) {
        stop()
        self.masterFolder = masterFolder
        let generation = self.generation
        let vault = SecondBrain.vault(masterFolder: masterFolder)
        self.vault = vault
        status = .starting
        output = ""
        Task {
            // Looking for Claude Code can ask the login shell, so not on the main thread.
            let claude = await Task.detached(priority: .userInitiated) { () -> String? in
                if let python = Self.bundledPython() { Self.clearQuarantine(python) }
                return ClaudeSummariser.findClaude()?.path
            }.value
            guard generation == self.generation else { return }
            run(vault: vault, claude: claude, generation: generation)
        }
    }

    private func run(vault: URL, claude: String?, generation: Int) {
        guard let python = Self.python() else {
            status = .failed("IBM Warble couldn't find its copy of Python, which shows these pages. Reinstall IBM Warble from its disk image.")
            return
        }
        guard let resources = Bundle.main.resourceURL else {
            status = .failed("These pages are missing from IBM Warble. Reinstall it from its disk image.")
            return
        }
        let script = resources.appendingPathComponent("Dashboard/server.py")
        guard FileManager.default.fileExists(atPath: script.path) else {
            status = .failed("These pages are missing from IBM Warble. Reinstall it from its disk image.")
            return
        }
        let home = SecondBrain.home
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let master = (masterFolder as NSString).expandingTildeInPath
        let owner = NSFullUserName().trimmingCharacters(in: .whitespaces)

        var env = ProcessInfo.processInfo.environment
        env["SECOND_BRAIN_VAULT"] = vault.path
        env["SECOND_BRAIN_CALLS"] = URL(fileURLWithPath: master, isDirectory: true).appendingPathComponent("Calls").path
        env["SECOND_BRAIN_HOME"] = home.path
        env["SECOND_BRAIN_PORT"] = "8800"
        env["SECOND_BRAIN_OWNER"] = owner
        env["SECOND_BRAIN_CALLNAME"] = owner.split(separator: " ").first.map(String.init) ?? ""
        env["SECOND_BRAIN_FONTS"] = resources.path
        env["SECOND_BRAIN_PARENT_WATCH"] = "1"
        if let claude { env["SECOND_BRAIN_CLAUDE"] = claude }

        let process = Process()
        process.executableURL = python
        // -B: never write __pycache__ inside the signed app. -I: ignore any
        // Python settings on this Mac.
        process.arguments = ["-B", "-I", script.path]
        process.currentDirectoryURL = home
        process.environment = env

        let logURL = home.appendingPathComponent("warble-pages.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try? FileHandle(forWritingTo: logURL)
        let out = Pipe()
        process.standardOutput = out
        process.standardError = log ?? FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            log?.write(data)
            guard let self else { return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self.heard(text, generation: generation) }
        }
        process.terminationHandler = { [weak self] finished in
            let code = finished.terminationStatus
            guard let self else { return }
            Task { @MainActor in self.ended(code: code, generation: generation) }
        }
        do {
            try process.run()
        } catch {
            status = .failed("IBM Warble couldn't start its pages: \(error.localizedDescription)")
            return
        }
        self.process = process
        Task {
            try? await Task.sleep(for: .seconds(30))
            guard generation == self.generation, status == .starting else { return }
            status = .failed("IBM Warble's pages didn't start. Details are in \(SecondBrain.tilde(logURL)).")
        }
    }

    /// The server says which port it got with a line "WARBLE-DASHBOARD-PORT 8800".
    private func heard(_ text: String, generation: Int) {
        guard generation == self.generation, port == nil else { return }
        output += text
        if let port = Self.port(in: output) {
            crashes = 0
            status = .running(port: port)
            output = ""
        }
    }

    private func ended(code: Int32, generation: Int) {
        guard generation == self.generation else { return }   // stopped on purpose
        process = nil
        crashes += 1
        let logPath = SecondBrain.tilde(SecondBrain.home.appendingPathComponent("warble-pages.log"))
        guard crashes <= 3 else {
            status = .failed("IBM Warble's pages stopped (code \(code)). Details are in \(logPath).")
            return
        }
        status = .starting
        Task {
            try? await Task.sleep(for: .seconds(2 * Double(crashes)))
            guard generation == self.generation else { return }
            launch(masterFolder: masterFolder)
        }
    }

    // MARK: - Pure, unit tested

    nonisolated static func port(in output: String) -> Int? {
        for line in output.split(separator: "\n") where line.hasPrefix("WARBLE-DASHBOARD-PORT ") {
            if let port = Int(line.dropFirst("WARBLE-DASHBOARD-PORT ".count).trimmingCharacters(in: .whitespaces)) {
                return port
            }
        }
        return nil
    }

    // MARK: - Python

    /// The Python bundled in IBM Warble (Contents/Resources/python).
    nonisolated static func bundledPython() -> URL? {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("python", isDirectory: true) else { return nil }
        let binary = folder.appendingPathComponent("bin/python3")
        return FileManager.default.isExecutableFile(atPath: binary.path) ? folder : nil
    }

    /// IBM Warble's own Python, or the Mac's own for a build made without it.
    nonisolated static func python() -> URL? {
        var candidates: [String] = []
        if let folder = bundledPython() { candidates.append(folder.appendingPathComponent("bin/python3").path) }
        candidates += [
            "/Library/Developer/CommandLineTools/usr/bin/python3",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/python3",
            "/opt/homebrew/bin/python3",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// A copy of IBM Warble from a downloaded disk image carries macOS's
    /// "downloaded from the internet" mark on every file. You approve the app
    /// itself when you first open it, but its Python would be stopped too, so
    /// the mark is taken off that folder.
    nonisolated static func clearQuarantine(_ folder: URL) {
        let binary = folder.appendingPathComponent("bin/python3").path
        guard getxattr(binary, "com.apple.quarantine", nil, 0, 0, 0) >= 0 else { return }
        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-dr", "com.apple.quarantine", folder.path]
        xattr.standardOutput = FileHandle.nullDevice
        xattr.standardError = FileHandle.nullDevice
        do {
            try xattr.run()
            xattr.waitUntilExit()
        } catch {
            NSLog("IBM Warble couldn't clear the download mark on its Python: \(error.localizedDescription)")
        }
    }
}
