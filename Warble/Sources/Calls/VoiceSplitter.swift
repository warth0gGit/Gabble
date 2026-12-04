import Foundation

/// Keeps apart people the voice engine lumped together. The engine decides
/// once whether a voice is new; on a Teams call it sometimes decides two or
/// three people are one (AJ and Matt both taken for Jordan), and then never
/// asks about them. So every stretch of speech is also checked here against
/// how that voice sounded when it was first heard (a fixed fingerprint that,
/// unlike the engine's, doesn't drift towards whoever else gets lumped in).
/// Speech that clearly sounds like someone else for a few seconds in a row
/// becomes a voice of its own, which Warble then matches or asks about.
/// The other way round, the engine sometimes decides someone already heard
/// is new (one ten-second print came out a little different), and then they
/// show up as a stranger; so a new voice from the engine that clearly sounds
/// like someone heard earlier is taken to be them.
/// Pure, unit tested.
struct VoiceSplitter {
    /// Only a stretch at least this long is judged; shorter ones are too noisy.
    static let judgeSeconds: TimeInterval = 1.5
    /// A voice's fingerprint is built from its first this-many seconds of speech, then fixed.
    static let anchorSeconds: TimeInterval = 8
    /// Within this (cosine distance) of a voice's fingerprint, it's that voice.
    /// 0.55 (was 0.5) so it is never stricter than the join below: a voice
    /// taken to be someone up to 0.55 away mustn't then be split off from
    /// them again a few seconds later. On Jonny's real call the same person
    /// was 0.36 or nearer 95% of the time and others 0.87 or further, and
    /// replaying it at 0.55 changed nothing.
    static let sameDistance: Float = 0.55
    /// This much speech in a row that sounds like nobody here makes a new voice.
    static let splitSeconds: TimeInterval = 4
    /// "The person talking now": their speech in the last this-many seconds.
    static let recentSeconds: TimeInterval = 12
    /// A new voice from the engine whose first clear stretch is within this
    /// of someone already heard (their fixed fingerprint), and clearly nearer
    /// them than anyone else (by `sameAsEarlierMargin`), is that person.
    /// The engine judges a new voice from one ten-second print against a
    /// print of its own that drifts; Warble's fingerprints are steadier. In
    /// the replay of 12 recorded calls this cut the times someone already
    /// heard came up as a new voice by a fifth to three quarters (only
    /// about one a call at our own distances, more where voices vary more),
    /// with speech under a wrong name within a point either way; about one
    /// in ten of these joins is to the wrong person, and the splitter or a
    /// chip click has to undo it.
    /// Raised from 0.45 (margin 0.1) after Jonny, 15 November: "even if it's
    /// only with 2 or 3 people, I am seeing a lot of new speakers, when it's
    /// clearly not". On his real Teams call of 9 November the same person
    /// was within 0.36 of their first seconds 95% of the time and other
    /// people never nearer than 0.87, and replaying that call at 0.5 with a
    /// 0.15 lead left no false new voices (one at 0.45), with no more speech
    /// under a wrong name. The wider lead keeps a voice between two people
    /// new, as before.
    static let sameAsEarlierDistance: Float = 0.5
    static let sameAsEarlierMargin: Float = 0.15
    /// With only one person heard so far there's nobody to be "clearly
    /// nearer" than, so the distance alone decides; on a one-to-one call a
    /// new voice from the engine is nearly always that same person again
    /// (other people were 0.87 or more away on Jonny's calls), so it may be
    /// a little further off.
    static let onlyPersonDistance: Float = 0.55
    /// A voice with this much talk is on show in the call panel (the panel
    /// uses this too), so it is never quietly taken to be someone else.
    /// 6 s (was 3, and 2 before that): Jonny, 3 December, still often saw
    /// "a bunch of new speakers" mid-call that weren't new people. On his
    /// recorded call nearly every false new voice said 1-4 s before it went
    /// quiet or was recognised. Until a voice has said 6 s it isn't shown
    /// and is looked at again with everything it has said (see
    /// `rejoinIfHeardEarlier`), so it can quietly turn out to be someone
    /// already on the call first. A real newcomer appears a second or two later.
    static let onShowSeconds: TimeInterval = 6
    /// A voice not yet on show is compared again once it has this much
    /// clear speech, and after each clear stretch from then on.
    static let rejoinSeconds: TimeInterval = 2
    /// Voices the controller is asking about, or that you named or moved:
    /// never quietly joined to anyone.
    var keep: Set<String> = []
    /// The names given so far (voice to name), if the controller passes
    /// them: then "clearly nearer" is judged person by person, so someone
    /// already heard as two voices still counts as one person.
    var names: [String: String] = [:]

