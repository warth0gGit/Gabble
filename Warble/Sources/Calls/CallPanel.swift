import AppKit
import SwiftUI

/// A small floating card in the top-right corner for calls: "Transcribe this
/// call?", the live card while a call is transcribed (who's talking, and
/// "Who's this?" for a new voice), the end-of-call steps, and "Transcript
/// saved". It can be clicked without taking focus away from the call, dragged
/// somewhere else (Warble remembers where), and shrunk to a small pill.
@MainActor
final class CallPanel {
    private let panel: NSPanel
    private let relay = SizeRelay()
    private var size = CGSize(width: 340, height: 120)
    private var placing = false
    private var moveObserver: NSObjectProtocol?

    private static let rightKey = "callPanelRightInset"
    private static let topKey = "callPanelTopInset"

    /// A borderless panel that can still take typing (for "Who's this?").
    private final class TypingPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        /// A double-click on the card (not in a text box).
        var onDoubleClick: (() -> Void)?

        // Done here, not as a SwiftUI gesture: a gesture on the card's
        // background would stop it being dragged.
        override func sendEvent(_ event: NSEvent) {
            if event.type == .leftMouseDown, event.clickCount == 2, let onDoubleClick, !inTextBox(event) {
                onDoubleClick()
            }
            super.sendEvent(event)
        }

        /// Double-clicking a word in a name box selects it; it never shrinks the card.
        private func inTextBox(_ event: NSEvent) -> Bool {
            guard let content = contentView else { return false }
            let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            var view = content.hitTest(point)
            while let current = view, current !== content {
                if current is NSText || current is NSTextField { return true }
                view = current.superview
            }
            return false
        }
    }

    init(controller: CallController) {
        panel = TypingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: CallPanelView(sizeRelay: relay).environmentObject(controller))
        // Warble sizes the panel to the card itself, pinned to its corner.
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        host.frame = NSRect(origin: .zero, size: size)
        panel.appearance = NSAppearance(named: .darkAqua)  // floating panels always stay dark
        panel.contentView = host
        relay.onChange = { [weak self] newSize in self?.resize(to: newSize) }
        // Double-click the card to minimize it to the pill (only during a call; click the pill to bring it back).
        (panel as? TypingPanel)?.onDoubleClick = { [weak controller] in
            guard let controller, controller.isRecording, !controller.panelMinimized else { return }
            controller.panelMinimized = true
        }
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rememberPosition() }
        }
    }

    func show() {
        place()
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }

    /// Lets the card take typing straight away (a name box just opened),
    /// without bringing Warble to the front.
    func takeKeyboard() {
        panel.makeKey()
    }

    /// Stops the card taking typing (after "Who's this?" is answered), so
    /// keys go back to the call app's window.
    func giveUpKeyboard() {
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    private func resize(to newSize: CGSize) {
        guard newSize.width > 1, newSize.height > 1, newSize != size else { return }
        size = newSize
        // Move the window after SwiftUI finishes its layout pass, never during it.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                self.place()
            }
        }
    }

    /// Keeps the card's top-right corner where it was (the screen's top-right
    /// corner unless you've dragged it), so it grows down and to the left.
    private func place() {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let frame = screen.visibleFrame
        let defaults = UserDefaults.standard
        let right = defaults.object(forKey: Self.rightKey) as? Double ?? 16
        let top = defaults.object(forKey: Self.topKey) as? Double ?? 12
        let x = min(max(frame.minX, frame.maxX - right - size.width), frame.maxX - size.width)
        let y = min(max(frame.minY, frame.maxY - top - size.height), frame.maxY - size.height)
        placing = true
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        placing = false
    }

    /// Remembers where you dragged the card.
    private func rememberPosition() {
        guard !placing, let screen = panel.screen ?? NSScreen.main else { return }
        let frame = screen.visibleFrame
        UserDefaults.standard.set(Double(frame.maxX - panel.frame.maxX), forKey: Self.rightKey)
        UserDefaults.standard.set(Double(frame.maxY - panel.frame.maxY), forKey: Self.topKey)
    }
}

/// Passes the card's size from SwiftUI to the panel.
@MainActor
final class SizeRelay {
    var onChange: ((CGSize) -> Void)?
}

