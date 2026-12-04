import SwiftUI

/// IBM Warble's colours: IBM Carbon's Gray 100 theme with one IBM Blue accent,
/// which only appears when the app is doing something or there is something
/// to act on. (The names are kept from Warble's original green look, so
/// `green` is now the blue accent.)
enum WarbleColor {
    /// Carbon Gray 100 (#161616): window and pop-up backgrounds.
    static let background = Color(red: 0x16 / 255, green: 0x16 / 255, blue: 0x16 / 255)
    /// Carbon Gray 90 (#262626): cards and grouped settings.
    static let surface = Color(red: 0x26 / 255, green: 0x26 / 255, blue: 0x26 / 255)
    /// Carbon Gray 80 (#393939): hairline borders between surfaces.
    static let line = Color(red: 0x39 / 255, green: 0x39 / 255, blue: 0x39 / 255)
    /// The one accent colour: IBM Blue 50 (#4589FF), readable on Gray 100.
    static let green = Color(red: 0x45 / 255, green: 0x89 / 255, blue: 0xFF / 255)
    /// The bright centre of the waveform: IBM Blue 20 (#D0E2FF).
    static let glow = Color(red: 0xD0 / 255, green: 0xE2 / 255, blue: 0xFF / 255)
    /// Off states and hints: Carbon Gray 50 (#8D8D8D).
    static let idle = Color(red: 0x8D / 255, green: 0x8D / 255, blue: 0x8D / 255)
    /// Carbon Red 60 (#DA1E28): the "IBM internal use only" label.
    static let internalRed = Color(red: 0xDA / 255, green: 0x1E / 255, blue: 0x28 / 255)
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
    /// Applies IBM Warble's dark Carbon look, IBM Plex and the blue accent to a window or panel.
    func warbleTheme() -> some View {
        self
            .preferredColorScheme(.dark)
            .tint(WarbleColor.green)
            .font(.plexBody)
    }
}