    /// Every stretch heard, with the voice Warble thinks it is.
    private(set) var segments: [VoiceSegment] = []
    /// The engine's voice for each stretch, in step with `segments`.
    private var engineIDs: [String] = []

    private struct Anchor {
        var sum: [Float]
        var seconds: TimeInterval
        var isFixed: Bool { seconds >= VoiceSplitter.anchorSeconds }

        init(_ embedding: [Float], seconds: TimeInterval) {
            sum = VoiceSplitter.unit(embedding).map { $0 * Float(seconds) }
            self.seconds = seconds
        }

        mutating func add(_ embedding: [Float], seconds more: TimeInterval) {
            let unit = VoiceSplitter.unit(embedding)
            guard unit.count == sum.count else { return }
            for i in sum.indices { sum[i] += unit[i] * Float(more) }
            seconds += more
        }
    }

    private var anchors: [String: Anchor] = [:]
    /// The voices Warble has found inside each of the engine's voices (the engine's own ID first).
    private var family: [String: [String]] = [:]
    /// Doubtful stretches in a row, per engine voice (indexes into `segments`).
    private var doubt: [String: [Int]] = [:]
    /// The voice each engine voice was last clearly heard as. Kept for the
    /// engine's own ID too when it was taken to be someone heard earlier, so
    /// its short stretches follow what it was last, not whoever else is in
    /// that family.
    private var lastVoice: [String: String] = [:]
    private var splits = 0
    /// Each engine voice, once its first clear stretch is in: itself, or the
    /// engine voice of the person heard earlier that it turned out to be.
    private var sameAs: [String: String] = [:]

    /// Adds what the engine heard, checking each stretch.
    mutating func add(_ new: [VoiceSegment]) {
        for segment in new {
            add(segment)
            if let voice = segments.last?.speakerID { rejoinIfHeardEarlier(voice) }
        }
    }

    private mutating func add(_ segment: VoiceSegment) {
        let engine = engineVoice(for: segment)
        let raw = segment.speakerID
        if family[engine] == nil { family[engine] = [engine] }
        let seconds = segment.end - segment.start
        let current = lastVoice[raw] ?? lastVoice[engine] ?? engine
        func heardAs(_ voice: String) { lastVoice[engine] = voice; lastVoice[raw] = voice }

        guard !segment.embedding.isEmpty, seconds >= Self.judgeSeconds else {
            append(segment, as: current, engine: engine)
            return
        }
        let ranked = (family[engine] ?? [engine])
            .compactMap { id in anchors[id].map { (id: id, distance: Self.distance(segment.embedding, $0.sum)) } }
            .sorted { $0.distance < $1.distance }

        guard let best = ranked.first else {
            // The first clear speech from this voice: it starts the fingerprint.
            anchors[engine] = Anchor(segment.embedding, seconds: seconds)
            append(segment, as: engine, engine: engine)
            heardAs(engine)
            return
        }
        if best.distance <= Self.sameDistance {
            append(segment, as: best.id, engine: engine)
            if anchors[best.id]?.isFixed == false { anchors[best.id]?.add(segment.embedding, seconds: seconds) }
            heardAs(best.id)
            doubt[engine] = []
            return
        }

        // Sounds like nobody in this voice so far: shown as before for now.
        append(segment, as: current, engine: engine)
        doubt[engine, default: []].append(segments.count - 1)
        let run = doubt[engine] ?? []
        let runSeconds = run.reduce(0) { $0 + segments[$1].end - segments[$1].start }
        guard runSeconds >= Self.splitSeconds else { return }

        var together: Anchor?
        for index in run {
            let s = segments[index]
            if together == nil { together = Anchor(s.embedding, seconds: s.end - s.start) }
            else { together?.add(s.embedding, seconds: s.end - s.start) }
        }
        guard let together else { return }
        let nearest = (family[engine] ?? [])
            .compactMap { id in anchors[id].map { (id: id, distance: Self.distance(together.sum, $0.sum)) } }
            .min { $0.distance < $1.distance }
        let voice: String
        if let nearest, nearest.distance <= Self.sameDistance {
            voice = nearest.id          // only noise after all
        } else {
            splits += 1
            voice = "\(engine)#\(splits + 1)"
            anchors[voice] = together
            family[engine, default: [engine]].append(voice)
        }
        for index in run { segments[index].speakerID = voice }
        heardAs(voice)
        doubt[engine] = []
    }

