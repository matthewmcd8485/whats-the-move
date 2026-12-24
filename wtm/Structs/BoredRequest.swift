//
//  BoredRequest.swift
//  wtm?
//
//  Created by Matthew McDonnell on 7/2/21.
//

import Foundation

struct BoredRequest {
    let groupID: String
    let requestID: String
    let activity: String
    let postedTime: Date
    /// Not fixed at send time: the sender can end a request early or push it
    /// back, so this moves after the fact.
    var expiresAt: Date
    let initiatedBy: String
    /// The sender's uid. `nil` on requests written before the field existed;
    /// see `isMine` for what stands in for it.
    let initiatorUID: String?
    var people: [BoredRequestUser]
    /// Whether the sender flipped "this is important" when sending it, which
    /// also sent the push as time sensitive.
    let isTimeSensitive: Bool
    /// Made from scratch rather than picked off the activity list. Always
    /// explicit-only, and its picture comes from `imageURL`.
    let isCustom: Bool
    /// The artwork's download URL. Only read for custom requests; the
    /// built-in activities draw their bundled image instead.
    let imageURL: String?
    /// A homemade request's colour theme. `nil` on everything else, and on
    /// one from a newer build with a theme this one doesn't know.
    let vibe: CustomVibe?

    init(groupID: String, requestID: String, activity: String, postedTime: Date, expiresAt: Date, initiatedBy: String, initiatorUID: String? = nil, isTimeSensitive: Bool = false, isCustom: Bool = false, imageURL: String? = nil, vibe: CustomVibe? = nil, people: [BoredRequestUser]) {
        self.groupID = groupID
        self.requestID = requestID
        self.activity = activity
        self.postedTime = postedTime
        self.expiresAt = expiresAt
        self.initiatedBy = initiatedBy
        self.initiatorUID = initiatorUID
        self.isTimeSensitive = isTimeSensitive
        self.isCustom = isCustom
        self.imageURL = imageURL
        self.vibe = vibe
        self.people = people
    }
    
    init() {
        groupID = ""
        requestID = ""
        activity = ""
        postedTime = Date()
        expiresAt = Date()
        initiatedBy = ""
        initiatorUID = nil
        isTimeSensitive = false
        isCustom = false
        imageURL = nil
        vibe = nil
        people = [BoredRequestUser]()
    }

    /// Whether someone with explicit mode off should only see this as
    /// "something naughty": drink, drugs, sexy time, or anything homemade.
    /// Must match the check in `fanOutBoredRequest`.
    var isExplicitOnly: Bool {
        isCustom || (NotificationTitle(rawValue: activity)?.isExplicitOnly ?? false)
    }

    /// The longest a request can stay open, counted from when it was sent.
    /// Extending tops up what's left, so without a ceiling a request could be
    /// pushed back indefinitely and sit on everyone's list for days.
    static let maximumLifetime: TimeInterval = 24 * 60 * 60

    /// The furthest out this request's expiry is allowed to go.
    var latestExpiry: Date { postedTime.addingTimeInterval(Self.maximumLifetime) }
    
    /// Whether you're the one who sent this — which is what decides who may
    /// expire it, and which way round a direct request reads.
    ///
    /// The recorded uid answers it outright. Requests written before that field
    /// existed hold only the sender's *name*, so those fall back to comparing
    /// names: inside a group that also matches anyone who shares a name with
    /// the sender, which is why it's the fallback rather than the answer.
    var isMine: Bool {
        if let initiatorUID {
            return initiatorUID == SecureStorage.uid
        }
        let myName = UserDefaults.standard.string(forKey: "name") ?? ""
        return !myName.isEmpty
            && initiatedBy.caseInsensitiveCompare(myName) == .orderedSame
    }
    
    /// Whether this request has run out of time. The list filters on it, so a
    /// request whose expiry has been pulled forward drops off everyone's.
    var hasExpired: Bool { expiresAt <= Date() }
}
