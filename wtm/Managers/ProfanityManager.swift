//
//  ProfanityManager.swift
//  The Alliance Project
//
//  Created by Matthew McDonnell on 3/16/21.
//  Copyright © 2021 Matthew McDonnell. All rights reserved.
//

import Foundation
import FirebaseFirestore

// Stateless apart from the word list, which is loaded once and never changes,
// so the shared instance is safe to touch from any isolation domain.
final class ProfanityManager: Sendable {

    static let shared = ProfanityManager()

    /// Single-word entries, folded (see `fold`) for lookup.
    private let words: Set<String>
    /// Multi-word entries ("blow job"), folded and with single spaces, matched
    /// against the folded message with its punctuation stripped.
    private let phrases: [String]

    private init() {
        var words = Set<String>()
        var phrases: [String] = []
        for entry in Self.loadList() {
            let folded = Self.fold(entry).trimmingCharacters(in: .whitespaces)
            guard !folded.isEmpty else { continue }
            if folded.contains(" ") {
                phrases.append(Self.phraseForm(of: folded))
            } else {
                words.insert(folded)
            }
        }
        self.words = words
        self.phrases = phrases.filter { !$0.isEmpty }
    }

    /// Whether `text` contains anything on the blocked list.
    ///
    /// Previously this split on spaces and compared whole tokens, so anything
    /// touching punctuation ("shit!", "fuck,"), any capital letter in the list,
    /// and every multi-word entry slipped through.
    public func checkForProfanity(in text: String) -> Bool {
        guard !words.isEmpty || !phrases.isEmpty else { return false }
        if tokenRanges(in: text).contains(where: { isBlocked(String(text[$0])) }) {
            return true
        }
        return containsBlockedPhrase(text)
    }

    /// `text` with every blocked word replaced by asterisks, for showing
    /// someone else's words to a person who has explicit mode off.
    ///
    /// Only the offending word is masked so the rest of the message still
    /// reads. A blocked phrase made of individually harmless words can't be
    /// pinned to one word, so that masks the whole message instead.
    public func censored(_ text: String) -> String {
        guard checkForProfanity(in: text) else { return text }

        var result = text
        // Back to front, so earlier ranges stay valid as later ones change.
        for range in tokenRanges(in: text).reversed() where isBlocked(String(text[range])) {
            let core = coreRange(of: range, in: text)
            result.replaceSubrange(core, with: String(repeating: "*", count: text[core].count))
        }

        if containsBlockedPhrase(result) {
            return String(repeating: "*", count: min(text.count, 8))
        }
        return result
    }

    /// Where the blocked words sit in `text`, without surrounding punctuation,
    /// for pointing them out rather than hiding them.
    public func blockedRanges(in text: String) -> [Range<String.Index>] {
        tokenRanges(in: text)
            .filter { isBlocked(String(text[$0])) }
            .map { coreRange(of: $0, in: text) }
    }

    /// Whether a handle has anything on the blocked list in it, however it's
    /// disguised. Stricter than `checkForProfanity`, and never relaxed by
    /// explicit mode: a handle is how strangers find you.
    ///
    /// A handle has no spaces, so the word check alone would only catch a
    /// handle that *is* a blocked word. This also tries the pieces between
    /// separators and digits ("joe-fuck", "shit69"), the whole thing with
    /// separators taken out ("f.u.c.k"), the same again with digits read as
    /// letters ("sh1t"), and blocked phrases run together ("blowjob-king").
    ///
    /// Plain substrings are only checked for `handleRoots`. Checking every
    /// listed word that way would refuse "@data-analyst" and "@grapefruit".
    ///
    /// Mirrored by `handleContainsProfanity` in `functions/profanity.js`.
    public func handleContainsProfanity(_ handle: String) -> Bool {
        let folded = Self.fold(handle)
        let pieces = folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let letterRuns = folded
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
        let collapsed = pieces.joined()

        var candidates = Set([folded, collapsed] + pieces + letterRuns)
        for candidate in candidates {
            for reading in Self.leetReadings(of: candidate) { candidates.insert(reading) }
        }

        if candidates.contains(where: words.contains) { return true }
        if containsBlockedPhrase(pieces.joined(separator: " ")) { return true }

        let squashedPhrases = phrases.map { $0.replacingOccurrences(of: " ", with: "") }
        let collapsedReadings = [collapsed] + Self.leetReadings(of: collapsed)
        return collapsedReadings.contains { reading in
            Self.handleRoots.contains { reading.contains($0) }
                || squashedPhrases.contains { reading.contains($0) }
        }
    }