    /// The engine voice this stretch is checked under: the engine's own, or,
    /// for a voice the engine has just started, the person heard earlier it
    /// clearly sounds like. Decided once, on the voice's first clear stretch.
    private mutating func engineVoice(for segment: VoiceSegment) -> String {
        let id = segment.speakerID
        if let decided = sameAs[id] { return decided }
        // Until its first clear stretch it shows as a voice of its own.
        guard !segment.embedding.isEmpty, segment.end - segment.start >= Self.judgeSeconds else { return id }
        // Already on show by then (6 s of short bits): left as it is, so a
        // voice on screen, or being asked about, never just disappears.
        let shown = segments.indices.filter { engineIDs[$0] == id }
            .reduce(0) { $0 + segments[$1].end - segments[$1].start }
        guard shown < Self.onShowSeconds, let earlier = voiceHeardEarlier(soundingLike: segment.embedding),
              case let heard = owner(of: earlier), heard != id else {
            sameAs[id] = id
            return id
        }
        sameAs[id] = heard
        // Its first few short stretches were that person too.
        for index in segments.indices where engineIDs[index] == id {
            segments[index].speakerID = earlier
            engineIDs[index] = heard
        }
        family[id] = nil
        lastVoice[id] = earlier
        doubt[id] = nil
        return heard
    }

    /// The engine voice that `voice` belongs to: an engine voice is its own,
    /// a voice split off inside one ("S1#2") is that engine voice's.
    private func owner(of voice: String) -> String {
        if family[voice] != nil { return voice }
        if let hash = voice.lastIndex(of: "#") {
            let engine = String(voice[..<hash])
            if family[engine]?.contains(voice) == true { return engine }
        }
        return family.first { $0.value.contains(voice) }?.key ?? voice
    }

    /// A voice that isn't on show yet, looked at again with everything it has
    /// said so far. One stretch of a few seconds can come out a little off
    /// (a choppy line, a cough, someone talking over them), which is how
    /// someone already on the call became a "new speaker"; all their speech
    /// together is much steadier. If it now clearly sounds like someone
    /// heard earlier, it's them, and it never appears as a voice of its own.
    private mutating func rejoinIfHeardEarlier(_ voice: String) {
        guard !keep.contains(voice), names[voice] == nil, anchors[voice] != nil else { return }
        var talk: TimeInterval = 0
        for s in segments where s.speakerID == voice { talk += s.end - s.start }
        guard talk < Self.onShowSeconds, let print = callPrint(for: voice, atLeast: Self.rejoinSeconds),
              let target = voiceHeardEarlier(soundingLike: print, excluding: voice), target != voice else { return }
        // An engine voice that already has voices split off inside it is left alone.
        if let members = family[voice], members != [voice] { return }
        join(voice, into: target)
    }

