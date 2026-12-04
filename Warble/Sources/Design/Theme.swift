import SwiftUI
import AppKit

/// IBM Warble's colours: IBM Carbon's Gray 100 theme in dark mode and its White
/// theme in light mode, with one IBM Blue accent that only appears when the app is
/// doing something or there is something to act on. (The names are kept from
/// Warble's original green look, so `green` is now the blue accent.)
enum WarbleColor {
    /// Window and pop-up backgrounds: Gray 100 (#161616) / White.
    static let background = adaptive(dark: 0x161616, light: 0xFFFFFF)
    /// Cards and grouped settings: Gray 90 (#262626) / Gray 10 (#F4F4F4).
    static let surface = adaptive(dark: 0x262626, light: 0xF4F4F4)
    /// Hairline borders between surfaces: Gray 80 (#393939) / Gray 20 (#E0E0E0).
    static let line = adaptive(dark: 0x393939, light: 0xE0E0E0)
    /// The one accent colour: Blue 50 (#4589FF) on dark, Blue 60 (#0F62FE) on light.
    static let green = adaptive(dark: 0x4589FF, light: 0x0F62FE)
    /// The bright centre of the waveform: Blue 20 (#D0E2FF) on dark, Blue 70 (#0043CE) on light.
    static let glow = adaptive(dark: 0xD0E2FF, light: 0x0043CE)
    /// Off states and hints: Gray 50 (#8D8D8D) / Gray 60 (#6F6F6F).
    static let idle = adaptive(dark: 0x8D8D8D, light: 0x6F6F6F)
    /// Main text: Gray 10 (#F4F4F4) / Gray 100 (#161616).
    static let text = adaptive(dark: 0xF4F4F4, light: 0x161616)
    /// Carbon Red 60 (#DA1E28): the "IBM internal use only" label, in both modes.
    static let internalRed = adaptive(dark: 0xDA1E28, light: 0xDA1E28)
    /// The Status dot while nothing is recording: Green 40 (#42BE65) / Green 50 (#24A148).
    static let ready = adaptive(dark: 0x42BE65, light: 0x24A148)
    /// The Status dot while recording: Red 50 (#FA4D56) / Red 60 (#DA1E28).
    static let recording = adaptive(dark: 0xFA4D56, light: 0xDA1E28)

    /// A colour that follows the window's light or dark appearance.
    private static func adaptive(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// Light, dark, or whatever the Mac is set to. Saved between launches.
enum AppearanceChoice: String, CaseIterable, Identifiable {
    case system, light, dark
    static let defaultsKey = "appearance"
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .system: "Match my Mac"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    static var saved: AppearanceChoice {
        AppearanceChoice(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system
    }

    /// Applies the choice to every IBM Warble window. The floating call
    /// panel sets its own dark look and ignores this.
    @MainActor
    func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// IBM Plex Sans, bundled with the app (SIL Open Font License, see
/// IBMPlexSans-OFL.txt). Sizes follow the macOS text styles they replace and
/// still scale with them.
extension Font {
    static let plexFamily = "IBM Plex Sans"

    static func plex(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(plexFamily, size: size, relativeTo: style)
    }

    static let plexBody = plex(13, relativeTo: .body)
    static let plexCallout = plex(12, relativeTo: .callout)
    static let plexCaption = plex(11, relativeTo: .caption)
    static let plexCaption2 = plex(10, relativeTo: .caption2)
    static let plexFootnote = plex(10, relativeTo: .footnote)
    static let plexSubheadline = plex(11, relativeTo: .subheadline)
    static let plexHeadline = plex(13, relativeTo: .headline).weight(.semibold)
    static let plexTitle3 = plex(15, relativeTo: .title3)
    static let plexTitle2 = plex(17, relativeTo: .title2)
}

extension View {
    /// Applies IBM Warble's Carbon look (light or dark), IBM Plex and the blue accent to a window or panel.
    func warbleTheme() -> some View {
        self
            .tint(WarbleColor.green)
            .font(.plexBody)
    }
}
