import AVFoundation
import Foundation

/// "New call started": where one call really ended and the next began.
/// You usually press it a little after joining the next meeting, so Warble
/// looks back from the press for the switch: the call app letting go of the
/// microphone, a pause on both sides, goodbyes followed by hellos, and voices
/// that weren't on the call before. Everything after the switch moves to the
/// new call. Pure (apart from `copyAudio`), unit tested.
enum CallSwitch {
    struct Cut: Equatable {
        /// Seconds into the call being left.
        var at: TimeInterval
        /// What gave it away, for the call log ("goodbyes, hellos").
        var reason: String
        /// How strongly the clues point at it (see `threshold`).
        var score: Double = 0
    }

    /// Something that happened to the microphone, seconds into the call.
    struct MicMoment: Equatable {
        var at: TimeInterval
        /// `letGo` when the call app let go of the microphone (it does on
        /// leaving a meeting), `changed` for any other change.
        var strength: Double
        static let letGo = 3.0
        static let changed = 1.5
    }

    /// How far back from the press Warble looks.
    static let lookBack: TimeInterval = 180
    /// The shortest pause on both sides that can be the switch.
    static let shortestGap: TimeInterval = 1.5
    /// How much has to point at one pause before anything is moved. One clue
    /// on its own (goodbyes, hellos or new voices) isn't enough; two are, as
    /// is the call app letting go of the microphone.
    static let threshold = 3.0

    /// The switch before `pressed` (seconds into the call), or nil when
    /// nothing clearly points at one: then the call is cut at the press, as
    /// before.
    /// - `lines`: both sides' transcript lines.
    /// - `voices`: who on the other side spoke when.
    /// - `mic`: when the microphone changed hands.
    static func find(pressedAt pressed: TimeInterval, lines: [CallTranscript.Segment],
                     voices: [VoiceSegment], mic: [MicMoment]) -> Cut? {
        var best: Cut?
        // Later wins a tie: the press comes soon after the switch.
        for cut in candidates(upTo: pressed, lines: lines, voices: voices, mic: mic)
        where cut.score >= threshold && (best == nil || cut.score >= best!.score) {
            best = cut
        }
        return best
    }

    /// Every pause in the `lookBack` before `pressed`, scored, earliest first.
    static func candidates(upTo pressed: TimeInterval, lines: [CallTranscript.Segment],
                           voices: [VoiceSegment], mic: [MicMoment]) -> [Cut] {
        let from = max(0, pressed - lookBack)
        var spans = lines.map { line -> (start: TimeInterval, end: TimeInterval) in
            let spoken = CallTranscript.spokenRange(of: line)
            return (spoken.lowerBound, spoken.upperBound)
        }
        spans += voices.map { (start: $0.start, end: $0.end) }
        spans = spans.filter { $0.end > from - 1 && $0.start < pressed }.sorted { $0.start < $1.start }
        // When anyone, on either side, was talking.
        var talking: [(start: TimeInterval, end: TimeInterval)] = []
        for span in spans {
            if let last = talking.last, span.start <= last.end {
                talking[talking.count - 1].end = max(last.end, span.end)
            } else {
                talking.append(span)
            }
        }
        // The pauses, including one running up to the press.
        var gaps: [(start: TimeInterval, end: TimeInterval)] = []
        for (a, b) in zip(talking, talking.dropFirst()) where b.start - a.end >= shortestGap && a.end >= from {
            gaps.append((start: a.end, end: b.start))
        }
        if let last = talking.last, pressed - last.end >= shortestGap, last.end >= from {
            gaps.append((start: last.end, end: pressed))
        }

        var found: [Cut] = []
        for gap in gaps {
            // A longer pause only breaks ties: a pause on its own is often just a pause.
            var score = min(gap.end - gap.start, 8) / 32
            var why: [String] = []
            let micStrength = mic.filter { $0.at >= gap.start - 2 && $0.at <= gap.end + 2 }.map(\.strength).max() ?? 0
            if micStrength > 0 {
                score += micStrength
                why.append(micStrength >= MicMoment.letGo ? "the call app let go of the microphone" : "the microphone changed")
            }
            let before = lines.filter {
                let end = CallTranscript.spokenRange(of: $0).upperBound
                return end <= gap.start + 0.5 && end >= gap.start - 30
            }
            if before.contains(where: { says($0.text, goodbyes) }) {
                score += 2
                why.append("goodbyes")
            }
            let after = lines.filter {
                let start = CallTranscript.spokenRange(of: $0).lowerBound
                return start >= gap.end - 0.5 && start <= gap.end + 30
            }
            if after.contains(where: { says($0.text, hellos) }) {
                score += 2
                why.append("hellos")
            }
            // Nobody heard after the pause had spoken at any point before it.
            let voicesBefore = Set(voices.filter { $0.end <= gap.start + 0.5 }.map(\.speakerID))
            let voicesAfter = Set(voices.filter { $0.start >= gap.end - 0.5 && $0.start <= gap.end + 90 }.map(\.speakerID))
            if !voicesBefore.isEmpty, !voicesAfter.isEmpty, voicesBefore.isDisjoint(with: voicesAfter) {
                score += 1.5
                why.append("new voices")
            }
            why.append(String(format: "a %.0f s pause", gap.end - gap.start))
            // Just before the new call's first words.
            found.append(Cut(at: max(gap.start, gap.end - 0.5), reason: why.joined(separator: ", "), score: score))
        }
        return found
    }

