import AppKit
import Combine
import Foundation

/// Runs call transcription: notices a call, asks "Transcribe this call?",
/// records and transcribes both sides, and saves the transcript when the call ends.
@MainActor
final class CallController: ObservableObject {
    enum State: Equatable {
        case idle
        case asking(appName: String)
        case recording(appName: String)
        case saving
        case saved(URL)
        /// Saved in Unfiled; asking where it should go.
        case filing(URL)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var transcript: CallTranscript?
    @Published private(set) var liveMe = ""
    @Published private(set) var liveOthers = ""
    @Published private(set) var recordingStarted: Date?
    @Published private(set) var lastError: String?
    /// Where the last call was filed and why, e.g. "Filed in 1-1s/Sarah (same person)".
    @Published private(set) var filedNote: String?
    /// Folders to offer when asking where a call should go.
    @Published private(set) var filingSuggestions: [FilingSuggestion] = []

    /// A person on the call, for the live speaker chips.
    struct LiveSpeaker: Identifiable, Equatable {
        var id: String
        var name: String
        var isYou = false
        /// The voice Warble is asking about ("Who's this?").
        var isNew = false
        var isSpeaking = false
        /// The full name behind the chip's short one ("Jordan Smith").
        var fullName: String? = nil
        /// Warble is guessing: shown as "Jordan?".
        var isTentative = false
        /// Voices that sound different but share this name ("Jordan ×2"); 1 normally.
        var shared = 1
    }
    /// You, then everyone heard on the other side, with who's talking now.
    @Published private(set) var liveSpeakers: [LiveSpeaker] = []
    /// The live card shrunk to a small pill.
    @Published var panelMinimized = false

    /// The steps shown while a finished call is saved.
    enum SavingStep: Int, Comparable {
        case rereading, tidying, saving
        static func < (a: SavingStep, b: SavingStep) -> Bool { a.rawValue < b.rawValue }
    }
    @Published private(set) var savingStep: SavingStep?
    @Published private(set) var savingRereads = false
    @Published private(set) var summaryWillFollow = false

    /// What the "Transcript saved" card shows.
    struct SavedStats: Equatable {
        var minutes: Int
        var speakers: Int
        var words: Int
        var summaryPending: Bool
    }
    @Published private(set) var savedStats: SavedStats?
    private var meterTask: Task<Void, Never>?
    /// The call whose save the card is showing, if any.
    private var savingCall: UUID?
    /// A call that started while the last one was still being stopped.
    private var queuedCall: CallDetector.ActiveCall?
    /// Remembers where calls go, so it can file them without asking.
    let filing = FilingStore()
    /// Calls whose summary is Apple's draft, waiting for Claude.
    let summaryQueue = SummaryQueue()
    private let calendar = CalendarLookup()
    private var meeting: MeetingInfo?
    /// The saved call waiting to be filed (or re-filed).
    private var lastSaved: (url: URL, transcript: CallTranscript, features: CallFeatures)?
    /// The last saved call's recordings folder, and the voice recordings
    /// Warble learned from it, for "Discard" on the saved card.
    private var lastSavedLeftovers: (recordings: URL, learned: [UUID])?
    /// "Discard" pressed while this save (its token) was still running.
    private var discardWhileSaving: UUID?

    /// A voice Warble doesn't know yet, waiting for "Who is talking?".
    struct UnknownVoice: Equatable {
        var speakerID: String
        /// A name said around when they started talking ("Thanks, Matt"), offered as a suggestion.
        var hint: String? = nil
        /// One-tap answers, best first (see `NameSuggestion.build`).
        var suggestions: [NameSuggestion] = []
        /// When Warble started asking, so the pill only pulses for a moment.
        var askedAt = Date()
        /// You asked for it (+ New, "not them", Undo): not put away for a while.
        var byYou = false
    }
    @Published private(set) var askingWho: UnknownVoice? {
        didSet {
            guard oldValue?.speakerID != askingWho?.speakerID else { return }
            // A card closed or changed: a new one mustn't appear under the
            // pointer straight away, and typing state belongs to the old one.
            if oldValue != nil { lastCardClosed = Date() }
            lastAnswerTyping = nil
            answerHasText = false
        }
    }
    private var lastCardClosed = Date.distantPast
    /// Voices whose card was put away, and when, so a quick "yeah" doesn't reopen it.
    private var parkedAt: [String: Date] = [:]
    /// How sure Warble is of each voice's name on this call. A `.tentative`
    /// name shows as "Jordan?" and is never learned until you confirm it.
    @Published private(set) var nameConfidence: [String: NameConfidence] = [:]
    /// The last name you gave on this call, so it can be undone (and what
    /// Warble learned from it taken back out) until you name someone else.
    struct Naming: Equatable {
        var id = UUID()
        var voiceIDs: [String]
        var name: String
        var previousNames: [String: String]
        var previousConfidence: [String: NameConfidence]
        /// The voice recording Warble learned from this naming, once saved.
        var learned: UUID?
    }
    @Published private(set) var lastNaming: Naming?
    /// The chip whose name you're fixing: click a name and its box opens at once.
    struct FixingVoice: Equatable {
        var speakerID: String
        /// What the chip says now ("Nishant", "Speaker 3").
        var shownAs: String
        /// Whether the chip has a name to take away ("Not on this call").
        var isNamed: Bool
        /// One-tap answers, best first, filled in a moment after it opens.
        var suggestions: [NameSuggestion] = []
    }
    @Published private(set) var fixing: FixingVoice?
    /// The last name you fixed or took off, so it can be undone.
    struct NameFix: Equatable {
        var id = UUID()
        /// The name the chip had ("Nishant").
        var oldName: String
        /// The right name, or nil when you said they're not on the call.
        var newName: String?
        var voiceIDs: [String]
        var previousNames: [String: String]
        var previousConfidence: [String: NameConfidence]
        var previousCheckedAt: [String: TimeInterval]
        var previouslySkipped: Set<String>
        var previouslyDeferred: Set<String>
        var blockedBefore: Set<String>
        /// What the card says, e.g. "Now Tarun" or "Nishant removed".
        var message: String {
            newName.map { "\(oldName) is now \($0)" } ?? "\(oldName) removed from this call"
        }
    }
    @Published private(set) var lastFix: NameFix?
    /// How long Undo shows after a fix.
    static let fixUndoSeconds: TimeInterval = 30
    private var fixUndoTimer: Task<Void, Never>?
    /// Names you said are wrong on this call (lowercased). Warble doesn't put
    /// them on anyone again during the call or when it's saved, unless you
    /// give that name yourself.
    private(set) var blockedNames: Set<String> = []
    /// What Warble learned from names you gave on this call, by name
    /// (lowercased), so a name corrected after the call can be taken back out.
    private var liveLearned: [String: [UUID]] = [:]
    /// The app the call is in, to hand the keyboard back to.
    private var callApp: CallApp?
    /// Namings undone before Warble finished learning from them.
    private var undoneNamings: Set<UUID> = []
    /// Voices you said to ask about after the call instead.
    @Published private(set) var deferredVoices: Set<String> = []
    /// "Don't ask during this call."
    @Published private(set) var askingPaused = false
    /// Turns an unanswered "Who's this?" into "ask me after the call".
    private var askTimeout: Task<Void, Never>?
    /// How long "Who's this?" waits for an answer before moving on.
    static let askTimeoutSeconds: TimeInterval = 60
    /// Voices Warble has learned, kept between calls.
    let voices = VoiceprintStore()
    /// Every saved call, for the Transcripts and People tabs.
    let library = CallLibrary()
    /// Every stretch of the other side's speech this call, checked so people
    /// the voice engine lumped together are told apart (see VoiceSplitter).
    private var splitter = VoiceSplitter()
    private var voiceSegments: [VoiceSegment] { splitter.segments }
    private var namesThisCall: [String: String] = [:]
    private var skippedVoices: Set<String> = []
    /// Voices already compared with the people Warble knows (matched or not).
    private var voicesChecked: Set<String> = []
    private var voicesBeingChecked: Set<String> = []
    /// How much each voice had said when it was last compared.
    private var checkedAtTalk: [String: TimeInterval] = [:]
    /// The sure names on the call ("voice=name") when each voice was last checked.
    private var namedAtCheck: [String: Set<String>] = [:]
    /// Who on file each unnamed voice sounded a bit like at its last check,
    /// so "Who's this?" can wait for a recheck that may well name it.
    private var checkCandidates: [String: [(name: String, distance: Float)]] = [:]
    /// What the live voice checks decided, and what you did, in order, saved
    /// with the call's voice log so a real call can be replayed.
    private var decisions: [VoiceLog.Decision] = []
    /// Voices already logged as waiting at their current check, so "wait" is logged once per check.
    private var loggedWaits: Set<String> = []
    /// A voice nobody recognised is compared again once it has said this
    /// much: five seconds of someone is often too little to know them by,
    /// and each extra stretch of speech makes them easier to tell apart
    /// (measured: about 80% of people known at 5 s, 94% at 15 s; see docs).
    private static let recheckAfter: [TimeInterval] = [8, 12, 20, 30, 45, 60, 90]
    /// How long someone must talk before Warble checks and asks who they
    /// are: once they're on show, not before (until then they may yet turn
    /// out to be someone already on the call; see VoiceSplitter).
    private let askAfterSeconds: TimeInterval = VoiceSplitter.onShowSeconds

    var isRecording: Bool {
        if case .recording = state { return true }
        return false
    }

    private let appState: AppState
    private let lexicon: LexiconStore
    private let detector = CallDetector()
    private var recorder: CallRecorder?
    private var pendingCall: CallDetector.ActiveCall?
    private var panel: CallPanel?
    private var hideTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    init(appState: AppState, lexicon: LexiconStore) {
        self.appState = appState
        self.lexicon = lexicon

        detector.onCallStarted = { [weak self] call in self?.callStarted(call) }
        detector.onCallEnded = { [weak self] call in self?.callEnded(call) }
        detector.onNote = { [weak self] text in
            self?.recorder?.log.note(text)
            self?.noteMicrophone(text)
        }

        appState.$callApps
            .combineLatest(appState.$promptForCalls)
            .receive(on: RunLoop.main)
            .sink { [weak self] apps, enabled in
                guard let self else { return }
                self.detector.enabledApps = apps
                if enabled { self.detector.start() } else { self.detector.stop() }
            }
            .store(in: &cancellables)

        $state
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updatePanel() }
            .store(in: &cancellables)
        $askingWho
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // A shrunk card stays shrunk: the pill says "Who's this?" instead.
                self?.updatePanel()
            }
            .store(in: &cancellables)
        CallNotifier.shared.activate()

