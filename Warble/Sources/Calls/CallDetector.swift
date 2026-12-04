import AppKit
import CoreAudio
import Darwin

/// A call app that can be watched, with the bundle identifiers it runs under.
struct CallApp: Equatable {
    var name: String
    var bundlePrefixes: [String]
    /// Record everything this Mac plays rather than just this app's sound.
    /// FaceTime's calls are played by a system service (avconferenced), not
    /// by the FaceTime app, so its own sound is silent.
    var capturesAllSound = false
    /// Hear the Mac's sound with a Core Audio tap rather than ScreenCaptureKit
    /// (see SystemAudioTap), falling back to ScreenCaptureKit if it fails.
    var prefersTap = false

    /// A recording you started yourself from the menu bar, with no call app
    /// in use: your microphone, plus whatever this Mac plays.
    static let manual = CallApp(name: "Meeting", bundlePrefixes: [], capturesAllSound: true)

    /// The call apps Warble knows out of the box.
    static let builtIn: [CallApp] = [
        CallApp(name: "Microsoft Teams", bundlePrefixes: ["com.microsoft.teams"]),
        CallApp(name: "Zoom", bundlePrefixes: ["us.zoom."]),
        CallApp(name: "Google Meet", bundlePrefixes: ["com.google.chrome", "com.apple.safari", "company.thebrowser.browser",
                                                      "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.browser"]),
        CallApp(name: "Webex", bundlePrefixes: ["com.cisco.webex", "cisco-systems.spark", "com.webex."]),
        CallApp(name: "Slack", bundlePrefixes: ["com.tinyspeck.slackmacgap"]),
        // FaceTime (and iPhone calls on the Mac) take the microphone through
        // avconferenced, which may report no bundle ID (then it's known by
        // its process name).
        CallApp(name: "FaceTime", bundlePrefixes: ["com.apple.facetime", "com.apple.avconferenced",
                                                   "process:avconferenced"],
                capturesAllSound: true, prefersTap: true),
    ]

    /// Other call apps offered under Settings › Calls › + Add app. The bundle
    /// IDs are prefixes, so each covers the app's variants.
    static let suggested: [CallApp] = [
        CallApp(name: "Amazon Chime", bundlePrefixes: ["com.amazon.amazon-chime"]),
        CallApp(name: "Discord", bundlePrefixes: ["com.hnc.discord"]),
        CallApp(name: "GoTo Meeting", bundlePrefixes: ["com.logmein."]),
        CallApp(name: "RingCentral", bundlePrefixes: ["com.ringcentral."]),
    ]

    /// Where the apps you added are saved: a list of ["name", "bundleID"] pairs.
    static let customKey = "customCallApps"

    /// Apps you added yourself in Settings › Calls.
    static func custom(in defaults: UserDefaults = .standard) -> [CallApp] {
        let saved = defaults.array(forKey: customKey) as? [[String: String]] ?? []
        return saved.compactMap { item in
            guard let name = item["name"], let id = item["bundleID"], !name.isEmpty, !id.isEmpty else { return nil }
            return CallApp(name: name, bundlePrefixes: [id.lowercased()])
        }
    }

    /// Every app Warble can watch: the built-in ones and the ones you added.
    static var all: [CallApp] {
        builtIn + custom().filter { app in !builtIn.contains { $0.name == app.name } }
    }

    /// Saves an app you added, so Warble can watch it from now on.
    static func addCustom(name: String, bundleID: String, in defaults: UserDefaults = .standard) {
        var saved = defaults.array(forKey: customKey) as? [[String: String]] ?? []
        saved.removeAll { $0["name"] == name }
        saved.append(["name": name, "bundleID": bundleID.lowercased()])
        defaults.set(saved, forKey: customKey)
    }

    static func removeCustom(name: String, in defaults: UserDefaults = .standard) {
        var saved = defaults.array(forKey: customKey) as? [[String: String]] ?? []
        saved.removeAll { $0["name"] == name }
        defaults.set(saved, forKey: customKey)
    }

    static func matching(bundleID: String, enabledNames: [String]) -> CallApp? {
        let id = bundleID.lowercased()
        return all.first { app in
            enabledNames.contains(app.name) && app.bundlePrefixes.contains { id.hasPrefix($0) }
        }
    }
}

/// A process currently using the microphone.
struct MicUser: Equatable {
    var bundleID: String
    var pid: pid_t
}

/// Notices when a watched call app starts and stops using the microphone,
/// using Core Audio's per-process information (macOS 14.2 and later).
@MainActor
final class CallDetector {
    struct ActiveCall: Equatable {
        var app: CallApp
        var bundleID: String
        var pid: pid_t
    }

    var onCallStarted: ((ActiveCall) -> Void)?
    var onCallEnded: ((ActiveCall) -> Void)?
    /// Names of the apps to watch, from settings.
    var enabledApps: [String] = []

    private var timer: Timer?
    private(set) var current: ActiveCall?
    private var lastSeen: Date?
    /// How long the call app must let go of the microphone before the call
    /// counts as over, when the Mac's microphones just changed (AirPods put
    /// in, taken out or switching mode): long enough to ride that out.
    nonisolated static let deviceChangeGrace: TimeInterval = 5
    /// The same with no microphone change: going from one call straight into
    /// the next, Teams lets go of the microphone for only a moment, and with
    /// the 5 s wait the two calls ran together as one recording.
    nonisolated static let quickGrace: TimeInterval = 2
    /// A microphone change this recent counts as the reason for a gap.
    nonisolated static let deviceChangeWindow: TimeInterval = 8
    /// When the Mac's microphones last changed (the default one, or the list).
    private var lastDeviceChange: Date = .distantPast
    private var lastDevices: MicDevices?
    /// The call app's processes holding the microphone at the last check, for the call log.
    private var lastHolders: [MicUser] = []
    /// Told about the microphone changing hands mid-call, for the call log.
    var onNote: ((String) -> Void)?

