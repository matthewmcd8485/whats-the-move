//
//  Handles.swift
//  wtm?
//
//  The rules for a profile handle ("@joe-mama"): what it may look like, how it's
//  normalised, and what to say when one is refused.
//
//  The server enforces the same rules in `functions/handles.js`, and is the one
//  that actually decides: the checks here are for instant feedback while
//  typing. Keep the two in step.
//

import Foundation

enum Handles {
    static let minLength = 3
    static let maxLength = 20

    /// Lowercase ASCII letters and digits, plus the three separators.
    private static let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-")
    private static let separators = Set("._-")

    /// Names that would let someone pass as the app, staff, or a system state.
    private static let reserved: Set<String> = [
        "wtm", "whatsthemove", "admin", "administrator", "support", "help",
        "official", "staff", "moderator", "mod", "team", "root", "system",
        "deleted", "user-deleted", "userdeleted", "null", "undefined", "nil",
        "everyone", "anyone", "nobody", "you", "me", "security", "settings"
    ]

    /// Why a handle can't be used.
    enum Problem: Equatable {
        case tooShort
        case tooLong
        case badCharacters
        case badEdges
        case doubledSeparators
        case noLetters
        case reserved
        case explicit
        case taken

        /// What to tell the person, for the line under the field.
        var message: String {
            switch self {
            case .tooShort:
                "\(Handles.minLength) characters minimum. even your attention span is longer than that."
            case .tooLong:
                "\(Handles.maxLength) characters max. it's a handle, not a bio."
            case .badCharacters:
                "letters, numbers, periods, dashes and underscores only."
            case .badEdges:
                "has to start and end with a letter or number."
            case .doubledSeparators:
                "one period, dash or underscore at a time, please."
            case .noLetters:
                "needs at least one letter. this isn't a phone number."
            case .reserved:
                "that one's spoken for. by us."
            case .explicit:
                // Checked whether or not explicit mode is on, so with it on
                // this says that's deliberate.
                ExplicitMode.flair(
                    "keep your handle clean. someone's grandma might search for you.",
                    "explicit mode covers what you say, not what you're called. pick a cleaner handle, dirtbag."
                )
            case .taken:
                ExplicitMode.flair(
                    "someone already grabbed that one. snooze, lose.",
                    "someone already grabbed that one. tough shit."
                )
            }
        }
    }

    /// The handle on this device's account, mirrored from the profile by
    /// `ProfileSyncManager` and updated when one is claimed here.
    static var mine: String? {
        get { UserDefaults.standard.string(forKey: defaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    private static let defaultsKey = "handle"

    /// Whether this account has been asked to pick a handle and answered:
    /// picked one, skipped the onboarding step, or said "not now" to the
    /// prompt. Once true the prompt never comes back. Sign-out wipes
    /// UserDefaults, so logging in again on this device asks afresh if the
    /// account still has none.
    static var promptHandled: Bool {
        get { UserDefaults.standard.bool(forKey: promptHandledKey) }
        set { UserDefaults.standard.set(newValue, forKey: promptHandledKey) }
    }

    private static let promptHandledKey = "handlePromptHandled"

    /// What was typed, the way it's stored: trimmed, without a leading "@",
    /// lowercased.
    static func normalize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while text.hasPrefix("@") { text.removeFirst() }
        return text
    }

    /// "@joe-mama", for showing a stored handle.
    static func display(_ handle: String) -> String {
        "@\(handle)"
    }

    /// The first rule a normalised handle breaks, or nil if it can be claimed
    /// (as far as this device can tell; whether it's taken is the server's
    /// call).
    static func problem(with handle: String) -> Problem? {
        guard handle.allSatisfy(allowed.contains) else { return .badCharacters }
        guard handle.count >= minLength else { return .tooShort }
        guard handle.count <= maxLength else { return .tooLong }
        guard let first = handle.first, let last = handle.last,
              !separators.contains(first), !separators.contains(last) else { return .badEdges }
        guard !zip(handle, handle.dropFirst()).contains(where: { separators.contains($0) && separators.contains($1) }) else {
            return .doubledSeparators
        }
        guard handle.contains(where: \.isLetter) else { return .noLetters }
        let bare = handle.filter { !separators.contains($0) }
        guard !reserved.contains(handle), !reserved.contains(bare) else { return .reserved }
        guard !ProfanityManager.shared.handleContainsProfanity(handle) else { return .explicit }
        return nil
    }
}

/// Why `DatabaseManager.setHandle` didn't go through.
enum HandleClaimError: Error {
    /// The server refused the handle itself.
    case rejected(Handles.Problem)
    /// Something else went wrong: offline, the function erroring.
    case failed
}
