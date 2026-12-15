//
//  ProfanityManager.swift
//  The Alliance Project
//
//  Created by Matthew McDonnell on 3/16/21.
//  Copyright © 2021 Matthew McDonnell. All rights reserved.
//

import Foundation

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

    // Returns a list of blocked words in the "Blocked Words List.txt" file
    public func blockedWords() -> [String] {
        Self.loadList()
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

    /// What to show of another person's words: untouched with explicit mode
    /// on, censored with it off.
    public func displayText(_ text: String) -> String {
        ExplicitMode.isOn ? text : censored(text)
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

    /// Saves the preference locally and to your profile. The local copy is put
    /// back if the write fails, so the two never disagree.
    static func set(_ enabled: Bool) async throws {
        let previous = isOn
        UserDefaults.standard.set(enabled, forKey: defaultsKey)
        guard let uid = SecureStorage.uid else { return }
        do {
            try await DatabaseManager.shared.updateUserExplicit(uid: uid, enabled: enabled)
        } catch {
            UserDefaults.standard.set(previous, forKey: defaultsKey)
            throw error
        }
    }

    /// Things you've said that someone with explicit mode off shouldn't see.
    struct Leftovers {
        /// Your status message, if it has blocked words in it.
        var substatus: String?
        /// Your answers on still-open requests that have blocked words in them,
        /// keyed by request id.
        var responses: [String: String] = [:]

        var isEmpty: Bool { substatus == nil && responses.isEmpty }

        /// "your status and 2 responses", for the confirmation prompt.
        var summary: String {
            var parts: [String] = []
            if substatus != nil { parts.append("your status") }
            switch responses.count {
            case 0: break
            case 1: parts.append("1 response")
            default: parts.append("\(responses.count) responses")
            }
            return parts.joined(separator: " and ")
        }
    }

    /// Looks through your status and your answers on open requests for
    /// anything on the blocked list.
    static func findLeftovers() async throws -> Leftovers {
        let profanity = ProfanityManager.shared
        var leftovers = Leftovers()

        let substatus = UserDefaults.standard.string(forKey: "substatus") ?? ""
        if profanity.checkForProfanity(in: substatus) {
            leftovers.substatus = substatus
        }

        guard let uid = SecureStorage.uid else { return leftovers }
        let requests = try await DatabaseManager.shared.downloadBoredRequests(
            forUID: uid,
            expiringAfter: Timestamp(date: .now)
        )
        try await withThrowingTaskGroup(of: (String, String?).self) { group in
            for request in requests {
                group.addTask {
                    let data = try await DatabaseManager.shared.downloadBoredRequestResponses(requestID: request.requestID)
                    let said = data[FirestoreKeys.BoredRequest.substatusField(forUID: uid)] as? String
                    return (request.requestID, said)
                }
            }
            for try await (requestID, said) in group {
                if let said, profanity.checkForProfanity(in: said) {
                    leftovers.responses[requestID] = said
                }
            }
        }
        return leftovers
    }

    /// Replaces the blocked words in everything `findLeftovers` turned up
    /// with asterisks.
    ///
    /// Censored rather than swapped for a canned message, so nothing ends up
    /// saying something you didn't. Response edits are written quietly, so the
    /// group isn't pushed a fresh "they said …" for each one.
    static func cleanUp(_ leftovers: Leftovers) async throws {
        let profanity = ProfanityManager.shared

        if let substatus = leftovers.substatus {
            let status = Status(rawValue: UserDefaults.standard.string(forKey: "status") ?? "") ?? .custom
            try await StatusEditing.save(status, substatus: profanity.censored(substatus))
        }

        guard let uid = SecureStorage.uid else { return }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (requestID, said) in leftovers.responses {
                group.addTask {
                    try await DatabaseManager.shared.censorBoredRequestResponse(
                        requestID: requestID,
                        uid: uid,
                        substatus: profanity.censored(said)
                    )
                }
            }
            try await group.waitForAll()
        }
    }
}