    /// Roots refused anywhere inside a handle. Chosen because they almost
    /// never turn up inside an innocent word; "cock" (peacock), "anal"
    /// (analyst) and "rape" (grape) are left to the whole-word checks.
    private static let handleRoots = [
        "fuck", "fuk", "fck", "shit", "cunt", "nigg", "faggot", "fagot",
        "whore", "slut", "porn", "pussy", "penis", "vagina", "bitch", "twat",
        "jizz", "dildo", "hitler", "retard"
    ]

    /// `text` with look-alike digits read as letters. "1" is read both ways,
    /// as "i" and as "l".
    private static func leetReadings(of text: String) -> [String] {
        guard text.contains(where: \.isNumber) else { return [] }
        let shared: [Character: Character] = ["0": "o", "3": "e", "4": "a", "5": "s", "7": "t", "8": "b", "9": "g"]
        return ["i", "l"].map { one in
            String(text.map { $0 == "1" ? one : (shared[$0] ?? $0) })
        }
    }

    // MARK: - Matching

    private func isBlocked(_ token: String) -> Bool {
        let folded = Self.fold(token)
        if words.contains(folded) { return true }

        // Without the punctuation around it, so "shit!" and "(fuck)" match
        // while list entries spelled with symbols ("a$$", "b!tch") still do.
        let trimmed = folded.trimmingCharacters(in: .punctuationCharacters)
        if words.contains(trimmed) { return true }

        // Each piece of a joined-up token, so "fuck-off" and "shit/fuck" match.
        return trimmed
            .components(separatedBy: Self.joiners)
            .contains { !$0.isEmpty && words.contains($0) }
    }

    private func containsBlockedPhrase(_ text: String) -> Bool {
        guard !phrases.isEmpty else { return false }
        let padded = " \(Self.phraseForm(of: Self.fold(text))) "
        return phrases.contains { padded.contains(" \($0) ") }
    }

