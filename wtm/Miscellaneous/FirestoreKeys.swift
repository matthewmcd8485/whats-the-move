//
//  FirestoreKeys.swift
//  wtm?
//
//  Single source of truth for Firestore collection and field names.
//

import Foundation

enum FirestoreKeys {
    
    enum Collection {
        static let users = "users"
        static let friends = "friends"
        static let friendRequests = "friend requests"
        static let friendGroups = "friend groups"
        static let boredRequests = "bored requests"
        static let blockedUsers = "blocked users"
        static let reportedUsers = "reported users"
        /// One document per claimed handle, named after it, holding the uid
        /// that owns it. Naming the document after the handle is what makes
        /// two people unable to hold the same one. Written only by the
        /// `setHandle` function; the app may read one by id to search.
        static let handles = "handles"
    }
    
    enum User {
        static let name = "Name"
        static let phoneNumber = "Phone Number"
        /// The account's phone number in E.164 without the "+", e.g.
        /// "16308706109". See `PhoneNumbers.key(from:)`.
        ///
        /// Stored alongside the number so the `findUsersByPhone` function can
        /// match contacts with a query. Matching used to happen on the device,
        /// against every account in the database.
        ///
        /// Held to the last 10 digits until the international rework — which
        /// is why `phoneKeys` exists rather than this field simply changing
        /// meaning.
        static let phoneKey = "Phone Key"
        /// Every value this account should be found by: `phoneKey`, plus the
        /// last-10-digit key it used to be stored under.
        ///
        /// An array so one `array-contains-any` finds accounts whichever
        /// scheme their document was written with — a document
        /// `functions/scripts/migrate.js` hasn't reached yet is keyed the old
        /// way, and a build still running the old app asks the old way.
        static let phoneKeys = "Phone Keys"
        static let userIdentifier = "User Identifier"
        static let fcmToken = "FCM Token"
        static let status = "Status"
        static let substatus = "Substatus"
        static let profileImageURL = "Profile Image URL"
        static let joined = "Joined"
        static let explicit = "Explicit"
        /// Whether the account has asked for its number to be left off its
        /// profile when other people look at it. Absent means shown.
        static let hidesPhoneNumber = "Hides Phone Number"
        /// How many times this account has put something in the tip jar.
        ///
        /// Written by the app itself after StoreKit verifies the purchase, so
        /// it's only as trustworthy as the client — which is the right trade
        /// for a star on a profile. Absent on every account that hasn't
        /// tipped, so readers default it to zero.
        static let tips = "Tips"
        /// The account's handle, without the "@". Only the `setHandle`
        /// function writes it; the security rules refuse it from the app, so
        /// it can't skip the blocked-words or uniqueness checks.
        static let handle = "Handle"
    }

    enum Handle {
        static let userIdentifier = "User Identifier"
        static let claimed = "Claimed"
    }
    
    enum Group {
        static let name = "Name"
        static let groupIdentifier = "Group Identifier"
        static let people = "People"
        static let direct = "Direct"
    }
    
    enum FriendRequest {
        static let name = "Name"
        static let userIdentifier = "User Identifier"
        static let profileImageURL = "Profile Image URL"
    }
    
    enum BoredRequest {
        static let requestIdentifier = "Request Identifier"
        static let groupIdentifier = "Group Identifier"
        /// Everyone the request went to, the sender included.
        ///
        /// Requests are a top-level collection now, so this array is what
        /// makes "every open request for me" a single `arrayContains` query.
        /// Nested under a group, the same question needed one query per group
        /// — and the direct groups that back 1:1 requests accumulate one per
        /// friend you've ever pinged, so that count only ever grew.
        ///
        /// Frozen at send time: someone added to the group afterwards wasn't
        /// invited to this request and shouldn't see it appear late.
        static let recipients = "Recipients"
        static let initiatedBy = "Initiated By"
        /// The sender's uid. Only their *name* used to be recorded, which
        /// can't tell whose request it is when two people in a group share a
        /// name. Absent on requests written by builds before this existed.
        static let initiatorIdentifier = "Initiator Identifier"
        static let postedTime = "Posted Time"
        static let expiresAt = "Expires At"
        static let activity = "Activity"
        static let timeSensitive = "Time Sensitive"
        /// Download URL for the activity artwork, so the push fan-out can
        /// attach it without having to resolve Storage itself.
        static let imageURL = "Image URL"
        /// True on a request made from scratch in explicit mode. The push
        /// fan-out treats it as explicit-only whatever it says.
        static let custom = "Custom"
        /// A homemade request's colour theme, as `CustomVibe.rawValue`.
        static let vibe = "Vibe"

        static func availabilityField(forUID uid: String) -> String { "\(uid) Availability" }
        static func substatusField(forUID uid: String) -> String { "\(uid) Substatus" }
        /// True when the last change to this person's response was a quiet
        /// edit (censoring it after explicit mode went off) rather than a new
        /// answer, which tells the push fan-out to stay silent. Every real
        /// answer writes it back to false.
        static func quietEditField(forUID uid: String) -> String { "\(uid) Quiet Edit" }
    }
    
    enum BlockedUser {
        static let blockingUserIdentifier = "Blocking User's Identifier"
        static let blockedUserIdentifier = "Blocked User's Identifier"
        static let blockedOn = "Blocked On"
    }
    
    enum ReportedUser {
        static let userIdentifier = "User Identifier"
        static let userName = "User Name"
        static let reportedDate = "Reported Date"
        /// Who filed the report. A report used to record only who it was
        /// against, which left no way to tell one person reporting someone
        /// from ten people reporting them — and no way for the rules to stop
        /// an account filing reports in someone else's name.
        static let reportingUserIdentifier = "Reporting User Identifier"
    }
}
