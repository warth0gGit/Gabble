import SwiftUI

/// The fixed band at the top of the IBM Warble window: icon, name, the Status
/// pill and the "IBM internal use only" label.
struct BrandHeader: View {
    @EnvironmentObject private var calls: CallController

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
            TimelineView(.periodic(from: .now, by: 1)) { context in
                statusPill(now: context.date)
            }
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

    /// A green dot when nothing is recording, red while recording. Recording
    /// starts by itself when a watched call app uses the microphone; click to
    /// start or stop one by hand (a meeting in the room, say).
    private func statusPill(now: Date) -> some View {
        let recording = calls.isRecording
        return Button {
            calls.toggleTranscribing()
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(recording ? WarbleColor.recording : WarbleColor.ready)
                    .frame(width: 9, height: 9)
                Text("Status")
                    .font(.plexCallout.weight(.medium))
                    .foregroundStyle(WarbleColor.text)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(WarbleColor.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(recording ? WarbleColor.recording : WarbleColor.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help(recording: recording, now: now))
        .accessibilityLabel(recording ? "Recording. Click to stop and save." : "Not recording. Click to record by hand.")
    }

    private func help(recording: Bool, now: Date) -> String {
        if recording {
            let seconds = max(0, Int(now.timeIntervalSince(calls.recordingStarted ?? now)))
            let time = String(format: "%02d:%02d", seconds / 60, seconds % 60)
            return "Recording \u{00B7} \(time). Click to stop and save. A call also stops by itself when it ends."
        }
        if case .asking(let app) = calls.state {
            return "A \(app) call started. Click to transcribe it."
        }
        return "Not recording. Warble picks up calls in Teams, Zoom and your other watched apps by itself. Click only to record something else, like a meeting in the room."
    }
}
