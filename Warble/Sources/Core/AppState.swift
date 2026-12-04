import Foundation
import SwiftUI

/// Speech engines for call transcripts. Both run entirely on this Mac.
enum RecognitionModel: String, CaseIterable, Identifiable {
    case appleOnDevice
    case parakeet

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleOnDevice: return "Apple on-device (built in)"
        case .parakeet: return "NVIDIA Parakeet (Hugging Face)"
        }
    }

    var summary: String {
        switch self {
        case .appleOnDevice:
            return "Built into macOS, with nothing to download."
        case .parakeet:
            return "Better with the names and jargon in Names & jargon, and re-reads each call recording when the call ends for a cleaner transcript. Downloads about 700 MB once."
        }
    }
}

/// Which English Apple's speech engine listens for. Your Mac's language decides
/// the default, but you can speak with a different accent from the one your Mac
/// is set to (e.g. a British voice on a Mac set to English (US)).
enum SpeechAccent: String, CaseIterable, Identifiable {
    case matchMac
    case british
    case american

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .matchMac: return "Same as my Mac"
        case .british: return "British English"
        case .american: return "American English"
        }
    }

    /// The locale handed to Apple's speech engine.
    var locale: Locale {
        switch self {
        case .matchMac: return .current
        case .british: return Locale(identifier: "en_GB")
        case .american: return Locale(identifier: "en_US")
        }
    }

    static let defaultsKey = "speechAccent"

    /// The saved choice. Readable from any thread, so the speech engines can use it.
    static func saved(in defaults: UserDefaults = .standard) -> SpeechAccent {
        SpeechAccent(rawValue: defaults.string(forKey: defaultsKey) ?? "") ?? .matchMac
    }
}

/// App-wide settings, saved automatically between launches.
@MainActor
final class AppState: ObservableObject {
    private let defaults: UserDefaults

    @Published var recognitionModel: RecognitionModel {
        didSet { defaults.set(recognitionModel.rawValue, forKey: Keys.recognitionModel) }
    }
    @Published var speechAccent: SpeechAccent {
        didSet { defaults.set(speechAccent.rawValue, forKey: SpeechAccent.defaultsKey) }
    }
    @Published var promptForCalls: Bool {
        didSet { defaults.set(promptForCalls, forKey: Keys.promptForCalls) }
    }
    /// The names of the call apps Warble watches (built-in ones and any you added).
    @Published var callApps: [String] {
        didSet { defaults.set(callApps, forKey: Keys.callApps) }
    }
    /// Where transcripts are saved: the "Call Transcripts" folder in your notes.
    @Published var masterFolderPath: String {
        didSet { defaults.set(masterFolderPath, forKey: Keys.masterFolderPath) }
    }

    static let defaultCallApps = ["Microsoft Teams", "Zoom", "Google Meet", "Webex", "Slack", "FaceTime"]

    static var defaultMasterFolder: String {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return documents.appendingPathComponent("Warble").path
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        Self.migrateSettingsFromGabble(into: defaults)
        recognitionModel = RecognitionModel(rawValue: defaults.string(forKey: Keys.recognitionModel) ?? "")
            ?? .appleOnDevice
        speechAccent = SpeechAccent.saved(in: defaults)
        promptForCalls = defaults.object(forKey: Keys.promptForCalls) as? Bool ?? true
        callApps = defaults.stringArray(forKey: Keys.callApps) ?? Self.defaultCallApps
        masterFolderPath = defaults.string(forKey: Keys.masterFolderPath) ?? Self.defaultMasterFolder
    }

    /// The app was renamed from Gabble to Warble, which changed where macOS keeps
    /// its settings. Copy the old settings across once.
    private static func migrateSettingsFromGabble(into defaults: UserDefaults) {
        guard defaults === UserDefaults.standard,
              !defaults.bool(forKey: "migratedFromGabble"),
              let old = UserDefaults(suiteName: "com.warth0g.gabble") else { return }
        let keys = ["recognitionModel", "promptForCalls", "callApps", "masterFolderPath", "systemAudioRequested"]
        for key in keys {
            if let value = old.object(forKey: key), defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: "migratedFromGabble")
    }

    private enum Keys {
        static let recognitionModel = "recognitionModel"
        static let promptForCalls = "promptForCalls"
        static let callApps = "callApps"
        static let masterFolderPath = "masterFolderPath"
    }
}