    /// The whitespace-separated runs of `text`.
    private func tokenRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        for index in text.indices {
            if text[index].isWhitespace {
                if let s = start { ranges.append(s..<index) }
                start = nil
            } else if start == nil {
                start = index
            }
        }
        if let s = start { ranges.append(s..<text.endIndex) }
        return ranges
    }

    /// A token without leading or trailing punctuation, so masking "shit!"
    /// keeps the "!".
    private func coreRange(of range: Range<String.Index>, in text: String) -> Range<String.Index> {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, text[lower].isPunctuation { lower = text.index(after: lower) }
        while upper > lower, text[text.index(before: upper)].isPunctuation { upper = text.index(before: upper) }
        // All punctuation ("!!!"), which can't be what matched; mask the lot.
        return lower < upper ? lower..<upper : range
    }

    // MARK: - Normalising

    private static let joiners = CharacterSet(charactersIn: "-_/.,&+'\"")

    /// Lowercased, with accents and full-width forms folded away, so "SHIT"
    /// and "śhit" are the same word as "shit".
    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Words only, single-spaced: what phrase matching compares.
    private static func phraseForm(of text: String) -> String {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func loadList() -> [String] {
        guard let path = Bundle.main.path(forResource: "Blocked Words List", ofType: "txt") else {
            return []
        }
        do {
            let list = try String(contentsOfFile: path, encoding: .utf8)
            return list.components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        } catch {
            Log.database.error("Error loading blocked words list: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }
}

// MARK: - Explicit mode

/// The "explicit mode" preference: on, you may write blocked words in your
/// status and responses, and see other people's uncensored.
enum ExplicitMode {
    static let defaultsKey = "explicit"

    static var isOn: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    /// What `ExplicitGate` hands its content in place of the hidden words.
    /// Lives here rather than on the generic gate so views like `StatusPill`
    /// can recognise it and dress it differently.
    static let placeholder = "explicit: tap to reveal"

    /// Whether someone with explicit mode off shouldn't see `text`: it has a
    /// blocked word in it, or it's one of the explicit canned substatuses,
    /// some of which are filthy without a single blocked word.
    static func isExplicit(_ text: String) -> Bool {
        Status.isExplicitPreset(text) || ProfanityManager.shared.checkForProfanity(in: text)
    }

    /// `text` made safe for someone with explicit mode off: blocked words
    /// starred out, or the whole thing if it's an explicit canned substatus
    /// that starring the words alone wouldn't change.
    static func starredOut(_ text: String) -> String {
        let censored = ProfanityManager.shared.censored(text)
        guard isExplicit(censored) else { return censored }
        return String(censored.map { $0.isWhitespace ? $0 : "*" })
    }

    /// Picks the saltier wording when explicit mode is on. For copy built
    /// outside a view body (errors, async failures), read at the moment it's
    /// shown. Views should use `\.explicitMode` instead so they redraw when
    /// the setting flips.
    static func flair(_ clean: String, _ explicit: String) -> String {
        isOn ? explicit : clean
    }

    /// Why a profile or group name was refused. Names are always checked,
    /// explicit mode or not, so with it on this says that's not an oversight.
    static func nameRejection(isGroup: Bool) -> String {
        if isOn {
            return "explicit mode covers what you say, not what things are called.\n\n"
                + (isGroup ? "give your group a cleaner name." : "pick a cleaner name for yourself.")
        }
        return "there are some less-than-ideal words used in your \(isGroup ? "group " : "")name. please make sure it is appropriate."
    }

    /// Saves the preference locally and to your profile. The local copy is put
    /// back if the write fails, so the two never disagree.
    ///
    /// Offline, this returns once the write is queued rather than waiting for
    /// the connection to come back (see `updateUserExplicit`).
    static func set(_ enabled: Bool) async throws {
        let previous = isOn
        UserDefaults.standard.set(enabled, forKey: defaultsKey)
        guard let uid = SecureStorage.uid else { return }
        do {
            try await DatabaseManager.shared.updateUserExplicit(uid: uid, enabled: enabled) { error in
                // Rejected after we'd already called it saved. Put the switch
                // back, unless it's been flipped again since.
                Log.database.error("Explicit mode write rejected late: \(error.localizedDescription, privacy: .public)")
                Task { @MainActor in
                    guard isOn == enabled else { return }
                    UserDefaults.standard.set(previous, forKey: defaultsKey)
                }
            }
        } catch {
            UserDefaults.standard.set(previous, forKey: defaultsKey)
            throw error
        }
    }

    /// One thing you've said that someone with explicit mode off shouldn't see.
    struct Leftover: Identifiable, Hashable {
        enum Kind: Hashable {
            /// Your status message, on the traffic light it sits under.
            case status(Status)
            /// Your answer on a still-open request. `context` describes the
            /// request ("matt is hungry") so you can tell which one it was.
            case response(requestID: String, category: BoredResponseCategory?, context: String)
        }

        let kind: Kind
        /// What you wrote, blocked words and all.
        let said: String

        var id: String {
            switch kind {
            case .status: "status"
            case .response(let requestID, _, _): "response-\(requestID)"
            }
        }

        /// Canned clean replacements to offer, matching what the normal
        /// editors would have let you pick.
        var suggestions: [String] {
            switch kind {
            case .status(let status): status.substatuses
            case .response(_, let category, _): category?.presetMessages.filter { $0 != "joe" } ?? []
            }
        }
    }

    /// Everything explicit you've said, status first.
    struct Leftovers {
        var items: [Leftover] = []

        var isEmpty: Bool { items.isEmpty }

        private var hasStatus: Bool {
            items.contains { if case .status = $0.kind { true } else { false } }
        }

        private var responseCount: Int { items.count - (hasStatus ? 1 : 0) }

        /// Whether `summary` names more than one thing, for its verb.
        var isPlural: Bool { items.count > 1 }

        /// "your status and 2 responses", for the confirmation prompt.
        var summary: String {
            var parts: [String] = []
            if hasStatus { parts.append("your status") }
            switch responseCount {
            case 0: break
            case 1: parts.append("1 response")
            default: parts.append("\(responseCount) responses")
            }
            return parts.joined(separator: " and ")
        }
    }

    /// Looks through your status and your answers on open requests for
    /// anything `isExplicit` flags.
    static func findLeftovers() async throws -> Leftovers {
        var leftovers = Leftovers()

        let substatus = UserDefaults.standard.string(forKey: "substatus") ?? ""
        if isExplicit(substatus) {
            leftovers.items.append(Leftover(kind: .status(currentStatus), said: substatus))
        }

        guard let uid = SecureStorage.uid else { return leftovers }
        let requests = try await DatabaseManager.shared.downloadBoredRequests(
            forUID: uid,
            expiringAfter: Timestamp(date: .now)
        )
        var responses: [(posted: Date, item: Leftover)] = []
        try await withThrowingTaskGroup(of: (BoredRequest, [String: Any]).self) { group in
            for request in requests {
                group.addTask {
                    (request, try await DatabaseManager.shared.downloadBoredRequestResponses(requestID: request.requestID))
                }
            }
            for try await (request, data) in group {
                guard let said = data[FirestoreKeys.BoredRequest.substatusField(forUID: uid)] as? String,
                      isExplicit(said) else { continue }
                let availability = data[FirestoreKeys.BoredRequest.availabilityField(forUID: uid)] as? String
                let context = request.isMine
                    ? "your own request"
                    : "\(request.initiatedBy.lowercased()) \(request.activity.lowercased())"
                let kind = Leftover.Kind.response(
                    requestID: request.requestID,
                    category: availability.flatMap(BoredResponseCategory.init(rawValue:)),
                    context: context
                )
                responses.append((request.postedTime, Leftover(kind: kind, said: said)))
            }
        }
        // Newest first, the order the requests tab lists them in.
        leftovers.items += responses.sorted { $0.posted > $1.posted }.map(\.item)
        return leftovers
    }

    /// Replaces one leftover with `text`: a clean rewrite, or the starred-out
    /// original.
    ///
    /// Response edits are written quietly, so the group isn't pushed a fresh
    /// "they said …" for a request they may have forgotten about.
    ///
    /// Offline, each write returns once it's queued, so the clean-up can
    /// finish and turn explicit mode off without waiting for a connection.
    static func replace(_ leftover: Leftover, with text: String) async throws {
        guard let uid = SecureStorage.uid else { return }
        // Nothing to put back by then: explicit mode is already off and the
        // walk-through is gone, so the rejection is only logged.
        let logLateFailure: @Sendable (Error) -> Void = { error in
            Log.database.error("Explicit clean-up write rejected late: \(error.localizedDescription, privacy: .public)")
        }
        switch leftover.kind {
        case .status(let status):
            try await DatabaseManager.shared.updateUserStatusQueueingOffline(
                uid: uid,
                status: status.rawValue,
                substatus: text,
                onLateFailure: logLateFailure
            )
            // What `StatusEditing.save` mirrors, for the profile screen.
            UserDefaults.standard.set(text, forKey: "substatus")
            UserDefaults.standard.set(status.rawValue, forKey: "status")
        case .response(let requestID, _, _):
            try await DatabaseManager.shared.quietlyUpdateBoredRequestResponse(
                requestID: requestID,
                uid: uid,
                substatus: text,
                onLateFailure: logLateFailure
            )
        }
    }

    /// Stars out the blocked words in everything `findLeftovers` turned up.
    ///
    /// Censored rather than swapped for a canned message, so nothing ends up
    /// saying something you didn't.
    static func cleanUp(_ leftovers: Leftovers) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for item in leftovers.items {
                group.addTask { try await replace(item, with: starredOut(item.said)) }
            }
            try await group.waitForAll()
        }
    }

    /// Your status as last saved on this device. Anything unrecognised reads
    /// as do-not-disturb, as on your profile screen.
    private static var currentStatus: Status {
        Status(rawValue: UserDefaults.standard.string(forKey: "status") ?? Status.available.rawValue) ?? .doNotDisturb
    }
}