enum CallPanelColor {
    static let amber = Color(red: 0xF5 / 255, green: 0xB8 / 255, blue: 0x4B / 255)
    static let red = Color(red: 0xFA / 255, green: 0x4D / 255, blue: 0x56 / 255)
}

/// A tooltip that shows after a third of a second (the Mac's own wait about
/// a second). Drawn inside the card, above or below the button.
struct QuickTip: ViewModifier {
    let text: String
    var above: Bool
    var edge: HorizontalAlignment
    @State private var hovering = false
    @State private var shown = false
    static let delay: Duration = .milliseconds(300)

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                hovering = inside
                guard inside else { return shown = false }
                Task { @MainActor in
                    try? await Task.sleep(for: Self.delay)
                    if hovering { withAnimation(.easeOut(duration: 0.1)) { shown = true } }
                }
            }
            .overlay(alignment: Alignment(horizontal: edge, vertical: above ? .top : .bottom)) {
                if shown {
                    Text(text)
                        .font(.plexCaption.weight(.medium))
                        .foregroundStyle(Color.black)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.96)))
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                        .alignmentGuide(above ? VerticalAlignment.top : VerticalAlignment.bottom) { d in
                            above ? d[.bottom] + 6 : d[.top] - 6
                        }
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
    }
}

extension View {
    func quickTip(_ text: String, above: Bool, edge: HorizontalAlignment) -> some View {
        modifier(QuickTip(text: text, above: above, edge: edge))
    }
}

struct CallPanelView: View {
    @EnvironmentObject private var calls: CallController
    let sizeRelay: SizeRelay
    @State private var whoName = ""
    @State private var fixName = ""
    @State private var confirmDiscard = false
    /// The pointer is over the card: "New call started" and "Discard" show along the bottom.
    @State private var cardHovered = false
    /// "Just what's said now" in the name box (two people under one name).
    @State private var fixJustNow = false
    @State private var hoveredChip: String?
    @FocusState private var fixFieldFocused: Bool
    @State private var newFolder = ""
    @State private var callName = ""