    /// Everything `voice` said becomes `target`'s, and from now on the engine
    /// voice it came from is checked as `target`'s.
    private mutating func join(_ voice: String, into target: String) {
        for i in segments.indices where segments[i].speakerID == voice { segments[i].speakerID = target }
        anchors[voice] = nil
        for (key, value) in lastVoice where value == voice { lastVoice[key] = target }
        if family[voice] != nil {
            // An engine voice of its own: its stretches are now judged as the target's.
            let home = owner(of: target)
            family[voice] = nil
            sameAs[voice] = home
            for i in engineIDs.indices where engineIDs[i] == voice { engineIDs[i] = home }
            doubt[voice] = nil
            lastVoice[voice] = target
        } else {
            // A voice split off inside an engine voice: that engine voice holds
            // the target instead, so its speech that sounds like them is theirs.
            for (engine, members) in family where members.contains(voice) {
                var updated = members.filter { $0 != voice }
                if !updated.contains(target) { updated.append(target) }
                family[engine] = updated
                doubt[engine] = []
            }
        }
        rejoined += 1
    }

    /// How many voices were quietly joined to someone heard earlier (for the voice log).
    private(set) var rejoined = 0

    /// The voice heard so far that `embedding` clearly sounds like, if any.
    private func voiceHeardEarlier(soundingLike embedding: [Float], excluding excluded: String? = nil) -> String? {
        // Nearest voice per person (a named person's voices count as one,
        // unless that name is on two voices that sound nothing alike).
        let named = anchors.compactMap { id, anchor in
            anchor.seconds >= 2 ? names[id].map { (name: $0, print: anchor.sum) } : nil
        }
        let mixedUp = VoiceMatcher.conflictingNames(named)
        var nearest: [String: (id: String, distance: Float)] = [:]
        for (id, anchor) in anchors where anchor.seconds >= 2 && id != excluded {
            var person = id
            if let name = names[id]?.lowercased(), !mixedUp.contains(name) { person = "name:" + name }
            let distance = Self.distance(embedding, anchor.sum)
            if distance < nearest[person]?.distance ?? .infinity { nearest[person] = (id, distance) }
        }
        let ranked = nearest.values.sorted { $0.distance < $1.distance }
        let limit = ranked.count == 1 ? Self.onlyPersonDistance : Self.sameAsEarlierDistance
        guard let best = ranked.first, best.distance <= limit else { return nil }
        if ranked.count > 1, ranked[1].distance - best.distance < Self.sameAsEarlierMargin { return nil }
        return best.id
    }

    private mutating func append(_ segment: VoiceSegment, as voice: String, engine: String) {
        var s = segment
        s.engineID = segment.engineID ?? segment.speakerID   // what the engine called it, for the voice log
        s.speakerID = voice
        segments.append(s)
        engineIDs.append(engine)
    }

    /// You said the person talking now, shown as `voice`, is someone else:
    /// their recent speech becomes a voice of its own, with its own
    /// fingerprint, so it's told apart from now on. Nil if there's too little
    /// to go on (then the whole voice is renamed instead).
    mutating func splitRecent(of voice: String) -> String? {
        guard let last = segments.lastIndex(where: { $0.speakerID == voice }) else { return nil }
        let engine = engineIDs[last]
        let old = anchors[voice]
        // Their turn: back from the latest stretch, until someone else spoke,
        // a pause, 12 seconds, or a stretch that sounds more like the old voice.
        var recent: [Int] = [last]
        var run: Anchor? = segments[last].embedding.isEmpty ? nil
            : Anchor(segments[last].embedding, seconds: max(0.5, segments[last].end - segments[last].start))
        var earliest = segments[last].start
        var index = last - 1
        while index >= 0 {
            let s = segments[index]
            defer { index -= 1 }
            if s.speakerID != voice {
                if s.end >= earliest - 1.5 { break }   // someone else spoke just before
                continue
            }
            if earliest - s.end > 1.5 || segments[last].end - s.start > Self.recentSeconds { break }
            if !s.embedding.isEmpty, let run, let old,
               Self.distance(s.embedding, old.sum) < Self.distance(s.embedding, run.sum) {
                break   // that's the person this voice was before
            }
            recent.append(index)
            earliest = min(earliest, s.start)
            if !s.embedding.isEmpty {
                let seconds = max(0.5, s.end - s.start)
                if run == nil { run = Anchor(s.embedding, seconds: seconds) } else { run?.add(s.embedding, seconds: seconds) }
            }
        }
        guard let run else { return nil }
        splits += 1
        let split = "\(engine)#\(splits + 1)"
        anchors[split] = run
        family[engine, default: [engine]].append(split)
        for index in recent { segments[index].speakerID = split }
        lastVoice[engine] = split
        if let raw = segments[last].engineID { lastVoice[raw] = split }
        doubt[engine] = []
        return split
    }