    // MARK: - Noticing a new call by itself

    /// How strongly the clues must point at a switch for Warble to offer a
    /// split by itself: new voices and at least one more clue.
    static let autoThreshold = 3.5
    /// How long the new call must have gone on (as far as voice recognition
    /// has heard) before Warble believes it.
    static let confirmSeconds: TimeInterval = 60
    /// Speech since the switch from voices that were new then, needed to believe it.
    static let newTalkNeeded: TimeInterval = 15
    /// Speech since the switch from voices heard before it, beyond which it
    /// was the same call after all (a little allows for a misheard stretch).
    static let oldTalkAllowed: TimeInterval = 3

    /// A switch to a new call during the recording, once it's clear: the
    /// clues point at a pause (`autoThreshold`), at least `confirmSeconds`
    /// have been heard since, and since then only voices that hadn't spoken
    /// before it have been talking. Nil until then. `notBefore`: pauses at or
    /// before this were the same call (you said so). Pure, unit tested.
    static func newCall(lines: [CallTranscript.Segment], voices: [VoiceSegment], mic: [MicMoment],
                        notBefore: TimeInterval = 0) -> Cut? {
        // Voice recognition runs behind the call: judge up to what it has heard.
        guard let heard = voices.map(\.end).max() else { return nil }
        var best: Cut?
        for cut in candidates(upTo: heard, lines: lines, voices: voices, mic: mic)
        where cut.score >= autoThreshold && cut.at > notBefore && heard - cut.at >= confirmSeconds {
            let before = Set(voices.filter { $0.end <= cut.at + 0.5 }.map(\.speakerID))
            var newTalk: TimeInterval = 0
            var oldTalk: TimeInterval = 0
            for segment in voices where segment.end > cut.at {
                let length = segment.end - max(segment.start, cut.at)
                if before.contains(segment.speakerID) { oldTalk += length } else { newTalk += length }
            }
            guard newTalk >= newTalkNeeded, oldTalk <= oldTalkAllowed else { continue }
            if best == nil || cut.score > best!.score { best = cut }
        }
        return best
    }

    /// Said at the end of a call.
    static let goodbyes = [
        "bye", "goodbye", "good bye", "bye bye", "talk soon", "talk later", "talk to you later", "speak soon",
        "speak later", "see you", "see ya", "thanks everyone", "thanks all", "thanks everybody", "thank you everyone",
        "thank you all", "thank you everybody", "cheers everyone", "cheers all", "have a good", "have a great",
        "have a nice", "take care", "catch you later",
    ]
    /// Said at the start of one.
    static let hellos = [
        "hi", "hello", "hey", "hiya", "good morning", "morning all", "morning everyone", "good afternoon",
        "afternoon all", "afternoon everyone", "can you hear me", "can everyone hear", "can you see my screen",
        "how are you", "how's it going", "how is everyone", "how's everyone", "just joining", "sorry i'm late",
        "sorry im late", "sorry i am late", "let's get started", "lets get started", "shall we get started",
        "shall we start", "give it a minute", "give it a couple", "few more minutes",
    ]

    /// Whether `text` has one of `phrases` as whole words.
    static func says(_ text: String, _ phrases: [String]) -> Bool {
        let letters = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .map { $0.isLetter || $0 == "'" ? $0 : " " }
        let padded = " " + String(letters).split(separator: " ").joined(separator: " ") + " "
        return phrases.contains { padded.contains(" \($0) ") }
    }

    /// The middle of a line, to say which side of a cut it's on.
    static func middle(of line: CallTranscript.Segment) -> TimeInterval {
        let spoken = CallTranscript.spokenRange(of: line)
        return (spoken.lowerBound + spoken.upperBound) / 2
    }

    /// A line moved `seconds` later on the clock.
    static func shifted(_ line: CallTranscript.Segment, by seconds: TimeInterval) -> CallTranscript.Segment {
        var moved = line
        moved.offset = max(0, line.offset + seconds)
        if let spoken = line.spoken {
            let start = max(0, spoken.lowerBound + seconds)
            moved.spoken = start...max(start, spoken.upperBound + seconds)
        }
        return moved
    }

    /// Voice stretches from `from` to `to`, on a clock starting at `from`.
    static func voices(_ segments: [VoiceSegment], from: TimeInterval, to: TimeInterval) -> [VoiceSegment] {
        segments.compactMap { segment in
            guard segment.end > from, segment.start < to else { return nil }
            var s = segment
            s.start = max(segment.start, from) - from
            s.end = min(segment.end, to) - from
            return s.end > s.start ? s : nil
        }
    }

