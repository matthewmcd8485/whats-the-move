//
//  BoredResponseCategory.swift
//  wtm?
//
//  The availability half of an answer to a bored request.
//
//  Firestore stores it as a free-form string, and the three original values
//  were spelled out by hand at every site that read or wrote one. They're
//  collected here because there's now a fourth: a reply that arrived without a
//  category at all, which is what a custom message is when someone didn't say
//  whether they're actually free.
//

import SwiftUI

enum BoredResponseCategory: String, CaseIterable, Identifiable, Sendable {
    case available = "available"
    case busy = "busy"
    case notAvailable = "not available"
    /// Replied with a message, but didn't say whether they're free.
    case uncategorized = "custom"
    /// Got an explicit-only request with explicit mode off and passed on it
    /// without looking. Only reachable from that request's prompt, never
    /// picked from a list.
    case optedOut = "opted out"

    public var id: String { rawValue }

    /// What the request shows for someone who hasn't answered. Not a case —
    /// it's the absence of one, and it can't be chosen.
    static let noResponse = "no response"

    /// The three that have their own list of canned messages. `uncategorized`
    /// is reachable only by writing your own, so it has no preset screen.
    static let presetCategories: [BoredResponseCategory] = [.available, .busy, .notAvailable]

    /// The choices on the custom reply screen. Everything but `optedOut`,
    /// which you can only get to by passing on an explicit-only request.
    static let customCategories: [BoredResponseCategory] = presetCategories + [.uncategorized]

    /// Sent back to the sender, one at a time and at random, when someone
    /// without explicit mode passes on their explicit-only request. Clean on
    /// purpose: the whole point is that this person didn't want the dirt.
    static let optOutMessages = [
        "you must think you're so cool",
        "i don't need your shenanigans to have a good time",
        "i'm telling mom",
        "my lawyer advised me not to open this",
        "i'll be at home, being a good influence",
        "some of us have morals. and bedtimes.",
        "you're a bad influence and i love that for you. but no.",
        "i'm going to pretend this never happened",
        "i'm too pure for whatever this is",
        "not tonight, rebel without a cause",
        "i'll stick to juice boxes, thanks",
        "wow. so edgy.",
        "my grandma reads my notifications",
        "i choose wholesome. every single time.",
        "this is why we can't have nice things"
    ]

    var iconName: String {
        switch self {
        case .available: "checkmark.circle"
        case .busy: "questionmark.circle"
        case .notAvailable: "xmark.circle"
        // Not a traffic light, because it isn't one: this reply never picked a
        // colour, so it gets its own.
        case .uncategorized: "pencil.circle"
        case .optedOut: "xmark.shield"
        }
    }

    /// The bare glyph without its ring, for menus, alert buttons and other
    /// small labels where the circle just shrinks the mark inside it.
    var compactIconName: String {
        switch self {
        case .available: "checkmark"
        case .busy: "questionmark"
        case .notAvailable: "xmark"
        case .uncategorized: "pencil"
        case .optedOut: "xmark.shield"
        }
    }

    var color: Color {
        switch self {
        case .available: .green
        case .busy: .wtmDarkYellow
        case .notAvailable: .red
        case .uncategorized: .purple
        case .optedOut: .pink
        }
    }

    /// Wording for the response menu.
    var menuLabel: String {
        switch self {
        case .available: "yeah, i'm free"
        case .busy: "mmm, maybe?"
        case .notAvailable: "no, i'm not free"
        case .uncategorized: "no comment"
        case .optedOut: "not my thing"
        }
    }

    /// Wording for the compact category picker on the custom reply screen.
    var shortLabel: String {
        switch self {
        case .available: "free"
        case .busy: "maybe"
        case .notAvailable: "nope"
        case .uncategorized: "custom"
        case .optedOut: "opted out"
        }
    }

    /// Heading on the message-picking screens.
    var headline: String {
        switch self {
        case .available: "you are available"
        case .busy: "you are busy"
        case .notAvailable: "you are not available"
        case .uncategorized: "custom response"
        case .optedOut: "doesn't want any part of this"
        }
    }

    /// The message written by the matching one-tap notification action, which
    /// is the wording of the button itself — so what shows up in the app is
    /// what was actually pressed.
    var notificationActionMessage: String {
        switch self {
        case .available: "count me in!"
        case .busy: "might be busy today"
        case .notAvailable: "stop talking to me"
        case .uncategorized, .optedOut: ""
        }
    }

    /// The canned messages offered after picking this category.
    var presetMessages: [String] {
        switch self {
        case .available:
            [
                "lmk what time", "sounds good", "i'll be there!", "i'll drive",
                "on my way!", "ok!", "so excited!", "can't wait to see you all", "sounds fun",
                "i was literally about to text you", "cancelling my other plans for this",
                "finally, someone remembered i exist", "joe"
            ]
        case .busy:
            [
                "already have plans", "maybe later?", "tomorrow would work better",
                "don't know what's happening", "maybe when i get off work",
                "gotta ask my parents", "won't have a car today", "ask me again in an hour",
                "depends who else is going", "if i can get out of bed",
                "my couch and i are in a committed relationship", "joe"
            ]
        case .notAvailable:
            [
                "already have plans today", "i'm not in town", "i don't like you",
                "i'm not free today", "call me when i care", "leave me alone",
                "at work all day", "got dragged into some other stuff",
                "already with people i actually care about", "get out of my face",
                "hearing from you ruined my day", "i'm washing my hair",
                "pretending i didn't see this", "joe"
            ]
        case .uncategorized, .optedOut:
            []
        }
    }

    /// Extra canned messages offered only with explicit mode on. Every one
    /// has to trip `ProfanityManager`, so they're hidden from anyone who has
    /// explicit mode off.
    var explicitPresetMessages: [String] {
        switch self {
        case .available:
            [
                "hell yeah", "abso-fucking-lutely", "fuck yes", "get your ass over here",
                "damn right i'm in", "say less, bitch", "let's get shitfaced"
            ]
        case .busy:
            [
                "hell if i know", "shit, maybe?", "ask me when i give a damn",
                "too damn busy", "my schedule is fucked", "this is some bullshit timing"
            ]
        case .notAvailable:
            [
                "hell no", "fuck you", "get your ass out of my dms", "pissing me off",
                "up yours", "not a chance in hell", "eat shit", "fuck off, i'm busy"
            ]
        case .uncategorized, .optedOut:
            []
        }
    }

    /// The canned messages to offer right now: the explicit ones join in with
    /// explicit mode on, ahead of the "joe" that always closes the list.
    var offeredMessages: [String] {
        guard ExplicitMode.isOn else { return presetMessages }
        var messages = presetMessages
        let insertAt = messages.last == "joe" ? messages.count - 1 : messages.count
        messages.insert(contentsOf: explicitPresetMessages, at: insertAt)
        return messages
    }
}