    var body: some View {
        Group {
            if showsMiniPill {
                miniPill.fixedSize()
            } else {
                card
                    .frame(width: 340)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .environment(\.colorScheme, .dark)
        // Text half-typed for one voice must never name the next one.
        .onChange(of: calls.askingWho?.speakerID) { _, _ in whoName = "" }
        // A discard question belongs to the call it was asked on.
        .onChange(of: calls.recordingStarted) { _, _ in confirmDiscard = false }
        .onChange(of: calls.isRecording) { _, _ in confirmDiscard = false }
        .onChange(of: calls.state == .idle) { _, idle in if idle { confirmDiscard = false } }
        .onChange(of: calls.fixing?.speakerID) { _, id in
            fixName = ""
            fixJustNow = false
            fixFieldFocused = id != nil
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            sizeRelay.onChange?(size)
        }
    }

    /// "Check who spoke" for the call on the card, until Done or Later.
    private var activeCheck: SpeakerCheck? {
        guard let check = calls.speakerCheck, !check.finished else { return nil }
        return check
    }

    private var showsMiniPill: Bool {
        calls.isRecording && calls.panelMinimized
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
            footer
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(WarbleColor.green.opacity(0.25), lineWidth: 1))
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.15)) { cardHovered = inside }
        }
    }

    // MARK: - Along the bottom, on hover

    /// What "Discard" means on the card now: during the call, stop and keep
    /// nothing; after Stop, throw the saved call away.
    private enum DiscardKind { case recording, saved }

    private var discardKind: DiscardKind? {
        switch calls.state {
        case .recording: return .recording
        case .saving, .saved, .filing: return .saved
        case .asking, .idle: return nil
        }
    }

    /// Only Stop sits at the top right (nothing that looks like the Mac's
    /// window buttons). Point at the card and "New call started" and
    /// "Discard" show along the bottom; "Discard" asks once first.
    @ViewBuilder
    private var footer: some View {
        if let kind = discardKind {
            if confirmDiscard {
                Divider()
                Text(kind == .recording
                     ? "Discard this recording? Nothing of it will be kept: no transcript, no note, no audio."
                     : "Discard this call? The transcript and audio go to the Trash, and it won't be filed or summarized.")
                    .font(.plexCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(kind == .recording ? "Keep recording" : "Keep it") { confirmDiscard = false }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Discard", role: .destructive) {
                        confirmDiscard = false
                        if kind == .recording { calls.discardRecording() } else { calls.discardSavedCall() }
                    }
                }
            } else if cardHovered {
                Divider()
                HStack(spacing: 8) {
                    if case .recording(let appName) = calls.state, appName != CallApp.manual.name {
                        footerButton("New call started", systemImage: "plus", color: WarbleColor.green,
                                     tip: "Split here and start a new transcript", tipEdge: .leading) {
                            calls.startNextCall()
                        }
                    }
                    Spacer(minLength: 4)
                    footerButton("Discard", systemImage: "trash", color: CallPanelColor.red,
                                 tip: kind == .recording ? "Stop and keep nothing" : "Throw this call away",
                                 tipEdge: .trailing) {
                        confirmDiscard = true
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private func footerButton(_ title: String, systemImage: String, color: Color, tip: String,
                              tipEdge: HorizontalAlignment, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.system(size: 10, weight: .semibold))
                Text(title).font(.plexCaption.weight(.medium))
            }
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .quickTip(tip, above: true, edge: tipEdge)
    }

    @ViewBuilder
    private var content: some View {
        if let error = calls.lastError, calls.state == .idle {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.plexCallout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            Button("OK") { calls.dismissError() }
        } else {
            switch calls.state {
            case .asking(let appName):
                HStack(spacing: 8) {
                    WaveformRibbon(level: 0, isActive: false, strands: 5).frame(width: 34, height: 18)
                    Text("Transcribe this \(shortName(appName)) call?").font(.plexHeadline)
                }
                Text("Warble will transcribe both sides on this Mac and save it to your Calls folder.")
                    .font(.plexCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Not now") { calls.declinePrompt() }
                    Spacer()
                    Button("Transcribe") { calls.acceptPrompt() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            case .recording(let appName):
                liveCard(appName: appName)
            case .saving:
                savingSteps
            case .saved(let url):
                if let check = activeCheck {
                    savedHeader
                    SpeakerCheckView(clips: calls.clips, check: check)
                } else {
                    savedCard(url: url)
                }
            case .filing:
                savedHeader
                if let check = activeCheck {
                    SpeakerCheckView(clips: calls.clips, check: check)
                } else {
                    filingChoice
                }
            case .idle:
                EmptyView()
            }
        }
    }

    // MARK: - During the call

    @ViewBuilder
    private func liveCard(appName: String) -> some View {
        HStack(spacing: 8) {
            PulsingDot()
            Text(appName == CallApp.manual.name ? "Transcribing" : "Transcribing \(shortName(appName)) call")
                .font(.plexHeadline)
                .lineLimit(1)
            Spacer(minLength: 4)
            ElapsedTime(since: calls.recordingStarted)
            Button {
                calls.stopRecording()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "stop.fill").font(.system(size: 7, weight: .bold))
                    Text("Stop").font(.plexCaption.weight(.medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .foregroundStyle(.primary)
                .background(Capsule().fill(WarbleColor.surface))
                .overlay(Capsule().strokeBorder(WarbleColor.line, lineWidth: 1))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .quickTip("Stop and save", above: false, edge: .trailing)
        }
        .zIndex(1)   // its tooltip shows over the names below
        // Everyone on the call. A wrong name? Click it and type or pick the
        // right one (the box opens at once). Someone who isn't there? Hover
        // their chip and click ✕.
        FlowLayout(spacing: 6) {
            ForEach(calls.liveSpeakers) { speaker in
                if speaker.isYou || speaker.id == "others" || speaker.isNew {
                    SpeakerChip(speaker: speaker)
                } else {
                    nameChip(speaker)
                }
            }
        }
        if let fix = calls.lastFix {
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(WarbleColor.glow)
                Text(fix.message).font(.plexCaption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Button("Undo") { calls.undoLastFix() }
                    .buttonStyle(.plain)
                    .font(.plexCaption.weight(.semibold))
                    .foregroundStyle(WarbleColor.glow)
                    .help("Put it back as it was")
            }
        }
        if !confirmDiscard, let guess = calls.newCallGuess {
            newCallRow(guess)
        }
        if let fixing = calls.fixing {
            fixBox(fixing)
        } else if let asking = calls.askingWho {
            whosThis(asking)
        }
    }

    /// Warble thinks a new call began: it splits there in 30 s unless you say it's the same call.
    @ViewBuilder
    private func newCallRow(_ guess: CallController.NewCallGuess) -> some View {
        Divider()
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("New call from \(guess.startedAt.formatted(date: .omitted, time: .shortened))?")
                    .font(.plexSubheadline.weight(.semibold))
                    .foregroundStyle(WarbleColor.glow)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = max(0, Int(CallController.newCallAnswerSeconds - context.date.timeIntervalSince(guess.shownAt)))
                    Text("Splitting it off in \(left) s")
                        .font(.plexCaption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Button("Same call") { calls.sameCall() }
                .help("It's still the same call: don't split it")
            Button("Split") { calls.splitAtNewCall() }
                .buttonStyle(.borderedProminent)
                .help("Save the last call up to there and carry on with the new one")
        }
    }

    /// A person's chip: click it to fix their name; hover for ✕ (not on this call).
    @ViewBuilder
    private func nameChip(_ speaker: CallController.LiveSpeaker) -> some View {
        let named = !speaker.name.hasPrefix("Speaker ") && speaker.name != CallController.analyzingLabel
        Button {
            calls.startFixing(speaker.id)
        } label: {
            SpeakerChip(speaker: speaker, isPending: calls.fixing?.speakerID == speaker.id)
        }
        .buttonStyle(.plain)
        .help(named ? "Wrong name? Click to fix it" : "Click to name them")
        .onHover { inside in
            if inside { hoveredChip = speaker.id } else if hoveredChip == speaker.id { hoveredChip = nil }
        }
        .overlay(alignment: .topTrailing) {
            if named && hoveredChip == speaker.id {
                Button {
                    hoveredChip = nil
                    calls.removeFromCall(speaker.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 15, height: 15)
                        .background(Circle().fill(WarbleColor.surface))
                        .overlay(Circle().strokeBorder(WarbleColor.line, lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .offset(x: 5, y: -5)
                .help("\(speaker.fullName ?? speaker.name) isn't on this call")
                .onHover { inside in if inside { hoveredChip = speaker.id } }
            }
        }
    }

    /// The name box for a chip you clicked: pick or type the right name.
    /// Everything that voice said on this call is relabelled.
    @ViewBuilder
    private func fixBox(_ fixing: CallController.FixingVoice) -> some View {
        Divider()
        HStack(alignment: .firstTextBaseline) {
            Text("Who's this?")
                .font(.plexSubheadline.weight(.semibold))
            Spacer()
            Text("shown as \(fixing.shownAs)")
                .font(.plexCaption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        if !fixing.suggestions.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(fixing.suggestions) { suggestion in
                    Button {
                        calls.fixName(with: suggestion, justNow: fixJustNow)
                    } label: {
                        Text(suggestion.joins == nil ? suggestion.name : "Same as \(suggestion.name)")
                            .font(.plexCaption.weight(.medium)).foregroundStyle(.primary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 8).fill(WarbleColor.surface))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(WarbleColor.line, lineWidth: 1))
                            .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .help(suggestion.reason)
                }
            }
        }
        TextField("Type the right name, then Return", text: $fixName)
            .textFieldStyle(.roundedBorder)
            .focused($fixFieldFocused)
            .onAppear { fixFieldFocused = true }
            .onSubmit { calls.fixName(fixName, justNow: fixJustNow) }
            .onExitCommand { calls.cancelFixing() }
        if fixing.isNamed {
            // Two people lumped under one name? Name just the latest turn.
            Picker("", selection: $fixJustNow) {
                Text("All their lines").tag(false)
                Text("Just what\u{2019}s said now").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .font(.plexCaption)
            .help("All their lines: everything this voice said becomes the new name. Just what's said now: only their latest turn, when two people were lumped together")
        }
        HStack {
            if fixing.isNamed {
                Button("Not on this call") { calls.removeFromCall(fixing.speakerID) }
                    .buttonStyle(.plain)
                    .font(.plexCaption)
                    .foregroundStyle(CallPanelColor.amber)
                    .help("Take \(fixing.shownAs) off this call; what they said is matched again to the people who are here")
            }
            Spacer()
            Button("Cancel") { calls.cancelFixing() }
                .buttonStyle(.plain)
                .font(.plexCaption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func whosThis(_ asking: CallController.UnknownVoice) -> some View {
        Divider()
        HStack(alignment: .firstTextBaseline) {
            Text("Who's this?")
                .font(.plexSubheadline.weight(.semibold))
                .foregroundStyle(CallPanelColor.amber)
            Spacer()
            // Make clear which voice this is about, so a later speaker isn't named by mistake.
            if calls.liveSpeakers.contains(where: { $0.isNew && $0.isSpeaking }) {
                Text("Talking now")
                    .font(.plexCaption.weight(.semibold))
                    .foregroundStyle(WarbleColor.glow)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(lastSpoke(asking.speakerID).capitalizedFirst)
                        .font(.plexCaption.weight(.semibold))
                        .foregroundStyle(CallPanelColor.amber)
                }
            }
        }
        // Updates as they talk, so it's always what they're saying now. Its
        // space is kept from the start so the buttons below don't move.
        Text(calls.askingWords.isEmpty ? " " : "\u{201C}\(calls.askingWords)\u{201D}")
            .font(.plexCaption)
            .italic()
            .foregroundStyle(.secondary)
            .lineLimit(4, reservesSpace: true)
            .truncationMode(.head)
        if !asking.suggestions.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(Array(asking.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                    Button {
                        whoName = ""
                        calls.choose(suggestion)
                        returnKeyboard()
                    } label: {
                        Text(suggestion.name).font(.plexCaption.weight(.medium)).foregroundStyle(.primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 8).fill(WarbleColor.surface))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(
                            index == 0 && suggestion.joins == nil ? WarbleColor.green.opacity(0.55) : WarbleColor.line,
                            lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .help(suggestion.reason)
                }
            }
        }
        TextField("Type a name, then Return", text: $whoName)
            .textFieldStyle(.roundedBorder)
            .onSubmit(saveName)
            .onExitCommand(perform: skipVoice)
            .onChange(of: whoName) { _, name in calls.answerTyping(hasText: !name.isEmpty) }
        Button("Later", action: skipVoice)
            .buttonStyle(.plain)
            .font(.plexCaption)
            .foregroundStyle(.secondary)
            .help("Name them after the call")
    }

    /// "last spoke 0:40 ago", or "hasn't spoken for a while".
    private func lastSpoke(_ id: String) -> String {
        guard let seconds = calls.secondsSinceHeard(id) else { return "last spoke a while ago" }
        if seconds < 5 { return "spoke just now" }
        return "last spoke \(ElapsedTime.format(seconds)) ago"
    }

    /// After you answer, the keyboard goes back to the call app.
    private func returnKeyboard() {
        calls.returnKeyboard()
    }

    private var miniPill: some View {
        Button {
            calls.panelMinimized = false
        } label: {
            HStack(spacing: 8) {
                PulsingDot()
                ElapsedTime(since: calls.recordingStarted)
                if calls.newCallGuess != nil {
                    Text("New call?")
                        .font(.plexCaption.weight(.semibold))
                        .foregroundStyle(WarbleColor.glow)
                } else if let asking = calls.askingWho {
                    // Pulses for ten seconds, then holds still: noticeable, not nagging.
                    TimelineView(.periodic(from: .now, by: 0.1)) { context in
                        let age = context.date.timeIntervalSince(asking.askedAt)
                        let pulse = age < 10 ? 0.4 + 0.6 * abs(cos(age * .pi / 1.4)) : 1
                        Circle().fill(CallPanelColor.amber).frame(width: 7, height: 7).opacity(pulse)
                    }
                    .frame(width: 7, height: 7)
                    Text("Who's this?")
                        .font(.plexCaption.weight(.semibold))
                        .foregroundStyle(CallPanelColor.amber)
                } else if let talking = calls.liveSpeakers.first(where: \.isSpeaking) {
                    Text(talking.name)
                        .font(.plexCaption)
                        .foregroundStyle(WarbleColor.glow)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.black))
            .overlay(Capsule().strokeBorder(WarbleColor.green.opacity(0.25), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(calls.askingWho != nil ? "Someone new is talking: click to name them" : "Show the full card")
    }

    // MARK: - After the call

    private struct Step: Identifiable {
        var id: String { title }
        var title: String
        var step: CallController.SavingStep?
    }

    private var steps: [Step] {
        var list: [Step] = []
        if calls.savingRereads { list.append(Step(title: "Re-reading the recording for accuracy", step: .rereading)) }
        list.append(Step(title: "Tidying up", step: .tidying))
        list.append(Step(title: "Saving to Obsidian", step: .saving))
        if calls.summaryWillFollow { list.append(Step(title: "Summary and actions (added in a minute or two)", step: nil)) }
        return list
    }

    @ViewBuilder
    private var savingSteps: some View {
        Text("Call ended. Saving the transcript").font(.plexHeadline)
        VStack(alignment: .leading, spacing: 7) {
            ForEach(steps) { item in
                HStack(spacing: 8) {
                    stepMark(for: item.step)
                        .frame(width: 14, height: 14)
                    Text(item.title)
                        .font(.plexCallout)
                        .foregroundStyle(item.step.map { isWaiting($0) } ?? true ? .secondary : .primary)
                }
            }
        }
    }

    @ViewBuilder
    private func stepMark(for step: CallController.SavingStep?) -> some View {
        if let step {
            if isDone(step) {
                ZStack {
                    Circle().fill(WarbleColor.green)
                    Image(systemName: "checkmark").font(.system(size: 7, weight: .heavy)).foregroundStyle(.black)
                }
            } else if step == calls.savingStep {
                ProgressView().controlSize(.mini)
            } else {
                Circle().strokeBorder(WarbleColor.line, lineWidth: 1.5)
            }
        } else {
            // The summary comes later, after the card has gone.
            Circle().strokeBorder(WarbleColor.line, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
        }
    }

    private func isDone(_ step: CallController.SavingStep) -> Bool {
        guard let current = calls.savingStep else { return true }
        return step < current
    }

    private func isWaiting(_ step: CallController.SavingStep) -> Bool {
        guard let current = calls.savingStep else { return false }
        return step > current
    }

    @ViewBuilder
    private var savedHeader: some View {
        Label("Transcript saved", systemImage: "checkmark.circle.fill")
            .font(.plexHeadline)
            .foregroundStyle(WarbleColor.green)
        if let stats = calls.savedStats {
            HStack(spacing: 12) {
                stat(stats.minutes, "min")
                stat(stats.speakers, stats.speakers == 1 ? "speaker" : "speakers")
                stat(stats.words, stats.words == 1 ? "word" : "words")
            }
        }
    }

    private func stat(_ value: Int, _ unit: String) -> some View {
        HStack(spacing: 3) {
            Text(value.formatted()).fontWeight(.semibold).foregroundStyle(.primary)
            Text(unit).foregroundStyle(.secondary)
        }
        .font(.plexCaption.monospacedDigit())
    }

    @ViewBuilder
    private func savedCard(url: URL) -> some View {
        savedHeader
        Text(url.lastPathComponent)
            .font(.plexCaption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        if let note = calls.filedNote {
            Text(note + (calls.savedStats?.summaryPending == true ? " Summary on its way." : ""))
                .font(.plexCaption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Change folder") { calls.changeFolder() }
            Spacer()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Open") { NSWorkspace.shared.open(url) }
                .buttonStyle(.borderedProminent)
        }
    }

    /// "Where should this call go?": Warble's best guesses, a box for a new
    /// folder, or leave it in Unfiled. The choice is remembered for next time.
    @ViewBuilder
    private var filingChoice: some View {
        Divider()
        TextField("Name this call (optional), e.g. Orchestrate sandbox review", text: $callName)
            .textFieldStyle(.roundedBorder)
            .onSubmit(applyCallName)
        Text("The date and time are added for you.")
            .font(.plexCaption2)
            .foregroundStyle(.secondary)
        Label("Where should this call go?", systemImage: "folder")
            .font(.plexHeadline)
        if let title = calls.transcript?.meeting?.title, !title.isEmpty {
            Text(title)
                .font(.plexCaption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        ForEach(calls.filingSuggestions, id: \.folder) { suggestion in
            Button {
                applyCallName()
                calls.file(into: suggestion.folder)
            } label: {
                HStack {
                    Image(systemName: suggestion.reason == "new folder" ? "folder.badge.plus" : "folder.fill")
                    Text(suggestion.folder).lineLimit(1)
                    Spacer()
                    Text(suggestion.reason).font(.plexCaption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
        }
        HStack {
            TextField("New folder, e.g. 1-1s/Sarah", text: $newFolder)
                .textFieldStyle(.roundedBorder)
                .onSubmit(fileInNewFolder)
            Button("File", action: fileInNewFolder)
                .disabled(newFolder.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        Button("Leave in Unfiled") { applyCallName(); calls.leaveUnfiled() }
            .buttonStyle(.plain)
            .font(.plexCaption)
            .foregroundStyle(.secondary)
    }

    private func fileInNewFolder() {
        let folder = newFolder.trimmingCharacters(in: .whitespaces)
        guard !folder.isEmpty else { return }
        applyCallName()
        calls.file(into: folder)
        newFolder = ""
    }

    private func applyCallName() {
        calls.renameCall(callName)
        callName = ""
    }

    private func saveName() {
        calls.nameVoice(whoName)
        whoName = ""
        returnKeyboard()
    }

    private func skipVoice() {
        whoName = ""
        calls.deferVoice()
    }

    private func shortName(_ name: String) -> String {
        name.replacingOccurrences(of: "Microsoft ", with: "").replacingOccurrences(of: "Google ", with: "")
    }
}

// MARK: - Pieces

/// A person's chip. It lights up green while they're talking. The voice
/// Warble is asking about is amber and dashed. A chip you just clicked is
/// outlined until Warble has caught up with who was talking.
struct SpeakerChip: View {
    var speaker: CallController.LiveSpeaker
    var isPending = false

    var body: some View {
        HStack(spacing: 5) {
            SpeakingBars(active: speaker.isSpeaking)
            Text(speaker.name)
                .font(.plexCaption)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
        .padding(.leading, 7)
        .padding(.trailing, 9)
        .foregroundStyle(textColor)
        .background(Capsule().fill(fill))
        .overlay(Capsule().strokeBorder(border, style: StrokeStyle(lineWidth: 1, dash: isWarning ? [3, 2] : [])))
        .overlay(Capsule().strokeBorder(WarbleColor.glow, lineWidth: 1.5).opacity(isPending ? 1 : 0))
        .animation(.easeOut(duration: 0.2), value: speaker.isSpeaking)
    }

    private var isWarning: Bool { speaker.isNew }
    private var accent: Color { isWarning ? CallPanelColor.amber : WarbleColor.glow }
    private var textColor: Color { speaker.isSpeaking || isWarning ? accent : WarbleColor.idle }
    private var fill: Color {
        speaker.isSpeaking ? (isWarning ? CallPanelColor.amber : WarbleColor.green).opacity(0.12) : WarbleColor.surface
    }
    private var border: Color {
        if isWarning { return CallPanelColor.amber.opacity(0.6) }
        return speaker.isSpeaking ? WarbleColor.green.opacity(0.6) : WarbleColor.line
    }
}

/// Three little bars that move while someone talks (at rest: short, middle one taller).
struct SpeakingBars: View {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !active || reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    Capsule()
                        .frame(width: 2, height: height(i, t))
                }
            }
            .frame(height: 12)
        }
        .opacity(active ? 1 : 0.5)
    }

    private func height(_ i: Int, _ t: TimeInterval) -> CGFloat {
        guard active else { return i == 1 ? 7 : 4 }
        if reduceMotion { return 8 }
        return 3 + 9 * abs(sin(t * 7 + Double(i) * 0.9))
    }
}

/// The green "transcribing" light.
struct PulsingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { context in
            let phase = reduceMotion ? 1 : (1 + cos(context.date.timeIntervalSinceReferenceDate * .pi)) / 2
            Circle()
                .fill(WarbleColor.green)
                .frame(width: 8, height: 8)
                .opacity(0.35 + 0.65 * phase)
                .shadow(color: WarbleColor.green.opacity(phase), radius: 4)
        }
        .frame(width: 8, height: 8)
    }
}

/// How long the call has been transcribed, e.g. "12:04".
struct ElapsedTime: View {
    var since: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Self.format(context.date.timeIntervalSince(since ?? context.date)))
                .font(.plexCaption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// Lays chips out in rows, wrapping onto the next row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(subviews, width: width)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var items: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if !row.items.isEmpty, needed > width {
                rows.append(row)
                row = Row(y: row.y + row.height + spacing)
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

extension String {
    /// "last spoke 0:40 ago" → "Last spoke 0:40 ago".
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