    /// How a voice sounded on this call, once Warble has heard enough of it.
    // MARK: - "New call started"

    /// Moves everything heard `seconds` later: the call turned out to have
    /// begun before its recording did (see `CallSwitch`).
    mutating func shift(by seconds: TimeInterval) {
        for index in segments.indices {
            segments[index].start += seconds
            segments[index].end += seconds
        }
    }

    /// Adds stretches heard before this call's own recording began, taken
    /// over from the last call. Only used once the call has ended.
    mutating func insertEarlier(_ earlier: [VoiceSegment]) {
        segments = earlier + segments
        engineIDs = earlier.map { $0.engineID ?? $0.speakerID } + engineIDs
    }

    /// Forgets everything heard from `seconds` on: it belongs to the next call.
    mutating func cut(at seconds: TimeInterval) {
        var kept: [VoiceSegment] = []
        var keptEngines: [String] = []
        for (segment, engine) in zip(segments, engineIDs) where segment.start < seconds {
            var s = segment
            s.end = min(s.end, seconds)
            kept.append(s)
            keptEngines.append(engine)
        }
        segments = kept
        engineIDs = keptEngines
    }

    func fingerprint(for voice: String) -> [Float]? {
        guard let anchor = anchors[voice], anchor.seconds >= 2 else { return nil }
        return Self.unit(anchor.sum)
    }

    /// How a voice sounded over the whole call (every clear stretch of it,
    /// weighted by length), once it has said at least `seconds`. Steadier
    /// than the first few seconds, so it's what Warble learns for next time.
    func callPrint(for voice: String, atLeast seconds: TimeInterval = 15) -> [Float]? {
        var sum: [Float] = []
        var total: TimeInterval = 0
        for s in segments where s.speakerID == voice && !s.embedding.isEmpty {
            let length = s.end - s.start
            guard length >= Self.judgeSeconds else { continue }
            let unit = Self.unit(s.embedding)
            if sum.isEmpty { sum = [Float](repeating: 0, count: unit.count) }
            guard unit.count == sum.count else { continue }
            for i in sum.indices { sum[i] += unit[i] * Float(length) }
            total += length
        }
        guard total >= seconds else { return nil }
        return Self.unit(sum)
    }

    /// How a person sounded over the whole call, from the live voices
    /// under their name (`names`: voice to name): the one that said most and
    /// stayed one person all call (its whole-call print still close to how
    /// it first sounded). Nil if none did.
    func callPrint(of name: String, names: [String: String]) -> [Float]? {
        let talk = SpeakerAssigner.talkTime(segments)
        let theirs = names.filter { $0.value.caseInsensitiveCompare(name) == .orderedSame }.map(\.key)
            .sorted { (talk[$0] ?? 0) > (talk[$1] ?? 0) }
        for voice in theirs {
            guard let print = callPrint(for: voice) else { continue }
            if let first = fingerprint(for: voice) {
                if Self.distance(print, first) > Self.steadyDistance { continue }
                if shareUnlike(first, in: voice) > Self.mixedShare { continue }
            }
            return print
        }
        return nil
    }

