//
//  Status.swift
//  wtm?
//

import Foundation

enum Status: String, CaseIterable, Identifiable {
    case available = "available"
    case busy = "busy"
    case doNotDisturb = "do not disturb"

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .available: return "available"
        case .busy: return "busy"
        case .doNotDisturb: return "stfu!"
        }
    }

    /// Heading on the status editor.
    var headline: String {
        switch self {
        case .available: return "you are available"
        case .busy: return "you are tentative"
        case .doNotDisturb: return "you are busy"
        }
    }

    /// Wording for the tabs along the top of the status editor.
    var shortLabel: String {
        switch self {
        case .available: return "free"
        case .busy: return "busy"
        case .doNotDisturb: return "stfu!"
        }
    }

    var backgroundColorName: String {
        switch self {
        case .available: return "lightGreenOnLight"
        case .busy: return "lightYellowOnLight"
        case .doNotDisturb: return "lightRedOnLight"
        }
    }

    var iconName: String {
        switch self {
        case .available: return "checkmark.circle"
        case .busy: return "questionmark.circle"
        case .doNotDisturb: return "xmark.circle"
        }
    }

    /// The bare glyph without its ring, for menus and other small labels
    /// where the circle just shrinks the mark inside it.
    var compactIconName: String {
        switch self {
        case .available: return "checkmark"
        case .busy: return "questionmark"
        case .doNotDisturb: return "xmark"
        }
    }

    var iconColorName: String {
        switch self {
        case .available: return "darkGreenOnLight"
        case .busy: return "darkYellowOnLight"
        case .doNotDisturb: return "darkRedOnLight"
        }
    }

    var descriptionText: String {
        switch self {
        case .available: return "let's do something right this instant!"
        case .busy: return "i have better things to do than hang out with you"
        case .doNotDisturb: return "don't even think about talking to me right now"
        }
    }

    var titleTrailing: String? {
        switch self {
        case .doNotDisturb: return "(silences notifications)"
        default: return nil
        }
    }

    /// The canned substatuses on this status's tab. Writing your own is
    /// offered under every one of them.
    var substatuses: [String] {
        switch self {
        case .available:
            return ["ready to mingle", "literally so bored", "let's do something!", "hmu!", "need something to do", "this app is dumb"]
        case .busy:
            return ["already have plans", "will be free later", "not on my phone today", "don't know what's happening", "tied up at work", "this app is dumb"]
        case .doNotDisturb:
            return ["don't talk to me", "i don't like you", "i'm not free today", "call me when i care", "leave me alone", "this app is dumb"]
        }
    }

    /// Extra canned substatuses offered only with explicit mode on. Not every
    /// one trips `ProfanityManager`, so `isExplicitPreset` is what keeps the
    /// rest hidden from friends who have explicit mode off.
    /// Must match `EXPLICIT_PRESETS` in `functions/profanity.js`.
    var explicitSubstatuses: [String] {
        switch self {
        case .available:
            return ["down bad, taking applications", "bored enough to text my ex", "will third wheel for food", "dtf (down to function)", "free and making bad choices", "single and ready to fuck up"]
        case .busy:
            return ["maybe, if you're paying", "only if my ex isn't coming", "might ghost. no promises.", "hungover and full of regret", "busy disappointing my parents", "faking having my shit together"]
        case .doNotDisturb:
            return ["busy ignoring you specifically", "i'd rather eat glass", "dead inside, try never", "blocked you in my heart", "touch grass, not my phone", "go fuck yourself, respectfully"]
        }
    }

    /// The canned substatuses to offer right now: the explicit ones join in
    /// with explicit mode on, ahead of the "this app is dumb" that closes
    /// every list.
    func offeredSubstatuses(explicit: Bool) -> [String] {
        guard explicit else { return substatuses }
        var messages = substatuses
        let insertAt = messages.last == "this app is dumb" ? messages.count - 1 : messages.count
        messages.insert(contentsOf: explicitSubstatuses, at: insertAt)
        return messages
    }

    /// Every explicit canned substatus, folded for lookup.
    private static let explicitPresets = Set(allCases.flatMap(\.explicitSubstatuses).map(fold))

    /// Whether `text` is one of the explicit canned substatuses, under any
    /// status. Matched case-insensitively, since the pill lowercases anyway.
    static func isExplicitPreset(_ text: String) -> Bool {
        explicitPresets.contains(fold(text))
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