        summaryQueue.callsFolder = { [weak self] in
            self?.callsFolder ?? URL(fileURLWithPath: NSTemporaryDirectory())
        }
        summaryQueue.onReplaced = { [weak self] entry, summary in self?.summaryReplaced(entry, summary) }
    }

    /// Too busy for Warble to ask Claude about older calls.
    var isBusyForSummaries: Bool {
        switch state {
        case .recording, .saving: return true
        default: return false
        }
    }

    // MARK: - Detector events

    private func callStarted(_ call: CallDetector.ActiveCall) {
        // Back-to-back calls: the last call may still be saving or waiting to be
        // filed. The last one finishes saving in the background (and stays in
        // Unfiled if it was waiting to be filed) while this one is recorded.
        if isRecording {
            // The call being recorded has just ended in the same moment; start
            // on this one as soon as that recording has stopped.
            queuedCall = call
            return
        }
        guard state == .idle || state == .saving || isSavedState else { return }
        hideTask?.cancel()
        lastError = nil
        savingCall = nil
        // Straight on from a call Warble was transcribing (one you didn't stop
        // yourself): you're hopping from call to call, so keep transcribing
        // rather than ask, and nothing of the new call is missed.
        if Self.carriesOn(after: lastCallEnded, now: Date(), stillSaving: state == .saving) {
            lastCallEnded = nil
            pendingCall = nil
            Task { await startRecording(app: call.app, carriedOn: true) }
            return
        }
        pendingCall = call
        state = .asking(appName: call.app.name)
    }

    /// How a transcribed call last ended, for telling a hop to the next call.
    struct CallEnding: Equatable {
        var at: Date
        /// You pressed Stop: a call starting after that is asked about as usual.
        var byYou: Bool
    }
    private var lastCallEnded: CallEnding?
    /// A call starting within this long of a transcribed one ending follows straight on from it.
    nonisolated static let hopSeconds: TimeInterval = 90

    /// Whether a call starting `now` carries straight on from the last one. Pure, unit tested.
    /// `stillSaving`: the last call is still being saved, so this one was
    /// joined straight after it, however long saving takes.
    nonisolated static func carriesOn(after ending: CallEnding?, now: Date, stillSaving: Bool = false) -> Bool {
        guard let ending, !ending.byYou else { return false }
        return stillSaving || now.timeIntervalSince(ending.at) <= hopSeconds
    }

    private func callEnded(_ call: CallDetector.ActiveCall) {
        switch state {
        case .recording:
            // One you started yourself keeps going until you stop it.
            guard callApp != CallApp.manual else { return }
            recorder?.log.note("\(call.app.name) let go of the microphone (\(call.bundleID)): saving")
            Task { await stopAndSave(byYou: false) }
        case .asking:
            pendingCall = nil
            state = .idle
        default:
            break
        }
    }

    private var isSavedState: Bool {
        switch state {
        case .saved, .filing: return true
        default: return false
        }
    }

    // MARK: - User actions

    func acceptPrompt() {
        guard let call = pendingCall else { return }
        Task { await startRecording(app: call.app) }
    }

    func declinePrompt() {
        pendingCall = nil
        state = .idle
    }

    func stopRecording() {
        Task { await stopAndSave(byYou: true) }
    }

    /// "Discard": stops recording and keeps nothing of the call: no
    /// transcript, no note, no audio. For a recording started by mistake,
    /// or a call you'd rather not keep.
    func discardRecording() {
        guard isRecording, let recorder else { return }
        recorder.log.note("discarded: nothing of this call is kept")
        // Nor what Warble learned from voices you named on it.
        for label in Set(liveLearned.values.flatMap { $0 }) { voices.unlearn(label) }
        liveLearned = [:]
        recorder.onVoices = nil
        recorder.onUpdate = nil
        self.recorder = nil
        stopSpeakerMeter()
        askTimeout?.cancel()
        askingWho = nil
        fixing = nil
        lastFix = nil
        fixUndoTimer?.cancel()
        newCallGuess = nil
        newCallTimer?.cancel()
        pendingMove = nil
        if let handoff = currentHandoff { carried[handoff.id] = nil }
        currentHandoff = nil
        pendingHandoff = nil
        startAfterHandoff = nil
        queuedCall = nil
        // You ended it: a call starting next is asked about as usual.
        lastCallEnded = CallEnding(at: Date(), byYou: true)
        meeting = nil
        recordingStarted = nil
        transcript = nil
        liveMe = ""
        liveOthers = ""
        panelMinimized = false
        state = .idle
        let folder = recorder.folder
        Task {
            _ = await recorder.stop()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// "Discard" after Stop, on the saving, "Check who spoke", filing or
    /// saved card: the call's transcript and recordings go to the Trash
    /// (so it can still be got back), it isn't filed or summarised, and
    /// what Warble learned from its voices is taken back out.
    func discardSavedCall() {
        switch state {
        case .saving:
            guard let token = savingCall else { return }
            // The save is mid-way; it sees this at its next step and keeps nothing.
            discardWhileSaving = token
            savingCall = nil
            savingStep = nil
            state = .idle
            updatePanel()
        case .saved, .filing:
            guard let saved = lastSaved else { return }
            hideTask?.cancel()
            heldSummaryTask?.cancel()
            heldSummaryTask = nil
            heldSummary = nil
            checkChangedAfterSummary = false
            speakerCheck = nil
            let leftovers = lastSavedLeftovers
            lastSaved = nil
            lastSavedLeftovers = nil
            transcript = nil
            savedStats = nil
            state = .idle
            throwAway(recordings: leftovers?.recordings, note: saved.url, learned: leftovers?.learned ?? [], log: nil)
            updatePanel()
        default:
            break
        }
    }

    /// Moves a discarded call's note and recordings to the Trash and takes
    /// back out what Warble learned from it.
    private func throwAway(recordings: URL?, note: URL?, learned: [UUID], log: CallLog?) {
        log?.note("discarded after Stop: transcript and recordings moved to the Trash")
        for label in Set(learned) { voices.unlearn(label) }
        // The note may have been filed somewhere else since it was saved.
        if let note, let current = locate(note) {
            try? FileManager.default.trashItem(at: current, resultingItemURL: nil)
        }
        if let recordings { try? FileManager.default.trashItem(at: recordings, resultingItemURL: nil) }
    }

    /// "Next call": you've moved on to another call without Warble noticing
    /// (for example you joined the next meeting before leaving this one).
    /// This call is saved in the background and a new one starts now.
    /// Warble looks back from the press for where the new call really began
    /// (see `CallSwitch`) and moves everything after that into it.
    func startNextCall() {
        guard isRecording, let app = callApp else { return }
        recorder?.log.note("New call started pressed: saving this call, starting a new one")
        let handoff = Handoff(pressedAt: Date())
        pendingHandoff = handoff
        startAfterHandoff = app
        Task { await stopAndSave(byYou: true, handoff: handoff) }
    }
    /// The call to start as soon as the one being stopped has let go of the card.
    private var startAfterHandoff: CallApp?

    /// A press of "New call started".
    struct Handoff: Equatable {
        var id = UUID()
        var pressedAt: Date
        /// Where the new call began, when Warble noticed it by itself.
        var switchedAt: Date? = nil
        var reason = ""
    }

    // MARK: - Noticing a new call by itself

    /// A new call Warble thinks began during this recording: the card asks
    /// "New call from 10:02?" and splits there unless you say "Same call".
    struct NewCallGuess: Equatable {
        var id = UUID()
        /// When the new call began.
        var startedAt: Date
        /// The same, in seconds into this recording.
        var at: TimeInterval
        var reason: String
        var shownAt = Date()
    }
    @Published private(set) var newCallGuess: NewCallGuess?
    /// How long the card waits for "Same call" before splitting.
    static let newCallAnswerSeconds: TimeInterval = 30
    private var newCallTimer: Task<Void, Never>?
    /// You said "Same call": switches at or before this (seconds into the call) aren't offered again.
    private var sameCallUpTo: TimeInterval = 0
    private var lastNewCallCheck = Date.distantPast

    /// Every few seconds: has a new call begun (see `CallSwitch.newCall`)?
    private func checkForNewCall() {
        guard isRecording, newCallGuess == nil, callApp != CallApp.manual, startAfterHandoff == nil,
              let started = recorder?.transcript.started,
              Date().timeIntervalSince(lastNewCallCheck) >= 5 else { return }
        lastNewCallCheck = Date()
        let mic = micMoments.map { CallSwitch.MicMoment(at: $0.at.timeIntervalSince(started), strength: $0.strength) }
        guard let cut = CallSwitch.newCall(lines: transcript?.segments ?? [], voices: voiceSegments, mic: mic,
                                           notBefore: sameCallUpTo) else { return }
        let guess = NewCallGuess(startedAt: started.addingTimeInterval(cut.at), at: cut.at, reason: cut.reason)
        newCallGuess = guess
        logDecision("new-call", voice: "", distance: Float(cut.score))
        recorder?.log.note(String(format: "a new call seems to have begun at %.0f s (%@); asking", cut.at, cut.reason))
        newCallTimer?.cancel()
        newCallTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.newCallAnswerSeconds))
            guard !Task.isCancelled, let self, self.newCallGuess?.id == guess.id else { return }
            self.splitAtNewCall()
        }
    }

    /// "Split" (or no answer): the call is saved up to where the new one
    /// began, and the new one carries on from there.
    func splitAtNewCall() {
        guard let guess = newCallGuess, isRecording, let app = callApp else { return }
        newCallGuess = nil
        newCallTimer?.cancel()
        recorder?.log.note(String(format: "splitting at %.0f s: a new call", guess.at))
        let handoff = Handoff(pressedAt: Date(), switchedAt: guess.startedAt, reason: "noticed during the call: " + guess.reason)
        pendingHandoff = handoff
        startAfterHandoff = app
        Task { await stopAndSave(byYou: true, handoff: handoff) }
    }

    /// "Same call": nothing is split, and that switch isn't offered again.
    func sameCall() {
        guard let guess = newCallGuess else { return }
        newCallGuess = nil
        newCallTimer?.cancel()
        sameCallUpTo = guess.at + 1
        logDecision("same-call", voice: "")
        recorder?.log.note(String(format: "you said it's the same call (switch at %.0f s)", guess.at))
    }
    /// The press waiting for its new call to start.
    private var pendingHandoff: Handoff?
    /// The press that started the call being transcribed now, if one did.
    private var currentHandoff: Handoff?
    /// What each press's last call heard after the switch, for its new call.
    private var carried: [UUID: CallSwitch.CarriedStart] = [:]
    /// When the microphone changed hands on this call.
    private var micMoments: [(at: Date, strength: Double)] = []

    /// What this call heard between the switch and the press, for the new
    /// call to begin with: the lines, the voices (as "before-S2", with their
    /// names and how they sounded) and the audio, cut from this call's
    /// recordings into files of their own next to them.
    nonisolated static func carry(lines: [CallTranscript.Segment], started: Date,
                                  recordings: [CallRetranscriber.Recording], voices: [VoiceSegment],
                                  names: [String: String], prints: [String: [Float]],
                                  from at: TimeInterval, to end: TimeInterval, reason: String) async -> CallSwitch.CarriedStart {
        let moved = lines.filter {
            let middle = CallSwitch.middle(of: $0)
            return middle >= at && middle < end + 0.5
        }.map { CallSwitch.shifted($0, by: -at) }
        let heard = CallSwitch.voices(voices, from: at, to: end).map { segment -> VoiceSegment in
            var s = segment
            s.speakerID = CallSwitch.carriedPrefix + segment.speakerID
            s.engineID = nil
            return s
        }
        var carriedNames: [String: String] = [:]
        var carriedPrints: [String: [Float]] = [:]
        for id in Set(heard.map(\.speakerID)) {
            let original = String(id.dropFirst(CallSwitch.carriedPrefix.count))
            carriedNames[id] = names[original]
            carriedPrints[id] = prints[original]
        }
        var audio: [CallRetranscriber.Recording] = []
        for recording in recordings {
            let from = at - recording.startOffset
            let to = end - recording.startOffset
            guard to > 0 else { continue }
            let name = recording.file.deletingPathExtension().lastPathComponent + "-after-switch.caf"
            let destination = recording.file.deletingLastPathComponent().appendingPathComponent(name)
            try? FileManager.default.removeItem(at: destination)
            guard CallSwitch.copyAudio(recording.file, from: max(0, from), to: to, into: destination) else { continue }
            audio.append(CallRetranscriber.Recording(file: destination, speaker: recording.speaker, startOffset: max(0, -from)))
        }
        return CallSwitch.CarriedStart(startsAt: started.addingTimeInterval(at), lines: moved, recordings: audio,
                                       voices: heard, names: carriedNames, prints: carriedPrints, reason: reason)
    }

    /// Keeps the call app letting go of the microphone, or the Mac's
    /// microphones changing, as clues to where a call ended.
    private func noteMicrophone(_ note: String) {
        guard isRecording else { return }
        let strength = note.contains("let go of the microphone") ? CallSwitch.MicMoment.letGo : CallSwitch.MicMoment.changed
        micMoments.append((Date(), strength))
    }

    /// Starts transcribing the call app that's using the microphone now, from
    /// the menu bar, in case Warble didn't ask (for example a call that
    /// followed straight on from another).
    func transcribeActiveCall() {
        guard !isRecording, let call = detector.activeCall else { return }
        pendingCall = nil
        Task { await startRecording(app: call.app) }
    }

    /// The menu bar icon's click: stop if Warble is transcribing; otherwise
    /// transcribe the call being asked about or the call app in use, or, with
    /// no call going, your microphone plus whatever this Mac plays (a meeting
    /// in the room, or a call in an app Warble doesn't watch).
    func toggleTranscribing() {
        if isRecording {
            stopRecording()
        } else if case .asking = state, pendingCall != nil {
            acceptPrompt()
        } else if let call = detector.activeCall {
            pendingCall = nil
            Task { await startRecording(app: call.app) }
        } else {
            pendingCall = nil
            Task { await startRecording(app: .manual) }
        }
    }

    /// Whether "Transcribe this call" makes sense right now.
    var canTranscribeActiveCall: Bool {
        !isRecording && detector.activeCall != nil
    }

    func startRecording(app: CallApp, carriedOn: Bool = false) async {
        guard !isRecording else { return }
        lastError = nil
        savingCall = nil
        queuedCall = nil
        let recorder = CallRecorder(app: app, recordingsFolder: Self.recordingsFolder)
        recorder.onUpdate = { [weak self] transcript, me, others in
            self?.transcript = transcript
            self?.liveMe = me
            self?.liveOthers = others
        }
        recorder.onVoices = { [weak self] segments in self?.heard(segments) }
        splitter = VoiceSplitter()
        // A new call: the last call's check closes as if you pressed Later,
        // and its summary (if still waiting) is written now.
        if speakerCheck?.finished == false { closeCheck(confirmed: false) }
        if heldSummary != nil {
            releaseHeldSummary()
        } else if checkChangedAfterSummary, let saved = lastSaved, saved.transcript.summary != .none {
            summarise(saved.transcript, savedAt: saved.url)   // names changed after it was written
        }
        checkChangedAfterSummary = false
        clips.stop()
        callApp = app
        liveLearned = [:]
        namesThisCall = [:]
        nameConfidence = [:]
        lastNaming = nil
        undoneNamings = []
        blockedNames = []
        fixing = nil
        lastFix = nil
        fixUndoTimer?.cancel()
        deferredVoices = []
        askingPaused = false
        askTimeout?.cancel()
        skippedVoices = []
        voicesChecked = []
        voicesBeingChecked = []
        checkedAtTalk = [:]
        namedAtCheck = [:]
        checkCandidates = [:]
        pendingMove = nil
        lastMove = nil
        parkedAt = [:]
        lastCardClosed = .distantPast
        askingWords = ""
        askingWordsKey = ""
        decisions = []
        loggedWaits = []
        askingWho = nil
        panelMinimized = false
        savedStats = nil
        hideTask?.cancel()
        self.recorder = recorder
        // Ready for going over the whole recording when the call ends.
        OfflineVoices.shared.prepare()
        transcript = recorder.transcript
        recordingStarted = Date()
        meeting = calendar.meeting(at: Date(), appName: app.name)
        state = .recording(appName: app.name)
        if appState.recognitionModel == .parakeet {
            // Have Parakeet ready by the time the call ends.
            ParakeetStatus.shared.warmUp()
        }
        if let call = detector.activeCall, call.app == app {
            recorder.log.note("detected through \(call.bundleID)")
        }
        if carriedOn { recorder.log.note("started straight after the previous call") }
        // Started by "New call started": the start of this call may be in the last call's recording.
        currentHandoff = carriedOn ? pendingHandoff : nil
        pendingHandoff = nil
        micMoments = []
        newCallGuess = nil
        newCallTimer?.cancel()
        sameCallUpTo = 0
        lastNewCallCheck = .distantPast
        do {
            try await recorder.start(hints: lexicon.recognitionHints)
            startSpeakerMeter()
        } catch {
            lastError = Self.friendly(error)
            _ = await recorder.stop()
            self.recorder = nil
            recordingStarted = nil
            state = .idle
            showErrorBriefly()
        }
    }

    // MARK: - Who's talking now

    private func startSpeakerMeter() {
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshLiveSpeakers()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func stopSpeakerMeter() {
        meterTask?.cancel()
        meterTask = nil
        liveSpeakers = []
    }

    private func refreshLiveSpeakers() {
        guard let recorder, isRecording else { return }
        let updated = Self.liveSpeakers(
            meTalking: recorder.meMeter.isSpeaking(),
            meLevel: recorder.meMeter.level, meThreshold: recorder.meMeter.threshold,
            othersTalking: recorder.othersMeter.isSpeaking(),
            voices: voiceSegments, asking: askingWho?.speakerID, name: { [self] in voiceName($0) },
            confidence: nameConfidence, analyzing: analyzingVoices)
        if updated != liveSpeakers { liveSpeakers = updated }
        // Who's this? shows what they're saying now, not what they said when it opened.
        if let asking = askingWho {
            let key = "\(asking.speakerID)|\(transcript?.segments.count ?? 0)|\(voiceSegments.count)"
            if key != askingWordsKey {
                askingWordsKey = key
                let words = sample(for: asking.speakerID)
                if words != askingWords { askingWords = words }
            }
        } else if !askingWords.isEmpty {
            askingWords = ""
            askingWordsKey = ""
        }
        if pendingMove != nil { resolvePendingMove() }
        checkForNewCall()
        parkStaleQuestion()
        if askingWho == nil { askAboutNextUnknownVoice() }
    }

    /// What the voice in Who's this? has said most recently, kept current.
    @Published private(set) var askingWords = ""

    /// Voices Warble hasn't finished comparing with the people it knows:
    /// their chip says "Analyzing…" until it becomes a name or "Who's this?".
    private var analyzingVoices: Set<String> {
        Set(voiceSegments.map(\.speakerID)).filter {
            namesThisCall[$0] == nil && !skippedVoices.contains($0)
                && (!voicesChecked.contains($0) || voicesBeingChecked.contains($0))
        }
    }
    private var askingWordsKey = ""

    /// Names (lowercased) that two clearly different voices share on this
    /// call, e.g. AJ and Matt both matched to Jordan. Voices you joined
    /// yourself don't count.
    private func conflictedNames() -> Set<String> {
        var groups: [String: [String]] = [:]
        for (id, name) in namesThisCall { groups[name.lowercased(), default: []].append(id) }
        var conflicted = Set<String>()
        for (name, ids) in groups where ids.count > 1 {
            guard !ids.allSatisfy({ nameConfidence[$0] == .confirmed }) else { continue }
            let prints = ids.compactMap { splitter.fingerprint(for: $0) }
            outer: for i in prints.indices {
                for j in prints.indices where j > i && VoiceMatcher.distance(prints[i], prints[j]) > VoiceMatcher.tentativeDistance {
                    conflicted.insert(name)
                    break outer
                }
            }
        }
        return conflicted
    }

    /// The speaker chips. Pure, so it can be tested.
    /// - Voices that have spoken less than `VoiceSplitter.onShowSeconds` aren't
    ///   shown yet (they're often someone already here, heard a little off, or
    ///   noise), unless Warble is asking about them.
    /// - Without headphones the other side's voices reach your microphone too,
    ///   so "You" only lights up over them when you're clearly louder.
    /// - Which person on the other side is talking comes from voice recognition,
    ///   which runs a few seconds behind; the most recently heard voice is shown.
    static func liveSpeakers(meTalking: Bool, meLevel: Double, meThreshold: Double, othersTalking: Bool,
                             voices: [VoiceSegment], asking: String?,
                             name: (String) -> String,
                             confidence: [String: NameConfidence] = [:],
                             conflicted: Set<String> = [],
                             analyzing: Set<String> = []) -> [LiveSpeaker] {
        let youTalking = meTalking && !(othersTalking && meLevel < meThreshold * 3)
        var list = [LiveSpeaker(id: "you", name: "You", isYou: true, isSpeaking: youTalking)]
        // In the order each voice first had a chip (`VoiceSplitter.onShowSeconds` of talk), so a
        // new chip always goes at the end and never shifts the ones you aim at.
        var running: [String: TimeInterval] = [:]
        var order: [String] = []
        for segment in voices.sorted(by: { $0.end < $1.end }) {
            running[segment.speakerID, default: 0] += segment.end - segment.start
            guard !order.contains(segment.speakerID) else { continue }
            if (running[segment.speakerID] ?? 0) >= VoiceSplitter.onShowSeconds { order.append(segment.speakerID) }
        }
        if let asking, !order.contains(asking), voices.contains(where: { $0.speakerID == asking }) { order.append(asking) }
        guard !order.isEmpty else {
            // Nobody on the other side has said enough yet to know who they are.
            list.append(LiveSpeaker(id: "others", name: Self.analyzingLabel, isSpeaking: othersTalking))
            return list
        }
        // The voice heard most recently. While that's someone not on show yet
        // (they may yet turn out to be someone here), no chip lights up
        // rather than the last person shown.
        let newest = voices.max { $0.end < $1.end }?.speakerID
        let latest = newest.flatMap { order.contains($0) ? $0 : nil }
        // Everyone gets a chip, in the order they joined (the card wraps them
        // onto more rows), so the person you want to click is never hidden.
        var shown = order
        // One person the voice engine split in two shows as one chip.
        var seenNames = Set<String>()
        shown = shown.filter { id in
            id == asking || name(id).hasPrefix("Speaker ") || seenNames.insert(name(id).lowercased()).inserted
        }
        let latestName = latest.map(name)
        let short = chipNames(order.map(name))
        for id in shown {
            // Not compared with the people Warble knows yet: a name or "Who's this?" follows.
            let full = analyzing.contains(id) && id != asking && name(id).hasPrefix("Speaker ") ? analyzingLabel : name(id)
            let sameName = order.filter { $0 != asking && name($0).lowercased() == full.lowercased() }
            list.append(LiveSpeaker(id: id, name: id == asking ? "New voice" : short[full] ?? full,
                                    isNew: id == asking,
                                    isSpeaking: othersTalking && (id == latest || (id != asking && full == latestName && latest != asking)),
                                    fullName: id == asking ? nil : full,
                                    isTentative: id != asking && sameName.contains { confidence[$0] == .tentative },
                                    shared: id != asking && conflicted.contains(full.lowercased()) ? max(2, sameName.count) : 1))
        }
        return list
    }

    /// The chip for someone Warble is still working out.
    static let analyzingLabel = "Analyzing\u{2026}"

    /// First names for the chips ("Rosa"), with a surname initial when two
    /// people share a first name ("Jonathan R", "Jonathan S"). Labels like
    /// "Speaker 2" stay as they are. Pure, unit tested.
    static func chipNames(_ names: [String]) -> [String: String] {
        func parts(_ name: String) -> [String] { name.split(separator: " ").map(String.init) }
        func isLabel(_ name: String) -> Bool { parts(name).count < 2 || parts(name).last.map { Int($0) != nil } == true }
        var firstCounts: [String: Int] = [:]
        for name in Set(names) where !isLabel(name) { firstCounts[parts(name)[0].lowercased(), default: 0] += 1 }
        var result: [String: String] = [:]
        for name in names {
            guard !isLabel(name) else { result[name] = name; continue }
            let p = parts(name)
            result[name] = (firstCounts[p[0].lowercased()] ?? 0) > 1 ? "\(p[0]) \(p.last!.prefix(1))" : p[0]
        }
        return result
    }

    /// - `handoff`: "New call started" was pressed: the call is cut where the
    ///   new one really began, and what came after goes to the new call.
    private func stopAndSave(byYou: Bool, handoff: Handoff? = nil) async {
        guard let recorder else { return }
        lastCallEnded = CallEnding(at: Date(), byYou: byYou)
        // Take everything about this call now. Saving can take a while (Parakeet
        // re-reads the whole recording), and with back-to-back calls the next
        // call can start meanwhile; it must find Warble ready, not busy.
        self.recorder = nil
        stopSpeakerMeter()
        let heard = VoiceBox(splitter)
        // Guesses ("Jordan?") are never learned, never attract other voices
        // and aren't handed to the review; they only label the transcript
        // when there's no review to go by.
        let guessedIDs = Set(nameConfidence.filter { $0.value == .tentative }.map(\.key))
        var names = namesThisCall.filter { !guessedIDs.contains($0.key) }
        let guesses = namesThisCall.filter { guessedIDs.contains($0.key) }
        let namedLive = Set(namesThisCall.filter { nameConfidence[$0.key] == .confirmed }.values.map { $0.lowercased() })
        let checked = voicesChecked
        let callDecisions = decisions
        // Names you said were wrong stay off this call's transcript.
        let blocked = blockedNames
        // For "New call started": how this call began, and the microphone's changes.
        let startedBy = currentHandoff
        currentHandoff = nil
        let moments = micMoments
        lastNaming = nil
        fixing = nil
        lastFix = nil
        fixUndoTimer?.cancel()
        newCallGuess = nil
        newCallTimer?.cancel()
        askTimeout?.cancel()
        recorder.onVoices = { segments in heard.splitter.add(segments) }
        recorder.onUpdate = nil
        let callMeeting = meeting
        let learnedOnCall = liveLearned.values.flatMap { $0 }
        meeting = nil
        askingWho = nil
        recordingStarted = nil
        liveMe = ""
        liveOthers = ""
        panelMinimized = false
        savingRereads = appState.recognitionModel == .parakeet
        summaryWillFollow = CallSummariser.canSummarise
            && SummaryChunker.wordCount(recorder.transcript.plainText) >= SummaryChunker.minimumWords
        savingStep = savingRereads ? .rereading : .tidying
        state = .saving
        let token = UUID()
        savingCall = token
        // Whether the card is still showing this call's save (not a newer call).
        var shownHere: Bool { state == .saving && savingCall == token }
        // "Discard" on the saving card: nothing of this call is kept.
        var discarded: Bool { discardWhileSaving == token }
        // What Warble learned from this call's voices, to take back out on discard.
        var learnedFromCall: [UUID] {
            // A newer call started meanwhile has its own learning; only what was learned by Stop counts then.
            self.recorder == nil ? Array(Set(learnedOnCall + liveLearned.values.flatMap { $0 })) : learnedOnCall
        }
        if let app = startAfterHandoff {
            // "Next call": the new recording starts once this one has let go of the microphone.
            startAfterHandoff = nil
            queuedCall = nil
            Task { await startRecording(app: app, carriedOn: true) }
        } else if let next = queuedCall {
            queuedCall = nil
            callStarted(next)
        }

        var finished = await recorder.stop()
        // This call's own recordings, and (after "New call started") the
        // start of it that the last call's recording heard.
        var ownRecordings = recorder.recordings
        var carriedRecordings: [CallRetranscriber.Recording] = []
        if let startedBy, let carry = carried.removeValue(forKey: startedBy.id) {
            let lead = finished.started.timeIntervalSince(carry.startsAt)
            if lead > 0, lead <= CallSwitch.lookBack + 120 {
                // The call began `lead` seconds before its own recording: everything moves on by that.
                finished.started = carry.startsAt
                finished.segments = carry.lines + finished.segments.map { CallSwitch.shifted($0, by: lead) }
                ownRecordings = ownRecordings.map { recording in
                    var moved = recording
                    moved.startOffset += lead
                    return moved
                }
                carriedRecordings = carry.recordings
                heard.splitter.shift(by: lead)
                var printsNow: [String: [Float]] = [:]
                for id in Set(heard.splitter.segments.map(\.speakerID)) {
                    if let print = heard.splitter.fingerprint(for: id) { printsNow[id] = print }
                }
                let adopted = CallSwitch.adopt(carry, printsNow: printsNow, namesNow: names)
                heard.splitter.insertEarlier(adopted.voices)
                for (id, name) in adopted.names where names[id] == nil { names[id] = name }
                recorder.log.note(String(format: "began %.0f s before its recording (%@): took over %d lines from the last call",
                                         lead, carry.reason, carry.lines.count))
            }
        }
        // "New call started" on this call: find where it really ended. What
        // came after goes to the new call; this call keeps what came before.
        var cutAt: TimeInterval?
        var movedToNext: TimeInterval = 0
        if let handoff {
            let pressed = handoff.pressedAt.timeIntervalSince(finished.started)
            let mic = moments.map { CallSwitch.MicMoment(at: $0.at.timeIntervalSince(finished.started), strength: $0.strength) }
            // Noticed by Warble during the call: it already knows where. Otherwise look back from the press.
            let noticed = handoff.switchedAt.map { CallSwitch.Cut(at: min(pressed, max(0, $0.timeIntervalSince(finished.started))),
                                                                  reason: handoff.reason) }
            let cut = noticed ?? CallSwitch.find(pressedAt: pressed, lines: finished.segments, voices: heard.splitter.segments, mic: mic)
            let at = cut?.at ?? pressed
            cutAt = at
            if let cut {
                recorder.log.note(String(format: "New call started pressed at %.0f s; the call switched at %.0f s (%@)",
                                         pressed, cut.at, cut.reason))
            } else {
                recorder.log.note(String(format: "New call started pressed at %.0f s; no clear switch before that, cut there", pressed))
            }
            if pressed - at >= 1 {
                var prints: [String: [Float]] = [:]
                for id in Set(heard.splitter.segments.map(\.speakerID)) {
                    if let print = heard.splitter.fingerprint(for: id) { prints[id] = print }
                }
                let carry = await Self.carry(lines: finished.segments, started: finished.started,
                                             recordings: carriedRecordings + ownRecordings,
                                             voices: heard.splitter.segments, names: names, prints: prints,
                                             from: at, to: pressed, reason: cut?.reason ?? "")
                // Anything a call that never started left behind goes.
                carried = carried.filter { Date().timeIntervalSince($0.value.startsAt) < 3 * 60 * 60 }
                carried[handoff.id] = carry
                movedToNext = pressed - at
            }
            heard.splitter.cut(at: at)
        }
        if appState.recognitionModel == .parakeet, await ParakeetService.shared.isReady {
            // Parakeet re-reads a call at well over 100× real time, so this is
            // normally seconds. Never let it hold up saving: keep the live
            // transcript if it takes far longer than it should.
            let minutes = Date().timeIntervalSince(finished.started) / 60
            let current = finished
            let recordings = carriedRecordings + ownRecordings
            if let better = await withDeadline(seconds: 60 + minutes * 10, {
                await self.retranscribe(current, recordings: recordings)
            }) {
                finished = better
            }
        }
        if let cutAt {
            // Only what was said before the switch.
            finished.segments = finished.segments.filter { CallSwitch.middle(of: $0) < cutAt }
            finished.ended = finished.started.addingTimeInterval(cutAt)
        }
        if savingRereads { await showStep(.tidying, for: token) }
        var voicesHeard = heard.splitter.segments
        // Voices that only became clear at the end of the call get the same strict check.
        let talk = SpeakerAssigner.talkTime(voicesHeard)
        let known = Self.withoutBlocked(voices.voices, blocked)
        if !known.isEmpty || !names.isEmpty {
            // The people named on this call, so a leftover piece of their voice
            // joins them instead of being matched to someone from another call.
            var onCall: [Voiceprint] = []
            for (otherID, name) in names {
                if let other = await Self.fingerprint(otherID, heard.splitter, recorder.speakers) {
                    onCall.append(Voiceprint(name: name, embedding: other))
                }
            }
            for id in Set(voicesHeard.map(\.speakerID)) where names[id] == nil && !checked.contains(id) && !guessedIDs.contains(id) && (talk[id] ?? 0) >= 3 {
                guard let embedding = await Self.fingerprint(id, heard.splitter, recorder.speakers) else { continue }
                if let name = VoiceMatcher.matchInCall(embedding, onCall: onCall, saved: []) {
                    names[id] = name
                } else if let name = VoiceMatcher.match(embedding, known: known, within: VoiceMatcher.afterCallDistance) {
                    // Nobody saw this name during the call, so only a very close match counts.
                    names[id] = name
                }
            }
        }
        // Go over the whole recording of the other side, which tells people
        // apart better than the live check, and put the names on its voices.
        var reviewPrints: [String: [Float]]?
        let liveNames = names
        var reviewHeard: [VoiceSegment]?
        if let others = ownRecordings.first(where: { $0.speaker == CallRecorder.othersLabel }) {
            let minutes = finished.duration / 60
            let file = others.file
            if let found = await withDeadline(seconds: 30 + minutes * 4, { await OfflineVoices.shared.voices(in: file) }) ?? nil {
                var shifted = found.segments.map { segment -> VoiceSegment in
                    var s = segment
                    s.start += others.startOffset
                    s.end += others.startOffset
                    return s
                }
                // After "New call started", only what this call heard before the switch.
                if let cutAt { shifted = CallSwitch.voices(shifted, from: 0, to: cutAt) }
                // Voices taken over from the last call's recording aren't in this one.
                let earlier = voicesHeard.filter { $0.end <= others.startOffset + 0.5 }
                let inFile = voicesHeard.filter { $0.end > others.startOffset + 0.5 }
                if let reviewed = VoiceReview.relabel(review: shifted, live: inFile, names: names,
                                                      fingerprints: found.fingerprints) {
                    let joined = CallSwitch.joinEarlier(earlier, live: inFile, review: reviewed.segments)
                    voicesHeard = joined + reviewed.segments
                    var reviewedNames = reviewed.names
                    for id in Set(joined.map(\.speakerID)) where reviewedNames[id] == nil {
                        if let name = names[id] { reviewedNames[id] = name }
                    }
                    names = reviewedNames
                    reviewHeard = reviewed.segments
                    // Each of the recording's voices, in the same terms as the
                    // people Warble knows. A voice nobody named that clearly
                    // is someone from an earlier call gets their name.
                    let prints = VoiceReview.prints(review: reviewed.segments, live: heard.splitter.segments)
                    reviewPrints = prints
                    var used = Set(names.values.map { $0.lowercased() })
                    for (voice, print) in prints where names[voice] == nil {
                        if let name = VoiceMatcher.match(print, known: known, within: VoiceMatcher.afterCallDistance),
                           used.insert(name.lowercased()).inserted {
                            names[voice] = name
                        }
                    }
                }
            }
        }
        // How each person named sounded over this whole call joins what
        // Warble knows of them, so they're recognised on the next call even if
        // Teams makes them sound a bit different (one recording wasn't enough).
        // The recording's voices are used when there are any: they keep
        // people apart better than the live check.
        // How each voice sounds, for spotting two people under one name and
        // for learning names you confirm in "Check who spoke".
        var checkPrints: [String: [Float]] = reviewPrints ?? [:]
        for id in Set(voicesHeard.map(\.speakerID)) where checkPrints[id] == nil {
            if let print = heard.splitter.callPrint(for: id, atLeast: 2) ?? heard.splitter.fingerprint(for: id) {
                checkPrints[id] = print
            }
        }
        // A name two clearly different voices ended up with isn't learned
        // until you say which voice is them.
        let finalTalk = SpeakerAssigner.talkTime(voicesHeard)
        let sharedNames = SpeakerCheck.sharedNames(order: Array(finalTalk.keys), names: names, prints: checkPrints)
        guard !discarded else {
            return throwAway(recordings: recorder.folder, note: nil, learned: learnedFromCall, log: recorder.log)
        }
        var learned = Set<String>()
        var learnedAtSave: [String: UUID] = [:]
        for id in names.keys.sorted(by: { (finalTalk[$0] ?? 0) > (finalTalk[$1] ?? 0) }) {
            guard let name = names[id], !learned.contains(name.lowercased()), !sharedNames.contains(name.lowercased()),
                  let print = reviewPrints?[id] ?? heard.splitter.callPrint(of: name, names: liveNames) else { continue }
            learned.insert(name.lowercased())
            let given: NameConfidence = namedLive.contains(name.lowercased()) ? .confirmed : .recognised
            if let label = voices.reinforce(name: name, embedding: print, confidence: given) { learnedAtSave[id] = label }
        }
        // With no review, a guessed voice keeps its guess in the transcript, marked "?".
        if reviewHeard == nil {
            for (id, name) in guesses where names[id] == nil { names[id] = name + "?" }
        }
        // What the voice checks heard and decided, kept with the recordings.
        VoiceLog(live: heard.splitter.segments, liveNames: liveNames, review: reviewHeard, names: names,
                 settings: VoiceLog.currentSettings, learned: learnedAtSave,
                 decisions: callDecisions.isEmpty ? nil : callDecisions).save(in: recorder.folder)
        // Your mic picks up the others through your speakers; drop those echoes.
        finished.segments = EchoFilter.removeEchoes(from: finished.segments)
        finished.relabel { [self] segment in label(for: segment, voices: voicesHeard, names: names) }
        // Word List fixes, then the light tidy-up (on every call, however short).
        finished.segments = finished.segments.compactMap { segment in
            var s = segment
            s.text = TextCleaner.tidyCall(TextCleaner.applyReplacements(s.text, lexicon.replacements))
            return s.text.isEmpty ? nil : s
        }
        finished.meeting = callMeeting ?? calendar.meeting(at: finished.started, appName: finished.appName)
        // "Check who spoke": only when a voice is unnamed, guessed or shared.
        let othersRecording = ownRecordings.first { $0.speaker == CallRecorder.othersLabel }
        let lines = finished.segments
        var checkRows = SpeakerCheck.rows(voices: voicesHeard, names: names, namedLive: namedLive,
                                          prints: checkPrints) { id in
            Self.quote(of: id, in: lines, voices: voicesHeard)
        }
        let namesOnCall = Set(checkRows.compactMap { $0.name?.lowercased() })
        for index in checkRows.indices where checkRows[index].status == .unnamed || checkRows[index].status == .guess {
            guard let print = checkPrints[checkRows[index].id] else { continue }
            let candidates = VoiceMatcher.candidates(print, known: Self.withoutBlocked(voices.voices, blocked), limit: 3)
                .filter { !namesOnCall.contains($0.name.lowercased()) || $0.name.caseInsensitiveCompare(checkRows[index].name ?? "") == .orderedSame }
            checkRows[index].suggestions = NameSuggestion.build(hint: nil, candidates: candidates, onCall: [])
        }
        let check: SpeakerCheck? = checkRows.contains(where: \.needsCheck)
            ? SpeakerCheck(rows: checkRows, url: URL(fileURLWithPath: "/"), started: finished.started,
                           othersFile: othersRecording?.file, othersOffset: othersRecording?.startOffset ?? 0,
                           voices: voicesHeard, prints: checkPrints, learnedAtSave: learnedAtSave,
                           // Read now, not at Stop, so a name given just before Stop is included.
                           learnedLive: liveLearned, savedNames: names)
            : nil
        guard !finished.segments.isEmpty else {
            if discarded { return throwAway(recordings: recorder.folder, note: nil, learned: learnedFromCall, log: recorder.log) }
            if shownHere {
                transcript = finished
                savingStep = nil
                lastError = "Warble didn't hear anything on that call, so there was nothing to save."
                state = .idle
                showErrorBriefly()
            }
            return
        }
        await showStep(.saving, for: token)
        guard !discarded else {
            return throwAway(recordings: recorder.folder, note: nil, learned: learnedFromCall + learnedAtSave.values,
                             log: recorder.log)
        }
        let features = CallFeatures(seriesID: finished.meeting?.seriesID, meetingTitle: finished.meeting?.title,
                                    people: finished.people, date: finished.started)
        let sure = filing.autoFolder(for: features)
        finished.category = sure?.folder ?? "Unfiled"
        finished.summary = initialSummaryState(for: finished)
        do {
            let url = try save(finished)
            lexicon.harvest(from: finished.plainText)
            if let sure { filing.learn(features, folder: sure.folder) }
            // With speakers to check on the card, the summary waits for Done
            // or Later (or three minutes), so it uses the right names. That's
            // only decided once the card is sure to show this call; on every
            // other path the summary starts now.
            let wantsSummary = finished.summary == .pending
            let stats = SavedStats(minutes: max(1, Int((finished.duration / 60).rounded())),
                                   speakers: finished.speakers.count,
                                   words: SummaryChunker.wordCount(finished.plainText),
                                   summaryPending: finished.summary == .pending)
            notifySaved(finished, stats: stats, url: url, filed: sure?.folder, movedToNext: movedToNext)
            // A newer call has taken over the card: this one stays where it was
            // saved (Unfiled if Warble wasn't sure), and the notification says so.
            guard shownHere else {
                if wantsSummary { summarise(finished, savedAt: url) }
                return
            }
            await showStep(nil, for: token)
            guard !discarded else {
                return throwAway(recordings: recorder.folder, note: url, learned: learnedFromCall + learnedAtSave.values,
                                 log: recorder.log)
            }
            guard shownHere else {
                if wantsSummary { summarise(finished, savedAt: url) }
                return
            }
            lastSaved = (url, finished, features)
            lastSavedLeftovers = (recorder.folder, learnedFromCall + learnedAtSave.values)
            transcript = finished
            savedStats = stats
            if var check {
                check.url = url
                speakerCheck = check
                if wantsSummary { holdSummaryForCheck(finished, savedAt: url) }
            } else {
                speakerCheck = nil
                if wantsSummary { summarise(finished, savedAt: url) }
            }
            if let sure {
                filedNote = "Filed in \(sure.folder) (\(sure.reason))."
                state = .saved(url)
                if speakerCheck == nil { scheduleHide(after: 10) } else { hideTask?.cancel() }
            } else {
                filedNote = nil
                filingSuggestions = filing.suggestions(for: features)
                hideTask?.cancel()
                state = .filing(url)
            }
        } catch {
            let message = "Couldn't save the transcript: \(error.localizedDescription)"
            guard shownHere else {
                CallNotifier.shared.saveFailed(message)
                return
            }
            savingStep = nil
            lastError = message
            state = .idle
            showErrorBriefly()
        }
    }

    /// Moves the end-of-call checklist on, pausing briefly so each step can be
    /// seen ticking off (the work itself is usually instant).
    private func showStep(_ step: SavingStep?, for token: UUID) async {
        guard state == .saving, savingCall == token else { return }
        try? await Task.sleep(for: .milliseconds(450))
        guard state == .saving, savingCall == token else { return }
        savingStep = step
    }

    /// - `movedToNext`: seconds from the end that went to the next call ("New call started").
    private func notifySaved(_ call: CallTranscript, stats: SavedStats, url: URL, filed folder: String?,
                             movedToNext: TimeInterval = 0) {
        let name = call.meeting?.title ?? "\(call.shortAppName) call"
        let people = stats.speakers == 1 ? "1 speaker" : "\(stats.speakers) speakers"
        let place = folder.map { "Filed in \($0)." } ?? "Saved in Unfiled."
        let moved = movedToNext >= 5
            ? " The last \(ElapsedTime.format(movedToNext)) went to the new call, where it really started." : ""
        CallNotifier.shared.transcriptSaved(
            title: "Call transcript saved",
            body: "\(name): \(stats.minutes) min, \(people). \(place)\(moved)",
            url: url)
    }

    /// Swaps the live transcript for Parakeet's re-read of the recordings.
    /// If Parakeet isn't available, the live transcript is kept.
    private func retranscribe(_ transcript: CallTranscript,
                              recordings: [CallRetranscriber.Recording]) async -> CallTranscript {
        var segments: [CallTranscript.Segment] = []
        do {
            for recording in recordings {
                segments += try await CallRetranscriber.segments(for: recording, terms: lexicon.recognitionHints)
            }
        } catch {
            return transcript
        }
        guard !segments.isEmpty else { return transcript }
        var updated = transcript
        updated.segments = segments
        return updated
    }

    // MARK: - Check who spoke

    /// The last saved call's "Check who spoke", while it has rows to show.
    @Published private(set) var speakerCheck: SpeakerCheck?
    /// The summary waiting for the check to be done.
    private var heldSummary: (transcript: CallTranscript, url: URL)?
    private var heldSummaryTask: Task<Void, Never>?
    /// The check changed names after the summary was written.
    private var checkChangedAfterSummary = false
    /// Plays the clips in "Check who spoke".
    let clips = ClipPlayer()

    /// A line a voice said, for recognising them. Pure.
    nonisolated static func quote(of id: String, in lines: [CallTranscript.Segment], voices: [VoiceSegment]) -> String {
        let theirs = lines.filter { line in
            line.speaker != CallRecorder.meLabel
                && SpeakerAssigner.speaker(for: CallTranscript.spokenRange(of: line), in: voices) == id
        }
        // Their longest lines until there are about 60 words, in the order they said them.
        var longest = Set<Int>()
        var count = 0
        for index in theirs.indices.sorted(by: { theirs[$0].text.count > theirs[$1].text.count }) where count < quoteWords {
            longest.insert(index)
            count += theirs[index].text.split(separator: " ").count
        }
        var words: [Substring] = []
        for index in theirs.indices where longest.contains(index) {
            words += theirs[index].text.split(separator: " ")
        }
        guard words.count > quoteWords else { return words.joined(separator: " ") }
        return words.prefix(quoteWords).joined(separator: " ") + "…"
    }

    /// The most words "Check who spoke" shows for one voice.
    nonisolated static let quoteWords = 60

    private func holdSummaryForCheck(_ transcript: CallTranscript, savedAt url: URL) {
        releaseHeldSummary()   // an earlier call's summary never waits on this one
        heldSummary = (transcript, url)
        heldSummaryTask?.cancel()
        heldSummaryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            guard !Task.isCancelled else { return }
            self?.releaseHeldSummary()
        }
    }

    /// Starts the summary that was waiting, with the names as they are now.
    private func releaseHeldSummary() {
        heldSummaryTask?.cancel()
        guard let held = heldSummary else { return }
        heldSummary = nil
        if let saved = lastSaved, saved.transcript.started == held.transcript.started {
            summarise(saved.transcript, savedAt: saved.url)
        } else {
            summarise(held.transcript, savedAt: held.url)
        }
    }

    /// Plays (or stops) a row's clip.
    func playClip(_ rowID: String) {
        guard let check = speakerCheck, let row = check.rows.first(where: { $0.id == rowID }),
              let clip = row.clip, let file = check.othersFile else { return }
        if clips.playing == rowID { return clips.stop() }
        clips.play(rowID, file: file, from: clip.lowerBound - check.othersOffset, length: clip.upperBound - clip.lowerBound)
    }

    /// "This is Jordan" / "It's Matt Kern" / a typed name / "Not AJ?" → name:
    /// the row gets that name and is marked confirmed (learned on Done).
    func checkName(_ rowID: String, as name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var check = speakerCheck,
              let index = check.rows.firstIndex(where: { $0.id == rowID }) else { return }
        let changed = check.rows[index].name?.caseInsensitiveCompare(trimmed) != .orderedSame
        check.rows[index].name = trimmed
        check.rows[index].confirmed = true
        // Once the rows sharing a name are each told apart, they aren't shared any more.
        let shared = SpeakerCheck.sharedNames(order: check.rows.map(\.id),
                                              names: Dictionary(uniqueKeysWithValues: check.rows.compactMap { row in row.name.map { (row.id, $0) } }),
                                              prints: check.prints)
        for i in check.rows.indices where check.rows[i].status == .shared
            && !shared.contains((check.rows[i].name ?? "").lowercased()) {
            check.rows[i].status = check.rows[i].confirmed ? .namedLive : .recognised
            check.rows[i].part = nil
        }
        speakerCheck = check
        if changed { applyCheckNames() }
    }

    /// "Same as…": the row is the same person as another row.
    func checkSame(_ rowID: String, as otherID: String) {
        guard let name = speakerCheck?.rows.first(where: { $0.id == otherID })?.name else { return }
        checkName(rowID, as: name)
    }

    /// Rewrites the saved note with the check's names.
    private func applyCheckNames() {
        guard let check = speakerCheck, var saved = lastSaved, saved.transcript.started == check.started else { return }
        // Unnamed voices keep their numbers ("Speaker 3") as you name others.
        let names = check.savedNames
        check.relabel(&saved.transcript) { [self] id in voiceName(id, voices: check.voices, names: names) }
        do {
            // In place: the note keeps its name, so links to it still work.
            let url = locate(saved.url) ?? saved.url
            try saved.transcript.markdown.write(to: url, atomically: true, encoding: .utf8)
            saved.url = url
            lastSaved = saved
            if transcript?.started == saved.transcript.started { transcript = saved.transcript }
            if heldSummary == nil { checkChangedAfterSummary = true }
        } catch {
            lastError = "Couldn't update the speaker names: \(error.localizedDescription)"
        }
    }

    /// Done: Warble learns the voices you confirmed (and takes back out what
    /// it learned for a name you corrected). Rows you left alone aren't
    /// learned. Then the summary is written (again, if names changed after it).
    func finishCheck() {
        closeCheck(confirmed: true)
        endCheck()
    }

    /// Later: nothing new is learned, but a name you corrected is still
    /// taken back out. The check stays on the Calls page.
    func postponeCheck() {
        closeCheck(confirmed: false)
        endCheck()
    }

    /// Takes back what Warble learned under a name you corrected (unless
    /// another voice on the call still has that name) and, for Done, learns
    /// the rows you confirmed.
    private func closeCheck(confirmed learn: Bool) {
        guard var check = speakerCheck else { return }
        clips.stop()
        let current = Set(check.rows.compactMap { $0.name?.lowercased() })
        for index in check.rows.indices {
            let row = check.rows[index]
            guard let original = row.originalName?.lowercased(), original != row.name?.lowercased() else { continue }
            if !current.contains(original) {
                for label in check.learnedLive[original] ?? [] { voices.unlearn(label) }
                check.learnedLive[original] = nil
                if let label = check.learnedAtSave[row.id] {
                    voices.unlearn(label)
                    check.learnedAtSave[row.id] = nil
                }
            }
            // Taken back once: closing the check again mustn't undo what was
            // learned for the corrected name.
            check.rows[index].originalName = row.name
        }
        if learn {
            for row in check.rows where row.confirmed {
                guard let name = row.name, let print = check.prints[row.id] else { continue }
                if let label = check.learnedAtSave[row.id] { voices.unlearn(label) }
                if let label = voices.remember(name: name, embedding: print) { check.learnedAtSave[row.id] = label }
            }
        }
        check.finished = true
        speakerCheck = check
    }

    private func endCheck() {
        if heldSummary != nil {
            releaseHeldSummary()
        } else if checkChangedAfterSummary, let saved = lastSaved, saved.transcript.summary != .none {
            summarise(saved.transcript, savedAt: saved.url)
        }
        checkChangedAfterSummary = false
        if case .saved = state { scheduleHide(after: 3) }
        updatePanel()
    }

    /// Opens the last call's check again (from the Calls page).
    func reopenCheck() {
        guard speakerCheck != nil else { return }
        speakerCheck?.finished = false
    }

    // MARK: - Voices

    private func heard(_ segments: [VoiceSegment]) {
        // Who each voice is (sure names only, never a guess), so a new engine
        // voice that sounds like a named person joins them more readily.
        splitter.names = namesThisCall.filter { isKnown($0.key) }
        // Never quietly joined to someone else: a voice with any name (even a
        // guess), the one being asked about, or one you clicked or split off.
        var keep = Set(namesThisCall.keys)
        if let asking = askingWho?.speakerID { keep.insert(asking) }
        keep.formUnion(checkedAtTalk.filter { $0.value == .infinity }.keys)
        splitter.keep = keep
        let rejoinedBefore = splitter.rejoined
        splitter.add(segments)
        if splitter.rejoined > rejoinedBefore {
            logDecision("rejoined", voice: "", distance: Float(splitter.rejoined - rejoinedBefore))
        }
        resolvePendingMove()
        checkNewVoicesAgainstKnownPeople()
        askAboutNextUnknownVoice()
    }

    /// Named, and not just a guess. A guessed ("Jordan?") voice keeps being
    /// checked as it says more, so the guess can firm up.
    private func isKnown(_ speakerID: String) -> Bool {
        namesThisCall[speakerID] != nil && nameConfidence[speakerID] != .tentative
    }

    /// Once a new voice has said enough, compares it with the people Warble
    /// knows. Only a clear match is named; anyone else gets "Who's this?".
    private func checkNewVoicesAgainstKnownPeople() {
        guard let speakers = recorder?.speakers else { return }
        let talk = SpeakerAssigner.talkTime(voiceSegments)
        let namedNow = VoiceMatcher.namedKeys(namesThisCall.filter { isKnown($0.key) })
        for id in Set(voiceSegments.map(\.speakerID)) where !voicesBeingChecked.contains(id) && !isKnown(id) {
            let spoken = talk[id] ?? 0
            guard spoken >= askAfterSeconds else { continue }
            if voicesChecked.contains(id) {
                // Not recognised last time: try again once they've said more,
                // or once someone new has been named on the call.
                guard VoiceMatcher.shouldCheckAgain(talk: spoken, lastChecked: checkedAtTalk[id] ?? 0,
                                                    rechecks: Self.recheckAfter, named: namedNow,
                                                    namedAtLastCheck: namedAtCheck[id]) else { continue }
            }
            checkedAtTalk[id] = spoken
            namedAtCheck[id] = namedNow
            guard !voices.voices.isEmpty || !namesThisCall.isEmpty else { voicesChecked.insert(id); continue }
            voicesBeingChecked.insert(id)
            let known = Self.withoutBlocked(voices.voices, blockedNames)
            // A shaky guess mustn't attract other voices to its name.
            let named = namesThisCall.filter { nameConfidence[$0.key] != .tentative }
            let prints = splitter
            Task { [weak self] in
                let embedding = await Self.fingerprint(id, prints, speakers)
                // Everything this voice has said so far, for comparing with
                // people from earlier calls.
                let heardSoFar = prints.callPrint(for: id, atLeast: 2)
                // The people already named on this call, as they sound today.
                var onCall: [Voiceprint] = []
                for (otherID, name) in named where otherID != id {
                    if let other = await Self.fingerprint(otherID, prints, speakers) {
                        onCall.append(Voiceprint(name: name, embedding: other))
                    }
                }
                guard let self else { return }
                self.voicesBeingChecked.remove(id)
                self.voicesChecked.insert(id)
                // Joined to someone heard earlier while it was being checked: nothing left to name.
                guard self.voiceSegments.contains(where: { $0.speakerID == id }) else { return }
                if let print = heardSoFar ?? embedding {
                    // People on file only: waiting for someone already on this call only left more speech unnamed.
                    self.checkCandidates[id] = VoiceMatcher.candidates(print, known: known)
                }
                let undecided = self.namesThisCall[id] == nil || self.nameConfidence[id] == .tentative
                let guess = embedding.flatMap { VoiceMatcher.guessInCall($0, onCall: onCall, saved: known, heard: heardSoFar) }
                self.logDecision("check", voice: id, name: guess?.name,
                                 distance: guess?.distance, confidence: guess?.confidence)
                // Only a sure match names a voice during the call. A "maybe" isn't
                // shown as "Matt?"; it's the first one-tap answer in Who's this?.
                if undecided, self.checkedAtTalk[id] != .infinity, let guess, guess.confidence != .tentative,
                   !self.blockedNames.contains(guess.name.lowercased()) {
                    self.dropGuesses(of: guess.name, except: [id])
                    self.namesThisCall[id] = guess.name
                    self.nameConfidence[id] = guess.confidence
                    // Recognised now they've said more: no need to ask.
                    if self.askingWho?.speakerID == id { self.askingWho = nil }
                    self.refreshLiveSpeakers()
                }
                self.askAboutNextUnknownVoice()
            }
        }
    }

    private func askAboutNextUnknownVoice() {
        guard isRecording, askingWho == nil, fixing == nil, !askingPaused else { return }
        let talk = SpeakerAssigner.talkTime(voiceSegments)
        let firstHeard = voiceSegments.map(\.speakerID).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let unnamed = firstHeard.filter {
            namesThisCall[$0] == nil && voicesChecked.contains($0) && !skippedVoices.contains($0) && (talk[$0] ?? 0) >= askAfterSeconds
        }
        // Only ask about a voice while it's talking: on Jonny's call, cards
        // about someone who'd gone quiet were answered with whoever was talking.
        guard Date().timeIntervalSince(lastCardClosed) >= 2 else { return }
        for id in unnamed where isFreshForAsking(id)
            && Date().timeIntervalSince(parkedAt[id] ?? .distantPast) >= Self.parkedQuietSeconds {
            // Sounds a bit like someone on file, and is rechecked soon: give that check a chance first.
            if VoiceMatcher.shouldWaitBeforeAsking(candidates: checkCandidates[id] ?? [], talk: talk[id] ?? 0,
                                                   lastChecked: checkedAtTalk[id], rechecks: Self.recheckAfter) {
                if loggedWaits.insert("\(id)@\(checkedAtTalk[id] ?? 0)").inserted {
                    logDecision("wait", voice: id, name: checkCandidates[id]?.first?.name, distance: checkCandidates[id]?.first?.distance)
                }
                continue
            }
            ask(about: id, byYou: false)
            return
        }
    }

    /// Shows "Who's this?" for a voice, then fills in one-tap suggestions:
    /// a name heard said, the people on file it sounds most like, and (only
    /// when the voices really are close) someone already on this call.
    private func ask(about id: String, excluding excluded: String? = nil, byYou: Bool = true) {
        let hint = nameHint(for: id).flatMap {
            $0.caseInsensitiveCompare(excluded ?? "") == .orderedSame || blockedNames.contains($0.lowercased()) ? nil : $0
        }
        logDecision("ask", voice: id, name: hint)
        askingWords = sample(for: id)
        askingWordsKey = "\(id)|\(transcript?.segments.count ?? 0)|\(voiceSegments.count)"
        askingWho = UnknownVoice(speakerID: id, hint: hint,
                                 suggestions: NameSuggestion.build(hint: hint, candidates: [], onCall: []), byYou: byYou)
        restartAskTimeout()
        let askedAt = askingWho?.askedAt
        guard let speakers = recorder?.speakers else { return }
        let prints = splitter
        let known = Self.withoutBlocked(voices.voices, blockedNames)
        let named = namesThisCall.filter { $0.key != id && nameConfidence[$0.key] != .tentative }
        Task { [weak self] in
            guard let embedding = await Self.fingerprint(id, prints, speakers) else { return }
            var onCall: [(name: String, voiceID: String, distance: Float)] = []
            for (otherID, name) in named {
                if let other = await Self.fingerprint(otherID, prints, speakers) {
                    onCall.append((name, otherID, VoiceMatcher.distance(embedding, other)))
                }
            }
            let onCallNames = Set(named.values.map { $0.lowercased() })
            let candidates = VoiceMatcher.candidates(embedding, known: known, limit: 3).filter {
                // Someone already on this call is only offered as "Same person as…".
                !onCallNames.contains($0.name.lowercased())
                    && $0.name.caseInsensitiveCompare(excluded ?? "") != .orderedSame
            }
            let close = onCall.filter {
                $0.distance <= VoiceMatcher.tentativeDistance && $0.name.caseInsensitiveCompare(excluded ?? "") != .orderedSame
            }
            guard let self, self.askingWho?.speakerID == id, self.askingWho?.askedAt == askedAt else { return }
            self.askingWho?.suggestions = NameSuggestion.build(hint: hint, candidates: candidates,
                                                               onCall: close.map { ($0.name, $0.voiceID, $0.distance) })
        }
    }

    /// You're typing a name: the card stays put, even if they've gone quiet,
    /// and never goes away with a name half-typed.
    func answerTyping(hasText: Bool) {
        // The box being cleared for a new card isn't you typing.
        if hasText { lastAnswerTyping = Date() }
        answerHasText = hasText
        restartAskTimeout()
    }
    private var lastAnswerTyping: Date?
    private var answerHasText = false
    /// After a card is put away, how long before that voice can be asked about again.
    static let parkedQuietSeconds: TimeInterval = 20

    /// How far behind the newest speech heard a voice last spoke, by voice
    /// recognition's own clock (so its lag doesn't count). Pure, unit tested.
    nonisolated static func behindLatest(_ id: String, in segments: [VoiceSegment]) -> TimeInterval? {
        guard let mine = segments.filter({ $0.speakerID == id }).map(\.end).max(),
              let latest = segments.map(\.end).max() else { return nil }
        return latest - mine
    }

    /// Talking now, or the last voice heard: a fair time to ask who it is.
    private func isFreshForAsking(_ id: String) -> Bool {
        guard let behind = Self.behindLatest(id, in: voiceSegments), let ago = secondsSinceHeard(id) else { return false }
        // Recognition runs about ten seconds behind; any older and someone
        // else may already be talking.
        return behind <= 3 && ago <= 13
    }

    /// Someone else has been talking for a while, or nobody for long: a card
    /// about this voice would be answered about the wrong person.
    private func isStaleForAsking(_ id: String) -> Bool {
        guard let behind = Self.behindLatest(id, in: voiceSegments), let ago = secondsSinceHeard(id) else { return true }
        // The other side is talking, but not (as far as recognition has got) them.
        let othersTalking = recorder?.othersMeter.isSpeaking() ?? false
        return behind > 8 || ago > 35 || (othersTalking && ago > 16)
    }

    /// Puts away a Who's this? card once its voice has gone quiet (unless
    /// you're typing). It comes back when they talk again.
    private func parkStaleQuestion() {
        guard let asking = askingWho, isStaleForAsking(asking.speakerID), !answerHasText,
              Date().timeIntervalSince(lastAnswerTyping ?? .distantPast) > 10,
              !(asking.byYou && Date().timeIntervalSince(asking.askedAt) < 20) else { return }
        logDecision("parked", voice: asking.speakerID)
        parkedAt[asking.speakerID] = Date()
        askTimeout?.cancel()
        askingWho = nil
    }

    /// Starts (again) the minute "Who's this?" waits before moving on.
    func restartAskTimeout() {
        askTimeout?.cancel()
        guard let id = askingWho?.speakerID else { return }
        askTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.askTimeoutSeconds))
            guard !Task.isCancelled, let self, self.askingWho?.speakerID == id else { return }
            self.deferVoice()
        }
    }

    /// A name said just before this voice first spoke, or by the voice itself.
    private func nameHint(for speakerID: String) -> String? {
        guard let first = voiceSegments.first(where: { $0.speakerID == speakerID })?.start else { return nil }
        let lines = transcript?.segments ?? []
        let own = lines.filter { segment in
            segment.speaker == CallRecorder.othersLabel
                && SpeakerAssigner.speaker(for: CallTranscript.spokenRange(of: segment), in: voiceSegments) == speakerID
        }.prefix(3).map(\.text)
        let before = lines.filter { segment in
            let spoken = CallTranscript.spokenRange(of: segment)
            return spoken.upperBound <= first + 1 && spoken.upperBound >= first - 20
        }.map(\.text)
        return NameHints.guess(own: Array(own), before: before, taken: Array(Set(namesThisCall.values)))
    }

    /// Something the voice said recently, to help you recognise them.
    /// What a voice said most recently (about the last 40 words), so you can
    /// tell who it is. Kept up to date while Who's this? is showing.
    private func sample(for speakerID: String) -> String {
        var words: [String] = []
        for segment in (transcript?.segments ?? []).reversed() where segment.speaker == CallRecorder.othersLabel {
            guard SpeakerAssigner.speaker(for: CallTranscript.spokenRange(of: segment), in: voiceSegments) == speakerID else { continue }
            words.insert(contentsOf: segment.text.split(separator: " ").map(String.init), at: 0)
            if words.count >= Self.sampleWords { break }
        }
        let recent = words.suffix(Self.sampleWords).joined(separator: " ")
        return words.count > Self.sampleWords ? "…" + recent : recent
    }

    /// How much of what a new voice is saying Who's this? shows.
    static let sampleWords = 40

    /// Saves the name for the voice being asked about, and remembers it for future calls.
    func nameVoice(_ name: String) {
        guard let asking = askingWho else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return deferVoice() }
        askingWho = nil
        askTimeout?.cancel()
        assign([asking.speakerID], name: trimmed, learnFrom: asking.speakerID)
    }

    /// A one-tap suggestion on "Who's this?": a name, or "Same person as AJ"
    /// (joins the new voice to that voice on this call).
    func choose(_ suggestion: NameSuggestion) {
        if let other = suggestion.joins, let name = namesThisCall[other] {
            if let asking = askingWho { logDecision("joined", voice: asking.speakerID, name: name) }
            nameVoice(name)
        } else {
            nameVoice(suggestion.name)
        }
    }

    /// Kept for older callers: joins the voice being asked about to someone on the call.
    func joinAskingVoice(to speakerID: String) {
        guard let name = namesThisCall[speakerID] else { return }
        nameVoice(name)
    }

    /// "Yes, it's Jordan" on a "Jordan?" chip: the guess becomes a name you
    /// gave, and Warble learns the voice.
    func confirmVoice(_ speakerID: String) {
        guard isRecording, let name = namesThisCall[speakerID] else { return }
        let guessed = namesThisCall.filter {
            $0.value.caseInsensitiveCompare(name) == .orderedSame && nameConfidence[$0.key] == .tentative
        }.map(\.key)
        guard !guessed.isEmpty else { return }
        let latest = voiceSegments.last { guessed.contains($0.speakerID) }?.speakerID ?? guessed[0]
        assign(guessed.sorted(), name: name, learnFrom: latest)
    }

    /// Adds a line to this call's decision log.
    private func logDecision(_ event: String, voice: String, name: String? = nil, distance: Float? = nil,
                     confidence: NameConfidence? = nil) {
        guard isRecording else { return }
        let at = recordingStarted.map { Date().timeIntervalSince($0) } ?? 0
        decisions.append(VoiceLog.Decision(at: at, voice: voice, event: event, name: name, distance: distance,
                                           confidence: confidence))
    }

    /// Whether a voice other than `id` already shows `name`, sure or guessed.
    /// A guess ("Matt?") may only go to one voice, and never next to a voice
    /// that is Matt for sure: that would show two Matts for one person.
    private func nameTaken(_ name: String, except id: String) -> Bool {
        namesThisCall.contains { $0.key != id && $0.value.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Takes the guess `name` off every voice but `kept`, now that a voice is
    /// that person for sure. Those voices are asked about instead.
    private func dropGuesses(of name: String, except kept: [String]) {
        for (id, other) in namesThisCall where !kept.contains(id) && nameConfidence[id] == .tentative
            && other.caseInsensitiveCompare(name) == .orderedSame {
            namesThisCall[id] = nil
            nameConfidence[id] = nil
        }
    }

    /// Gives `ids` a name you chose, learns the voice (from `learnFrom`) and
    /// keeps what's needed to undo it.
    /// `learn`: remember the voice for future calls now. A chip click doesn't:
    /// the call's save learns everyone named from their whole-call voice.
    private func assign(_ ids: [String], name: String, learnFrom: String, learn: Bool = true) {
        var naming = Naming(voiceIDs: ids, name: name, previousNames: [:], previousConfidence: [:], learned: nil)
        for id in ids {
            logDecision("named", voice: id, name: name, confidence: .confirmed)
            naming.previousNames[id] = namesThisCall[id]
            naming.previousConfidence[id] = nameConfidence[id]
            namesThisCall[id] = name
            nameConfidence[id] = .confirmed
            skippedVoices.remove(id)
            deferredVoices.remove(id)
        }
        dropGuesses(of: name, except: ids)
        blockedNames.remove(name.lowercased())   // you gave this name yourself
        lastNaming = naming
        refreshLiveSpeakers()
        let namingID = naming.id
        guard learn else { return askAboutNextUnknownVoice() }
        let speakers = recorder?.speakers
        let prints = splitter
        Task { [weak self] in
            // How this voice sounded on this call, not the engine's blend, so
            // the right voice is remembered for next time.
            if let speakers, let embedding = await Self.fingerprint(learnFrom, prints, speakers),
               let self, let label = self.voices.remember(name: name, embedding: embedding) {
                if self.undoneNamings.contains(namingID) {
                    self.voices.unlearn(label)   // undone while it was being learned
                } else {
                    if self.lastNaming?.id == namingID { self.lastNaming?.learned = label }
                    self.liveLearned[name.lowercased(), default: []].append(label)
                }
            }
            self?.askAboutNextUnknownVoice()
        }
    }

    /// Undo for the last name you gave: the voices go back to what they were
    /// and what Warble learned from it is taken back out. A voice left with
    /// no name is asked about again.
    func undoLastNaming() {
        guard let naming = lastNaming else { return }
        lastNaming = nil
        for id in naming.voiceIDs {
            logDecision("undone", voice: id, name: naming.name)
            namesThisCall[id] = naming.previousNames[id]
            nameConfidence[id] = naming.previousConfidence[id]
        }
        if let label = naming.learned {
            voices.unlearn(label)
            liveLearned[naming.name.lowercased()]?.removeAll { $0 == label }
        } else {
            undoneNamings.insert(naming.id)
        }
        refreshLiveSpeakers()
        if let id = naming.voiceIDs.first(where: { namesThisCall[$0] == nil }), isRecording {
            askTimeout?.cancel()
            askingWho = nil
            ask(about: id, excluding: naming.name)
        }
    }

    /// "No, someone else" on a chip: the person talking now isn't them.
    /// For a guess ("Jordan?"), the whole voice loses the guessed name and
    /// Warble asks who it is. For a name you gave or Warble was sure of,
    /// their recent speech becomes a voice of its own and Warble asks who it
    /// is; everything said before keeps the old name (check it after the
    /// call). Either way the rejected name isn't suggested.
    func relabelVoice(_ speakerID: String) {
        guard isRecording, !["you", "others", "more"].contains(speakerID) else { return }
        // One person can be several voices; use the one heard most recently.
        let name = voiceName(speakerID)
        let latest = voiceSegments.last { voiceName($0.speakerID) == name }?.speakerID ?? speakerID
        askTimeout?.cancel()
        askingWho = nil
        if nameConfidence[latest] == .tentative {
            namesThisCall[latest] = nil
            nameConfidence[latest] = nil
            voicesChecked.insert(latest)
            checkedAtTalk[latest] = .infinity   // you said who it isn't; ask, don't guess
            skippedVoices.remove(latest)
            ask(about: latest, excluding: name)
        } else if let split = splitter.splitRecent(of: latest) {
            voicesChecked.insert(split)
            checkedAtTalk[split] = .infinity
            ask(about: split, excluding: name)
        } else {
            skippedVoices.remove(latest)
            ask(about: latest, excluding: name)
        }
        refreshLiveSpeakers()
    }

    // MARK: - Fixing a wrong name

    /// The people on file, less any name you've said is wrong on this call. Pure, unit tested.
    nonisolated static func withoutBlocked(_ known: [Voiceprint], _ blocked: Set<String>) -> [Voiceprint] {
        blocked.isEmpty ? known : known.filter { !blocked.contains($0.name.lowercased()) }
    }

    /// The voices behind a chip: every voice with its name (the voice engine
    /// can hear one person as several voices, and the chip shows them as one),
    /// or just that voice when it has no name. Pure, unit tested.
    nonisolated static func voicesShown(as chipID: String, names: [String: String]) -> [String] {
        guard let name = names[chipID] else { return [chipID] }
        return names.filter { $0.value.caseInsensitiveCompare(name) == .orderedSame }.map(\.key).sorted()
    }

    /// Click a name chip: its name box opens straight away. Nothing waits for
    /// voice recognition, because the fix is about the chip, not about
    /// whoever happens to be talking.
    func startFixing(_ chipID: String) {
        guard isRecording, !["you", "others", "more"].contains(chipID),
              voiceSegments.contains(where: { $0.speakerID == chipID }) else { return }
        // The voice already being asked about has its own box.
        if askingWho?.speakerID == chipID { return }
        if fixing?.speakerID == chipID { return cancelFixing() }   // a second click closes it
        let shown = voiceName(chipID)
        let isNamed = namesThisCall[chipID] != nil
        // A different "Who's this?" steps aside, and comes back afterwards.
        askTimeout?.cancel()
        askingWho = nil
        fixing = FixingVoice(speakerID: chipID, shownAs: shown, isNamed: isNamed)
        logDecision("fix-open", voice: chipID, name: shown)
        panel?.takeKeyboard()
        // One-tap answers: a name heard said, people on file it sounds like,
        // then people on this call ("Same person as Ann").
        let ids = Self.voicesShown(as: chipID, names: namesThisCall)
        let latest = voiceSegments.last { ids.contains($0.speakerID) }?.speakerID ?? chipID
        let unwanted = blockedNames.union([shown.lowercased()])
        let hint = nameHint(for: latest).flatMap { unwanted.contains($0.lowercased()) ? nil : $0 }
        fixing?.suggestions = NameSuggestion.build(hint: hint, candidates: [], onCall: [])
        guard let speakers = recorder?.speakers else { return }
        let prints = splitter
        let known = Self.withoutBlocked(voices.voices, blockedNames)
        let others = namesThisCall.filter { !ids.contains($0.key) && nameConfidence[$0.key] != .tentative }
        Task { [weak self] in
            guard let embedding = await Self.fingerprint(latest, prints, speakers) else { return }
            let whole = prints.callPrint(for: latest, atLeast: 2) ?? embedding
            var onCall: [(name: String, voiceID: String, distance: Float)] = []
            for (otherID, name) in others {
                if let other = await Self.fingerprint(otherID, prints, speakers) {
                    onCall.append((name, otherID, VoiceMatcher.distance(embedding, other)))
                }
            }
            let onCallNames = Set(others.values.map { $0.lowercased() })
            let candidates = VoiceMatcher.candidates(whole, known: known, limit: 3).filter {
                !onCallNames.contains($0.name.lowercased()) && !unwanted.contains($0.name.lowercased())
            }
            let close = onCall.filter { $0.distance <= VoiceMatcher.candidateDistance && !unwanted.contains($0.name.lowercased()) }
            guard let self, self.fixing?.speakerID == chipID else { return }
            // At most two from file, so someone on the call can show too.
            self.fixing?.suggestions = NameSuggestion.build(hint: hint, candidates: Array(candidates.prefix(2)),
                                                            onCall: close)
        }
    }

    /// Esc or Cancel on the name box.
    func cancelFixing() {
        guard fixing != nil else { return }
        fixing = nil
        returnKeyboard()
        askAboutNextUnknownVoice()
    }

    /// The right name for the chip in the name box. Everything its voice said
    /// on this call, before and after now, becomes theirs (live, in the saved
    /// transcript and in the summary), and the wrong name isn't used again
    /// on this call. Nothing is learned until the call is saved.
    /// - `justNow`: "Just what's said now": two people got lumped under one
    ///   name. Only the latest turn becomes `name`; what was said before
    ///   keeps the chip's name, and that name isn't blocked.
    func fixName(_ name: String, justNow: Bool = false) {
        guard let fix = fixing else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        fixing = nil
        if justNow {
            renameLatestTurn(fix.speakerID, to: trimmed, shownAs: fix.shownAs)
        } else {
            rename(fix.speakerID, to: trimmed)
        }
        returnKeyboard()
    }

    /// A one-tap answer in the name box ("Tarun", "Same person as Ann").
    func fixName(with suggestion: NameSuggestion, justNow: Bool = false) {
        fixName(suggestion.joins.flatMap { namesThisCall[$0] } ?? suggestion.name, justNow: justNow)
    }

    /// "Just what's said now": the chip's latest turn becomes a voice of its
    /// own named `name` (this replaces the old "+ New" button). Undo gives
    /// that turn back no name, and Warble asks who it is.
    private func renameLatestTurn(_ chipID: String, to name: String, shownAs: String) {
        guard isRecording else { return }
        let ids = Self.voicesShown(as: chipID, names: namesThisCall)
        let latest = voiceSegments.last { ids.contains($0.speakerID) }?.speakerID ?? chipID
        guard let split = splitter.splitRecent(of: latest) else {
            // Too little to split off (one short turn): it's all that voice said.
            logDecision("fix-now-unsplit", voice: latest, name: name)
            rename(chipID, to: name)
            return
        }
        var record = beginFix([split], oldName: shownAs)
        record.newName = name
        logDecision("fixed-now", voice: split, name: name, confidence: .confirmed)
        namesThisCall[split] = name
        nameConfidence[split] = .confirmed
        skippedVoices.remove(split)
        deferredVoices.remove(split)
        voicesChecked.insert(split)
        checkedAtTalk[split] = .infinity   // you said who it is; no second-guessing
        blockedNames.remove(name.lowercased())
        dropGuesses(of: name, except: [split])
        finishFix(record)
    }

    private func rename(_ chipID: String, to name: String) {
        guard isRecording else { return }
        let ids = Self.voicesShown(as: chipID, names: namesThisCall)
        let old = namesThisCall[chipID]
        if let old, old.caseInsensitiveCompare(name) == .orderedSame, nameConfidence[chipID] == .confirmed { return }
        var record = beginFix(ids, oldName: old ?? voiceName(chipID))
        record.newName = name
        for id in ids {
            logDecision("fixed", voice: id, name: name, confidence: .confirmed)
            namesThisCall[id] = name
            nameConfidence[id] = .confirmed
            skippedVoices.remove(id)
            deferredVoices.remove(id)
            voicesChecked.insert(id)
            checkedAtTalk[id] = .infinity   // you said who it is; no second-guessing
        }
        if let old, old.caseInsensitiveCompare(name) != .orderedSame { block(old) }
        blockedNames.remove(name.lowercased())   // you gave this name yourself
        dropGuesses(of: name, except: ids)
        finishFix(record)
    }

    /// ✕ on a chip, or "Not on this call": that name comes off the call. Each
    /// of its voices is compared again with the people who are on the call
    /// (and on file, less that name) and goes to whoever it clearly sounds
    /// like. Anything still unclear is "Speaker 3", named in the after-call
    /// check, never under the removed name.
    func removeFromCall(_ chipID: String) {
        guard isRecording, let old = namesThisCall[chipID] else { return }
        if fixing != nil {
            fixing = nil
            returnKeyboard()
        }
        let ids = Self.voicesShown(as: chipID, names: namesThisCall)
        let record = beginFix(ids, oldName: old)
        let talk = SpeakerAssigner.talkTime(voiceSegments)
        for id in ids {
            logDecision("removed", voice: id, name: old)
            namesThisCall[id] = nil
            nameConfidence[id] = nil
            // Named after the call, not asked about now.
            skippedVoices.insert(id)
            deferredVoices.insert(id)
            voicesChecked.insert(id)
            // Checked again as they say more (without the removed name).
            checkedAtTalk[id] = talk[id] ?? 0
            if askingWho?.speakerID == id {
                askingWho = nil
                askTimeout?.cancel()
            }
        }
        block(old)
        finishFix(record)
        rematch(ids)
    }

    /// Takes a name off this call for good: not guessed again, and what
    /// Warble learned of that name from this call's voices is taken back out.
    private func block(_ name: String) {
        blockedNames.insert(name.lowercased())
        for label in liveLearned[name.lowercased()] ?? [] { voices.unlearn(label) }
        liveLearned[name.lowercased()] = nil
    }

    private func beginFix(_ ids: [String], oldName: String) -> NameFix {
        var record = NameFix(oldName: oldName, newName: nil, voiceIDs: ids, previousNames: [:], previousConfidence: [:],
                             previousCheckedAt: [:], previouslySkipped: skippedVoices.intersection(ids),
                             previouslyDeferred: deferredVoices.intersection(ids), blockedBefore: blockedNames)
        for id in ids {
            record.previousNames[id] = namesThisCall[id]
            record.previousConfidence[id] = nameConfidence[id]
            record.previousCheckedAt[id] = checkedAtTalk[id]
        }
        return record
    }

    private func finishFix(_ record: NameFix) {
        lastNaming = nil
        lastFix = record
        fixUndoTimer?.cancel()
        fixUndoTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.fixUndoSeconds))
            guard !Task.isCancelled, let self, self.lastFix?.id == record.id else { return }
            self.lastFix = nil
        }
        refreshLiveSpeakers()
        askAboutNextUnknownVoice()
    }

    /// Compares removed voices again with the people on the call and on file.
    private func rematch(_ ids: [String]) {
        guard let speakers = recorder?.speakers else { return }
        let prints = splitter
        let known = Self.withoutBlocked(voices.voices, blockedNames)
        let named = namesThisCall.filter { !ids.contains($0.key) && nameConfidence[$0.key] != .tentative }
        let thisCall = recordingStarted
        Task { [weak self] in
            var onCall: [Voiceprint] = []
            for (otherID, name) in named {
                if let other = await Self.fingerprint(otherID, prints, speakers) {
                    onCall.append(Voiceprint(name: name, embedding: other))
                }
            }
            var found: [String: VoiceGuess] = [:]
            for id in ids {
                guard let embedding = await Self.fingerprint(id, prints, speakers) else { continue }
                let wholeCall = prints.callPrint(for: id, atLeast: 2)
                if let guess = VoiceMatcher.guessInCall(embedding, onCall: onCall, saved: known, heard: wholeCall),
                   guess.confidence != .tentative {
                    found[id] = guess
                }
            }
            // A voice named meanwhile (or put back by Undo) keeps that name.
            guard let self, self.isRecording, self.recordingStarted == thisCall else { return }
            for (id, guess) in found where self.namesThisCall[id] == nil && !self.blockedNames.contains(guess.name.lowercased()) {
                self.logDecision("rematched", voice: id, name: guess.name, distance: guess.distance, confidence: guess.confidence)
                self.namesThisCall[id] = guess.name
                self.nameConfidence[id] = guess.confidence
                self.deferredVoices.remove(id)
            }
            self.refreshLiveSpeakers()
        }
    }

    /// Undo on the card: the last fix is put back as it was.
    func undoLastFix() {
        guard let fix = lastFix else { return }
        lastFix = nil
        fixUndoTimer?.cancel()
        for id in fix.voiceIDs {
            logDecision("fix-undone", voice: id, name: fix.oldName)
            namesThisCall[id] = fix.previousNames[id]
            nameConfidence[id] = fix.previousConfidence[id]
            checkedAtTalk[id] = fix.previousCheckedAt[id]
            if fix.previouslySkipped.contains(id) { skippedVoices.insert(id) } else { skippedVoices.remove(id) }
            if fix.previouslyDeferred.contains(id) { deferredVoices.insert(id) } else { deferredVoices.remove(id) }
        }
        blockedNames = fix.blockedBefore
        refreshLiveSpeakers()
    }

    /// A chip click waiting for voice recognition to catch up. Recognition
    /// runs several seconds behind the call, so the click is about whoever
    /// was talking when you clicked, found once their speech has been heard.
    struct PendingMove: Equatable {
        /// The chip clicked; nil for "+ New".
        var personID: String?
        /// Seconds into the call.
        var at: TimeInterval
        var clicked = Date()
    }
    @Published private(set) var pendingMove: PendingMove?
    /// The voice the last click moved, so a quick second click corrects it
    /// instead of splitting it again.
    private var lastMove: (voice: String, at: Date)?
    /// How long a click waits for recognition before it's dropped.
    static let pendingMoveLimit: TimeInterval = 30
    /// By this long after a click, recognition has gone past it (it works in
    /// ten-second chunks), even if nobody on the other side spoke since.
    static let recognitionLag: TimeInterval = 15

    /// The voice heard at `moment`: one talking then, else the one that had
    /// just stopped (a click comes as someone finishes). Pure, unit tested.
    nonisolated static func voice(at moment: TimeInterval, in segments: [VoiceSegment]) -> String? {
        let window = (moment - 0.5)...(moment + 0.5)
        let overlapping = segments.filter { $0.start < window.upperBound && $0.end > window.lowerBound }
        if let best = overlapping.max(by: {
            min($0.end, window.upperBound) - max($0.start, window.lowerBound)
                < min($1.end, window.upperBound) - max($1.start, window.lowerBound)
        }) { return best.speakerID }
        return segments.filter { $0.end <= moment && moment - $0.end <= 3 }.max { $0.end < $1.end }?.speakerID
    }

    /// Whether `voice`'s latest turn is the one heard at `moment`: it runs on
    /// from then with nobody else in between and no pause over 1.5 s (the
    /// turn as `VoiceSplitter.splitRecent` takes it). Only then is moving its
    /// latest turn moving the person you clicked about. In a long turn the
    /// splitter moves only its last 12 seconds; that's still them, and the
    /// earlier part can be fixed after the call. Pure, unit tested.
    nonisolated static func latestTurnCovers(_ voice: String, at moment: TimeInterval, in segments: [VoiceSegment]) -> Bool {
        let ordered = segments.sorted { $0.start < $1.start }
        guard let first = ordered.firstIndex(where: { $0.speakerID == voice && $0.end >= moment - 3 }),
              ordered[first].start <= moment + 0.5 else { return false }
        var end = ordered[first].end
        for next in ordered[(first + 1)...] {
            guard next.speakerID == voice, next.start - end <= 1.5 else { return false }   // someone else, or a pause
            end = max(end, next.end)
        }
        return true
    }
    /// A click comes a moment after you hear who's talking.
    static let clickDelay: TimeInterval = 1

    /// One click on a person's chip: whoever was talking when you clicked is
    /// them. A new voice joins them; a voice that was someone else has just
    /// that turn moved (what it said before keeps its name). Clicking another
    /// chip soon after corrects it. Nothing is learned for future calls until
    /// the call is saved.
    func moveCurrentSpeech(to personID: String) {
        guard isRecording, namesThisCall[personID] != nil else { return }
        queueMove(personID)
    }

    /// "+ New": whoever was talking when you clicked is someone not on the chips yet.
    func newPersonTalking() {
        guard isRecording else { return }
        queueMove(nil)
    }

    private func queueMove(_ personID: String?) {
        guard let started = recordingStarted else { return }
        pendingMove = PendingMove(personID: personID, at: max(0, Date().timeIntervalSince(started) - Self.clickDelay))
        resolvePendingMove()
    }

    /// Applies the waiting click once recognition has heard that moment.
    private func resolvePendingMove() {
        guard let move = pendingMove, isRecording else { return }
        if Date().timeIntervalSince(move.clicked) > Self.pendingMoveLimit {
            pendingMove = nil
            logDecision("move-dropped", voice: "", name: move.personID.flatMap { namesThisCall[$0] })
            return
        }
        // Heard yet? Either speech reaches the click, or long enough has passed
        // for recognition to have gone past it (it sends nothing for silence).
        let heardUpTo = voiceSegments.map(\.end).max() ?? 0
        guard heardUpTo >= move.at || Date().timeIntervalSince(move.clicked) >= Self.recognitionLag else { return }
        pendingMove = nil
        // Only voices with a chip (or being asked about): never a cough or an echo.
        let talk = SpeakerAssigner.talkTime(voiceSegments)
        let shown = voiceSegments.filter {
            (talk[$0.speakerID] ?? 0) >= VoiceSplitter.onShowSeconds || $0.speakerID == askingWho?.speakerID
        }
        guard let voice = Self.voice(at: move.at, in: shown) else {
            logDecision("move-nobody", voice: "")
            return
        }
        let correcting = lastMove.map { $0.voice == voice && Date().timeIntervalSince($0.at) < Self.pendingMoveLimit } ?? false
        // A named voice (that you didn't just move) has only its turn at the
        // click moved, and only when its latest turn is that one.
        // Clicking the person who's already showing changes nothing.
        if let id = move.personID, let target = namesThisCall[id],
           namesThisCall[voice]?.caseInsensitiveCompare(target) == .orderedSame { return }
        var moved = voice
        if namesThisCall[voice] != nil && !correcting {
            guard Self.latestTurnCovers(voice, at: move.at, in: voiceSegments), let split = splitter.splitRecent(of: voice) else {
                logDecision("move-unsplit", voice: voice, name: move.personID.flatMap { namesThisCall[$0] })
                return
            }
            moved = split
        }
        guard let personID = move.personID else {
            // + New: ask who the voice heard at the click is.
            let excluded = namesThisCall[voice]
            voicesChecked.insert(moved)
            checkedAtTalk[moved] = .infinity
            skippedVoices.remove(moved)
            deferredVoices.remove(moved)
            askTimeout?.cancel()
            ask(about: moved, excluding: excluded)
            refreshLiveSpeakers()
            return
        }
        guard let target = namesThisCall[personID] else { return }
        if namesThisCall[moved]?.caseInsensitiveCompare(target) == .orderedSame { return }
        voicesChecked.insert(moved)
        checkedAtTalk[moved] = .infinity   // you said who it is; no second-guessing
        if askingWho?.speakerID == voice || askingWho?.speakerID == moved {
            askingWho = nil
            askTimeout?.cancel()
        }
        lastMove = (moved, Date())
        logDecision("moved", voice: moved, name: target)
        assign([moved], name: target, learnFrom: moved, learn: false)
    }

    /// "Name the one talking now" on a "Jordan ×2" chip: asks who the voice
    /// heard most recently under that name is.
    func askAboutSharedName(_ speakerID: String) {
        guard isRecording else { return }
        let name = voiceName(speakerID)
        guard let latest = voiceSegments.last(where: { voiceName($0.speakerID) == name })?.speakerID else { return }
        askTimeout?.cancel()
        askingWho = nil
        ask(about: latest)
    }

    /// After you answer "Who's this?", the keyboard goes back to the call:
    /// the card stops taking typing, and if Warble became the active app the
    /// call app is brought back.
    func returnKeyboard() {
        panel?.giveUpKeyboard()
        guard NSApp.isActive, let app = callApp else { return }
        let running = NSWorkspace.shared.runningApplications.first { running in
            app.bundlePrefixes.contains { running.bundleIdentifier?.lowercased().hasPrefix($0) == true }
        }
        running?.activate()
    }

    /// How long ago a voice last spoke, or nil if Warble can't tell.
    func secondsSinceHeard(_ speakerID: String) -> TimeInterval? {
        guard let started = recordingStarted,
              let end = voiceSegments.filter({ $0.speakerID == speakerID }).map(\.end).max() else { return nil }
        return max(0, Date().timeIntervalSince(started) - end)
    }

    /// A voice's fingerprint from this call: Warble's own (see VoiceSplitter),
    /// else the voice engine's.
    nonisolated static func fingerprint(_ id: String, _ splitter: VoiceSplitter,
                                        _ speakers: SpeakerIdentifier) async -> [Float]? {
        if let print = splitter.fingerprint(for: id) { return print }
        return await speakers.embedding(for: id)
    }

    /// "Ask me after the call" (also Esc, or a minute with no answer): this
    /// voice is named in the after-call check instead.
    func deferVoice() {
        guard let asking = askingWho else { return }
        askTimeout?.cancel()
        logDecision(askingPaused ? "paused" : "skipped", voice: asking.speakerID)
        skippedVoices.insert(asking.speakerID)
        deferredVoices.insert(asking.speakerID)
        askingWho = nil
        askAboutNextUnknownVoice()
    }

    func skipVoice() { deferVoice() }

    /// "Don't ask during this call": every voice left is named after the call.
    func pauseAsking() {
        askingPaused = true
        deferVoice()
    }

    /// The name to show for a transcript line, using that call's own voices and names.
    private func label(for segment: CallTranscript.Segment, voices heard: [VoiceSegment],
                       names: [String: String]) -> String {
        guard segment.speaker == CallRecorder.othersLabel,
              let id = SpeakerAssigner.speaker(for: CallTranscript.spokenRange(of: segment), in: heard)
        else { return segment.speaker }
        return voiceName(id, voices: heard, names: names)
    }

    /// A voice's name on the call being transcribed now.
    private func voiceName(_ id: String) -> String {
        voiceName(id, voices: voiceSegments, names: namesThisCall)
    }

    /// A voice's name: given on that call, remembered from earlier calls, or "Speaker 2".
    private func voiceName(_ id: String, voices heard: [VoiceSegment], names: [String: String]) -> String {
        if let name = names[id] { return name }
        var unknown: [String] = []
        for speaker in heard.map(\.speakerID)
        where !unknown.contains(speaker) && names[speaker] == nil {
            unknown.append(speaker)
        }
        let number = (unknown.firstIndex(of: id) ?? 0) + 2
        return "Speaker \(number)"
    }

    // MARK: - Summary

    /// Whether to write a summary, so the note can say one is on its way (or why not).
    private func initialSummaryState(for transcript: CallTranscript) -> CallSummaryState {
        guard CallSummariser.isWorthSummarising(transcript) else { return .none }
        guard CallSummariser.canSummarise else {
            return .failed(SmartCleanup.unavailableReason ?? "Apple Intelligence isn't available on this Mac.")
        }
        return .pending
    }

    /// Writes the summary in the background, then adds it to the saved note.
    /// The transcript is already saved, and filing carries on meanwhile.
    private func summarise(_ transcript: CallTranscript, savedAt url: URL) {
        let terms = lexicon.recognitionHints
        Task { [weak self] in
            let outcome = await Task.detached(priority: .utility) {
                await CallSummariser.summarise(transcript, terms: terms)
            }.value
            guard let self else { return }
            let written = self.addSummary(outcome.state, to: transcript, savedAt: url)
            // Claude couldn't answer (e.g. its usage limit): Apple's draft is in
            // the note for now, and Warble asks Claude again later.
            if outcome.retryWithClaude, let written {
                self.summaryQueue.add(transcript, terms: terms, savedAt: written, problem: outcome.claudeProblem)
            }
        }
    }

    /// Adds the summary to the saved note, and says where the note is.
    @discardableResult
    private func addSummary(_ result: CallSummaryState, to call: CallTranscript, savedAt url: URL) -> URL? {
        // Usually the call is still the last one saved; it may have been moved
        // to another folder since, so use where it is now.
        let corrections = result.summary?.corrections ?? []
        if var saved = lastSaved, saved.transcript.started == call.started, saved.transcript.appName == call.appName {
            saved.transcript.summary = result
            saved.transcript.apply(corrections)
            lastSaved = saved
            if transcript?.started == call.started { transcript = saved.transcript }
            guard (try? saved.transcript.markdown.write(to: saved.url, atomically: true, encoding: .utf8)) != nil else { return nil }
            return saved.url
        }
        // A newer call has been saved since. Find this one's note by name.
        guard let current = locate(url) else { return nil }
        var updated = call
        updated.summary = result
        updated.apply(corrections)
        let folder = current.deletingLastPathComponent().standardizedFileURL.path
        let calls = callsFolder.standardizedFileURL.path
        if folder.hasPrefix(calls + "/") { updated.category = String(folder.dropFirst(calls.count + 1)) }
        guard (try? updated.markdown.write(to: current, atomically: true, encoding: .utf8)) != nil else { return nil }
        return current
    }

    /// Claude has replaced Apple's draft in a note (see SummaryQueue). If it's
    /// the call on the card, keep its summary in step, so renaming or filing
    /// it doesn't bring the draft back.
    private func summaryReplaced(_ entry: SummaryQueue.Entry, _ summary: CallSummary) {
        guard var saved = lastSaved, saved.transcript.started == entry.started,
              saved.transcript.appName == entry.appName else { return }
        saved.transcript.summary = .done(summary)
        saved.transcript.apply(summary.corrections)
        if let moved = summaryQueue.locate(entry) { saved.url = moved }
        lastSaved = saved
        if transcript?.started == entry.started { transcript = saved.transcript }
    }

    /// Where a saved note is now: the same place, or another folder under Calls.
    private func locate(_ url: URL) -> URL? {
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let enumerator = FileManager.default.enumerator(at: callsFolder, includingPropertiesForKeys: nil) else { return nil }
        return enumerator.compactMap { $0 as? URL }.first { $0.lastPathComponent == url.lastPathComponent }
    }

    // MARK: - Filing

    /// Gives the last saved call your own name ("Orchestrate sandbox review");
    /// the note becomes "2026-11-03 1229 Orchestrate sandbox review.md".
    func renameCall(_ name: String) {
        guard var saved = lastSaved else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != saved.transcript.customName else { return }
        saved.transcript.customName = trimmed
        do {
            let url = try save(saved.transcript)
            if url != saved.url { try? FileManager.default.removeItem(at: saved.url) }
            lastSaved = (url, saved.transcript, saved.features)
            transcript = saved.transcript
            state = .saved(url)
        } catch {
            lastError = "Couldn't rename the transcript: \(error.localizedDescription)"
            showErrorBriefly()
        }
    }

    /// Moves the last saved call into `folder` (a path under Calls, e.g.
    /// "1-1s/Sarah Jones") and remembers the choice for next time.
    func file(into folder: String) {
        guard let saved = lastSaved else { return }
        let cleaned = FolderName.clean(folder)
        guard !cleaned.isEmpty else { return leaveUnfiled() }
        if cleaned == saved.transcript.category {
            filing.learn(saved.features, folder: cleaned)
            filedNote = "Filed in \(cleaned)."
            state = .saved(saved.url)
            scheduleHide(after: 6)
            return
        }
        var moved = saved.transcript
        moved.category = cleaned
        do {
            let url = try save(moved)
            if url != saved.url { try? FileManager.default.removeItem(at: saved.url) }
            filing.learn(saved.features, folder: cleaned)
            lastSaved = (url, moved, saved.features)
            transcript = moved
            filedNote = "Filed in \(cleaned). Warble will remember this."
            state = .saved(url)
            scheduleHide(after: 8)
        } catch {
            lastError = "Couldn't move the transcript: \(error.localizedDescription)"
            state = .idle
            showErrorBriefly()
        }
    }

    /// Keeps the last call in Unfiled.
    func leaveUnfiled() {
        guard let saved = lastSaved else { state = .idle; return }
        if saved.transcript.category != "Unfiled" {
            file(into: "Unfiled")
            return
        }
        filedNote = "Left in Unfiled."
        state = .saved(saved.url)
        scheduleHide(after: 6)
    }

    /// Asks again where the last call should go ("Change folder").
    func changeFolder() {
        guard let saved = lastSaved else { return }
        hideTask?.cancel()
        filingSuggestions = filing.suggestions(for: saved.features)
            .filter { $0.folder != saved.transcript.category }
        state = .filing(saved.url)
    }

    // MARK: - Saving

    static var recordingsFolder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return support.appendingPathComponent("Warble/Recordings", isDirectory: true)
    }

    var callsFolder: URL {
        URL(fileURLWithPath: appState.masterFolderPath).appendingPathComponent("Calls", isDirectory: true)
    }

    private func save(_ transcript: CallTranscript) throws -> URL {
        let folder = callsFolder.appendingPathComponent(transcript.category, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var url = folder.appendingPathComponent(transcript.fileName)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(transcript.fileName.replacingOccurrences(of: ".md", with: " \(n).md"))
            n += 1
        }
        try transcript.markdown.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: - Pop-up

    /// The card in the top-right corner: "Transcribe this call?", the live card
    /// while a call is transcribed (with "Who's this?"), the end-of-call steps,
    /// the saved transcript, or a problem.
    private var needsPanel: Bool {
        if lastError != nil && state == .idle { return true }
        if askingWho != nil { return true }
        switch state {
        case .asking, .recording, .saving, .saved, .filing: return true
        case .idle: return false
        }
    }

    private func updatePanel() {
        guard needsPanel else {
            panel?.hide()
            return
        }
        if panel == nil { panel = CallPanel(controller: self) }
        panel?.show()
    }

    private func scheduleHide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            if case .saved = self.state { self.state = .idle }
            self.updatePanel()
        }
    }

    /// Shows a problem in the card. It stays until you click OK, so it can't
    /// be missed.
    private func showErrorBriefly() {
        hideTask?.cancel()
        updatePanel()
    }

    func dismissError() {
        lastError = nil
        updatePanel()
    }

    private static func friendly(_ error: Error) -> String {
        let text = error.localizedDescription
        if text.lowercased().contains("declined") || text.lowercased().contains("not authorized")
            || text.lowercased().contains("tcc") {
            return "Warble needs the Screen & System Audio Recording permission to hear the call. Open Warble → Permissions."
        }
        return text
    }
}

/// Voice segments for a call that is finishing, so late arrivals from its
/// speaker recognition don't mix with the next call's.
@MainActor
final class VoiceBox {
    var splitter: VoiceSplitter
    init(_ splitter: VoiceSplitter) { self.splitter = splitter }
}
