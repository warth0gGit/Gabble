import SwiftUI

/// The fixed band at the top of the IBM Warble window: icon, name, a live status pill
/// and the "IBM internal use only" label.
struct BrandHeader: View {
    @EnvironmentObject private var dictation: DictationController

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 38, height: 38)
                .accessibilityHidden(true)
            HStack(spacing: 6) {
                Text("IBM")
                    .font(.plex(22).weight(.semibold))
                Text("Warble")
                    .font(.plex(22).weight(.regular))
            }
            .foregroundStyle(WarbleColor.text)
            .accessibilityElement(children: .combine)
            Spacer()
            statusPill
            internalUseLabel
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(WarbleColor.background)
        .overlay(alignment: .bottom) {
            Rectangle().fill(WarbleColor.line).frame(height: 1)
        }
    }

    /// Every IBM Warble window says plainly that it's for IBMers only.
    private var internalUseLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill")
                .font(.system(size: 11, weight: .semibold))
            Text("IBM INTERNAL USE ONLY")
                .font(.plex(12).weight(.semibold))
                .tracking(0.8)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(WarbleColor.internalRed)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("IBM internal use only")
    }

    /// Click to start listening hands-free, click again to stop and type what you said,
    /// just like tapping the dictation key.
    private var statusPill: some View {
        let listening = dictation.phase == .listening
        return Button {
            dictation.toggleHandsFree()
        } label: {
            HStack(spacing: 8) {
                WaveformRibbon(level: dictation.level, isActive: listening, strands: 4)
                    .frame(width: 30, height: 16)
                Text(listening ? "Listening · click to stop" : "Ready · click to talk")
                    .font(.plexCallout.weight(.medium))
                    .foregroundStyle(listening ? WarbleColor.green : WarbleColor.idle)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(WarbleColor.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(listening ? WarbleColor.green.opacity(0.4) : WarbleColor.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(listening ? "Click to stop listening and type what you said" : "Click to start listening. Click again when you're done.")
        .accessibilityLabel(listening ? "Stop listening" : "Start listening")
    }
}
