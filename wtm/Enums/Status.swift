//
//  Status.swift
//  wtm?
//

import Foundation

enum Status: String, CaseIterable, Identifiable {
    case available = "available"
    case busy = "busy"
    case doNotDisturb = "do not disturb"
    /// Wrote your own status without picking a traffic light. Purple, like an
    /// uncategorised custom response, because it never chose a colour.
    case custom = "custom"

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .available: return "available"
        case .busy: return "busy"
        case .doNotDisturb: return "stfu!"
        case .custom: return "custom"
        }
    }

    /// Heading on the substatus screen.
    var headline: String {
        switch self {
        case .available: return "you are available"
        case .busy: return "you are busy"
        case .doNotDisturb: return "you are not available"
        case .custom: return "custom status"
        }
    }

    /// Wording for the compact picker on the custom status screen.
    var shortLabel: String {
        switch self {
        case .available: return "free"
        case .busy: return "busy"
        case .doNotDisturb: return "stfu!"
        case .custom: return "custom"
        }
    }

    var backgroundColorName: String {
        switch self {
        case .available: return "lightGreenOnLight"
        case .busy: return "lightYellowOnLight"
        case .doNotDisturb: return "lightRedOnLight"
        case .custom: return "lightPurpleOnLight"
        }
    }

    var iconName: String {
        switch self {
        case .available: return "checkmark.circle"
        case .busy: return "questionmark.circle"
        case .doNotDisturb: return "xmark.circle"
        case .custom: return "pencil.circle"
        }
    }

    /// The bare glyph without its ring, for menus and other small labels
    /// where the circle just shrinks the mark inside it.
    var compactIconName: String {
        switch self {
        case .available: return "checkmark"
        case .busy: return "questionmark"
        case .doNotDisturb: return "xmark"
        case .custom: return "pencil"
        }
    }

    var iconColorName: String {
        switch self {
        case .available: return "darkGreenOnLight"
        case .busy: return "darkYellowOnLight"
        case .doNotDisturb: return "darkRedOnLight"
        case .custom: return "darkPurpleOnLight"
        }
    }

    var descriptionText: String {
        switch self {
        case .available: return "let's do something right this instant!"
        case .busy: return "i have better things to do than hang out with you"
        case .doNotDisturb: return "don't even think about talking to me right now"
        case .custom: return "say whatever you want"
        }
    }

    var titleTrailing: String? {
        switch self {
        case .doNotDisturb: return "(silences notifications)"
        default: return nil
        }
    }

    var substatuses: [String] {
        switch self {
        case .available:
            return ["ready to mingle", "literally so bored", "let's do something!", "hmu!", "need something to do", "this app is dumb"]
        case .busy:
            return ["already have plans", "will be free later", "not on my phone today", "don't know what's happening", "tied up at work", "this app is dumb"]
        case .doNotDisturb:
            return ["don't talk to me", "i don't like you", "i'm not free today", "call me when i care", "leave me alone", "this app is dumb"]
        case .custom:
            // Only reachable by writing your own.
            return []
        }
    }
}