    // MARK: - Handing the start of the new call over

    /// What the last call heard after the switch, for the new call to begin with.
    struct CarriedStart {
        /// When the new call really began.
        var startsAt: Date
        /// What was said after the switch, seconds from `startsAt`.
        var lines: [CallTranscript.Segment]
        /// The audio after the switch, cut from the last call's recordings.
        var recordings: [CallRetranscriber.Recording]
        /// Who spoke after the switch (the last call's voices, as "before-S2"), seconds from `startsAt`.
        var voices: [VoiceSegment]
        /// Their names from the last call.
        var names: [String: String]
        /// How each of them sounded, to find them among the new call's voices.
        var prints: [String: [Float]]
        /// What gave the switch away.
        var reason: String
    }

    /// The prefix for voices handed over from the last call.
    static let carriedPrefix = "before-"

    /// The carried voices as the new call's: each joins the new call's voice
    /// with the same name, else the one it clearly sounds like; a named voice
    /// that matches nobody keeps its name; an unnamed one that matches nobody
    /// is left out (its lines stay "Others"). Pure, unit tested.
    /// - `printsNow`: how each of the new call's voices sounds.
    /// - `namesNow`: the new call's names.
    static func adopt(_ carry: CarriedStart, printsNow: [String: [Float]],
                      namesNow: [String: String]) -> (voices: [VoiceSegment], names: [String: String]) {
        var target: [String: String] = [:]
        var names: [String: String] = [:]
        for id in Set(carry.voices.map(\.speakerID)) {
            let name = carry.names[id]
            if let name, let same = namesNow.filter({ $0.value.caseInsensitiveCompare(name) == .orderedSame })
                .map(\.key).sorted().first {
                target[id] = same
                continue
            }
            if let print = carry.prints[id] {
                let ranked = printsNow.map { (id: $0.key, distance: VoiceMatcher.distance(print, $0.value)) }
                    .sorted { $0.distance < $1.distance }
                if let nearest = ranked.first, nearest.distance <= VoiceMatcher.sameCallDistance,
                   (ranked.dropFirst().first?.distance ?? 2) - nearest.distance >= VoiceMatcher.sameCallMargin,
                   // A different name on that voice: they're not the same person.
                   name == nil || namesNow[nearest.id] == nil {
                    target[id] = nearest.id
                    if let name { names[nearest.id] = name }
                    continue
                }
            }
            if let name {
                target[id] = id
                names[id] = name
            }
        }
        let voices = carry.voices.compactMap { segment -> VoiceSegment? in
            guard let id = target[segment.speakerID] else { return nil }
            var s = segment
            s.speakerID = id
            return s
        }
        return (voices, names)
    }

    /// Voices taken over from the last call, renamed to the recording's voice
    /// that the same live voice turned into, so one person keeps one name
    /// across the switch. One the recording didn't hear keeps its live voice.
    /// Pure, unit tested.
    static func joinEarlier(_ earlier: [VoiceSegment], live: [VoiceSegment], review: [VoiceSegment]) -> [VoiceSegment] {
        var becomes: [String: String] = [:]
        for id in Set(earlier.map(\.speakerID)) {
            var overlap: [String: TimeInterval] = [:]
            for l in live where l.speakerID == id {
                for r in review {
                    let shared = min(r.end, l.end) - max(r.start, l.start)
                    if shared > 0 { overlap[r.speakerID, default: 0] += shared }
                }
            }
            if let best = overlap.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }) {
                becomes[id] = best.key
            }
        }
        return earlier.map { segment in
            var s = segment
            s.speakerID = becomes[segment.speakerID] ?? segment.speakerID
            return s
        }
    }

    /// Copies `source` from `from` to `to` (seconds into the file) into
    /// `destination`. False if there's nothing there or it can't be read.
    static func copyAudio(_ source: URL, from: TimeInterval, to: TimeInterval, into destination: URL) -> Bool {
        guard let input = try? AVAudioFile(forReading: source) else { return false }
        let format = input.processingFormat
        let first = AVAudioFramePosition(max(0, from) * format.sampleRate)
        let last = min(input.length, AVAudioFramePosition(max(0, to) * format.sampleRate))
        guard last > first,
              let output = try? AVAudioFile(forWriting: destination, settings: format.settings,
                                            commonFormat: format.commonFormat, interleaved: format.isInterleaved),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768) else { return false }
        input.framePosition = first
        var position = first
        while position < last {
            let wanted = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), last - position))
            guard (try? input.read(into: buffer, frameCount: wanted)) != nil, buffer.frameLength > 0,
                  (try? output.write(from: buffer)) != nil else { break }
            position += AVAudioFramePosition(buffer.frameLength)
        }
        return position > first
    }
}