    func start() {
        guard timer == nil else { return }
        // Twice a second, so the moment Teams lets go between two calls isn't missed.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let devices = MicDevices.current()
        if let last = lastDevices, last != devices {
            lastDeviceChange = Date()
            onNote?("microphones changed (default input \(devices.defaultInput) at \(Int(devices.rate)) Hz, \(devices.count) devices)")
        }
        lastDevices = devices
        update(users: Self.processesUsingMicrophone().filter { $0.pid != ownPID }, now: Date())
    }

    /// Notes that the Mac's microphones changed at `now` (used by tests).
    func microphonesChanged(at now: Date) { lastDeviceChange = now }

    /// How long a gap ends the call: short, unless the microphones just changed. Pure.
    nonisolated static func grace(sinceDeviceChange: TimeInterval) -> TimeInterval {
        sinceDeviceChange <= deviceChangeWindow ? deviceChangeGrace : quickGrace
    }

    /// One check: which apps are using the microphone at `now`. Separate from
    /// Core Audio so it can be tested.
    func update(users: [MicUser], now: Date) {
        let matches = users.compactMap { user -> ActiveCall? in
            guard let app = CallApp.matching(bundleID: user.bundleID, enabledNames: self.enabledApps) else { return nil }
            return ActiveCall(app: app, bundleID: user.bundleID, pid: user.pid)
        }
        if let call = current {
            let holders = users.filter { user in matches.contains { $0.pid == user.pid && $0.app == call.app } }
            if holders != lastHolders {
                let list = holders.map { "\($0.bundleID) (\($0.pid))" }.joined(separator: ", ")
                onNote?(holders.isEmpty ? "\(call.app.name) let go of the microphone" : "microphone held by \(list)")
                lastHolders = holders
            }
            if let same = matches.first(where: { $0.app == call.app }) {
                // Still on the call (its audio process may have changed).
                current = same
                lastSeen = now
            } else if call.app.capturesAllSound, !users.isEmpty {
                // FaceTime's microphone moves between macOS services that
                // aren't all recognisable as FaceTime: while anything still
                // has the microphone, the call goes on.
                lastSeen = now
            } else if let lastSeen,
                      now.timeIntervalSince(lastSeen) > Self.grace(sinceDeviceChange: now.timeIntervalSince(lastDeviceChange)) {
                // The call app let go of the microphone: the call is over.
                current = nil
                lastHolders = []
                onCallEnded?(call)
            }
        }
        // A new call: the first time a call app takes the microphone, including
        // straight after another call ends (or in another call app).
        if current == nil, let match = matches.first {
            current = match
            lastSeen = now
            lastHolders = users.filter { user in matches.contains { $0.pid == user.pid && $0.app == match.app } }
            onCallStarted?(match)
        }
    }

    /// The call app using the microphone right now, if any (for "Transcribe this call").
    var activeCall: ActiveCall? { current }

    // MARK: - Core Audio

    nonisolated static func processesUsingMicrophone() -> [MicUser] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }

        return ids.compactMap { id in
            guard uint32Property(id, kAudioProcessPropertyIsRunningInput) == 1 else { return nil }
            let pid = pid_t(bitPattern: uint32Property(id, kAudioProcessPropertyPID) ?? 0)
            var bundleID = stringProperty(id, kAudioProcessPropertyBundleID) ?? ""
            // System services (like FaceTime's avconferenced) may have no
            // bundle ID: go by their process name instead.
            if bundleID.isEmpty, let name = processName(pid) { bundleID = "process:" + name.lowercased() }
            guard !bundleID.isEmpty else { return nil }
            return MicUser(bundleID: bundleID, pid: pid)
        }
    }

    nonisolated private static func processName(_ pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(cString: buffer)
        return path.isEmpty ? nil : URL(fileURLWithPath: path).lastPathComponent
    }

    nonisolated private static func uint32Property(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    nonisolated private static func stringProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

/// The Mac's microphones: the default one and how many audio devices there
/// are. A change means AirPods were put in, taken out or switched.
struct MicDevices: Equatable {
    var defaultInput: AudioObjectID
    var count: Int
    var rate: Float64

    static func current() -> MicDevices {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        if AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device) != noErr { device = 0 }
        address.mSelector = kAudioHardwarePropertyDevices
        var listSize: UInt32 = 0
        if AudioObjectGetPropertyDataSize(system, &address, 0, nil, &listSize) != noErr { listSize = 0 }
        // AirPods switching to their call mode changes the rate, not the device.
        var rate: Float64 = 0
        if device != 0 {
            var rateAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                                         mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
            var rateSize = UInt32(MemoryLayout<Float64>.size)
            if AudioObjectGetPropertyData(device, &rateAddress, 0, nil, &rateSize, &rate) != noErr { rate = 0 }
        }
        return MicDevices(defaultInput: device, count: Int(listSize) / MemoryLayout<AudioObjectID>.size, rate: rate)
    }
}