    /// The share of a voice's clear speech that is further than
    /// `steadyDistance` from `first`.
    private func shareUnlike(_ first: [Float], in voice: String) -> Double {
        var far: TimeInterval = 0, total: TimeInterval = 0
        for s in segments where s.speakerID == voice && !s.embedding.isEmpty {
            let length = s.end - s.start
            guard length >= Self.judgeSeconds else { continue }
            total += length
            if Self.distance(s.embedding, first) > Self.steadyDistance { far += length }
        }
        return total > 0 ? far / total : 0
    }

    /// A voice whose whole-call print is further than this from its first
    /// seconds has had someone else lumped in, and isn't learned from.
    static let steadyDistance: Float = 0.4
    /// Nor is one with more than this share of its clear speech further than
    /// `steadyDistance` from its first seconds: the whole-call print can
    /// stay near enough even when most of the speech is someone else's.
    /// In the replay no voice that stayed one person went over it (worst
    /// 24%); with wider distances about one in ten would, and is then only
    /// not learned from this call.
    static let mixedShare: Double = 0.25

    // MARK: - Maths

    static func distance(_ a: [Float], _ b: [Float]) -> Float { VoiceMatcher.distance(a, b) }

    static func unit(_ v: [Float]) -> [Float] {
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return norm > 0 ? v.map { $0 / norm } : v
    }
}

/// A likely name for a new voice from what was said around it: "Thanks,
/// Matt", "AJ, what do you think?" just before they spoke, or "It's Matt"
/// from the voice itself. Only ever offered as a suggestion. Pure, unit tested.
enum NameHints {
    private static let name = #"([A-Z][A-Za-z'\-]+)"#
    /// Someone introducing themselves.
    private static let ownPatterns = [
        #"(?i:\b(?:it['’]s|it is|this is|i['’]m|i am|my name is|my name['’]s))\s+"# + name + #"\b"#,
        #"\b"# + name + #"\s+here\b"#,
    ]
    /// Someone being spoken to just before they talk.
    private static let addressedPatterns = [
        #"(?i:\b(?:thanks|thank you|cheers|over to you|go ahead|hi|hey|hello|morning|welcome|you there))[,.]?\s+"# + name + #"\b"#,
        #"\b"# + name + #",\s+(?i:what|can|could|do|did|would|any|are|is|how|have|you)\b"#,
    ]
    private static let notNames: Set<String> = [
        "I", "Okay", "Ok", "So", "Yeah", "Yes", "No", "Everyone", "Everybody", "Guys", "All", "Team", "There",
        "Good", "Great", "Sorry", "Just", "Well", "Now", "Then", "And", "But", "The", "This", "That", "Thanks",
        "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "Teams", "Zoom", "Here",
        "Right", "Sure", "Cool", "Perfect", "Lovely", "Hi", "Hello", "Hey", "Me", "Folks", "Both", "Again",
    ]

    /// - Parameters:
    ///   - own: what the new voice itself said first.
    ///   - before: what was said just before the voice started.
    ///   - taken: names already used by someone else on the call.
    static func guess(own: [String], before: [String], taken: [String]) -> String? {
        let excluded = Set(taken.map { $0.lowercased() })
        func first(_ patterns: [String], in texts: [String], latestFirst: Bool) -> String? {
            for text in latestFirst ? texts.reversed() : texts {
                for pattern in patterns {
                    guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                    let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
                    for match in latestFirst ? matches.reversed() : matches {
                        guard let range = Range(match.range(at: 1), in: text) else { continue }
                        let word = String(text[range])
                        if word.count >= 2, !notNames.contains(word), !excluded.contains(word.lowercased()) {
                            return word
                        }
                    }
                }
            }
            return nil
        }
        return first(ownPatterns, in: own, latestFirst: false) ?? first(addressedPatterns, in: before, latestFirst: true)
    }
}
