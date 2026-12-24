//
//  BoredActivity.swift
//  wtm?
//
//  What a bored request is asking for: one of the canned activities off the
//  picker, or one the sender wrote themselves with explicit mode on.
//

import UIKit

enum BoredActivity: Hashable {
    case preset(NotificationTitle)
    case custom(CustomActivity)

    /// The phrase after the sender's name, e.g. "wants to get coffee". It's
    /// what gets written to the request's `Activity` and what the push says.
    var phrase: String {
        switch self {
        case .preset(let mood): mood.rawValue
        case .custom(let custom): custom.phrase
        }
    }

    var isCustom: Bool {
        if case .custom = self { return true }
        return false
    }

    /// The sender's own answer, written onto the request as it goes out.
    var senderReply: String {
        switch self {
        case .preset: CustomActivity.defaultReply
        case .custom(let custom): custom.reply
        }
    }

    /// How free the sender says they are, written alongside `senderReply`.
    var senderAvailability: BoredResponseCategory {
        switch self {
        case .preset: .available
        case .custom(let custom): custom.replyCategory
        }
    }

    /// The colour theme a homemade request was made in, so friends see the
    /// same gradient. `nil` for the built-in activities.
    var vibe: CustomVibe? {
        if case .custom(let custom) = self { return custom.vibe }
        return nil
    }

    /// Whether sending this means uploading a picture first, which can take
    /// a lot longer than writing the request itself.
    var needsUpload: Bool {
        if case .custom(let custom) = self, case .photo = custom.artwork { return true }
        return false
    }
}

/// A request made from scratch: the words, the picture and your own reply.
///
/// Always explicit-only. Nobody checks the words or the picture before they go
/// out, so only friends who've opted into explicit mode see it in full; the
/// rest get the same "something naughty" treatment as drinks and drugs.
struct CustomActivity: Hashable {
    /// What a request says you replied if you didn't pick anything.
    static let defaultReply = "i'll be there!"
    /// Long enough for a bit, short enough to fit a notification's title.
    static let characterLimit = 50

    var lead: CustomLead
    /// What fills the blank after the lead, as typed.
    var blank: String
    var artwork: CustomArtwork
    var vibe: CustomVibe
    var reply: String
    var replyCategory: BoredResponseCategory

    var phrase: String {
        "\(lead.rawValue) \(blank.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}

/// The verb between the sender's name and the blank.
enum CustomLead: String, CaseIterable, Identifiable, Hashable {
    case wantsTo = "wants to"
    case wants = "wants"
    case needsTo = "needs to"
    case hasTo = "has to"
    case isDownTo = "is down to"
    case `is` = "is"

    var id: String { rawValue }
}

/// The picture on a custom request.
enum CustomArtwork: Hashable {
    /// No picture: the request gets the purple gradient, the push goes
    /// without an image.
    case gradient
    /// Borrowed from one of the built-in activities.
    case preset(NotificationTitle)
    /// From the camera roll, already shrunk for upload.
    case photo(UIImage)
}

/// The colour theme of a homemade request: its gradient, and the highlight
/// colour of everything on the composer. Stored on the request by raw value.
/// Colours live with `HomemadeArtwork`.
enum CustomVibe: String, CaseIterable, Identifiable, Hashable {
    case purple, blue, green, red, brown, yellow

    var id: String { rawValue }

    /// What the swatch is called.
    var label: String {
        switch self {
        case .purple: "freaky"
        case .blue: "sad boi"
        case .green: "toxic"
        case .red: "red flag"
        case .brown: "dirty"
        case .yellow: "piss"
        }
    }
}
