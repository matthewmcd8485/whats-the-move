//
//  DeepLinkRouter.swift
//  wtm?
//
//  Where a notification wants the app to land.
//
//  A push is handled in `AppDelegate` long before the screen that can show it
//  exists: tapping a response button on a cold launch runs `didReceive` while
//  the app is still working out whether anyone is signed in. So the destination
//  is parked here and picked up by whichever view can act on it, however much
//  later that is.
//

import SwiftUI

/// A response chosen from a notification action.
///
/// Both halves of the app's answer to a bored request: the availability that
/// colours the row, and the message shown underneath it.
struct BoredResponseChoice: Hashable, Sendable {
    let status: String
    let substatus: String
}

@Observable
@MainActor
final class DeepLinkRouter {
    static let shared = DeepLinkRouter()

    /// A bored request to open, plus the response already given from the
    /// notification, if the person used one of its buttons.
    struct BoredRequestTarget: Hashable {
        let groupID: String
        let requestID: String
        var chosenResponse: BoredResponseChoice?
    }

    /// Cleared by whoever navigates. Left set, returning to the requests tab
    /// would push the same request again.
    var boredRequest: BoredRequestTarget?

    /// A group to open, from the push sent when someone adds you to one.
    /// Cleared by the groups tab once it has navigated, for the same reason.
    var groupID: String?

    /// Someone whose shared profile link was opened. Cleared by the friends
    /// tab once it has navigated, for the same reason.
    var profileUID: String?

    private init() {}

    /// Takes a URL the system handed the app. Returns false for anything that
    /// isn't one of ours, so the caller can pass it along.
    @discardableResult
    func handle(url: URL) -> Bool {
        guard let uid = ProfileLink.uid(from: url) else { return false }
        profileUID = uid
        return true
    }

    func clearProfile() {
        profileUID = nil
    }

    func openGroup(groupID: String) {
        self.groupID = groupID
    }

    func clearGroup() {
        groupID = nil
    }

    func open(groupID: String, requestID: String, chosenResponse: BoredResponseChoice? = nil) {
        boredRequest = BoredRequestTarget(
            groupID: groupID,
            requestID: requestID,
            chosenResponse: chosenResponse
        )
    }

    func clearBoredRequest() {
        boredRequest = nil
    }
}

// MARK: - Profile links

/// The web link that shares a profile.
///
/// A Universal Link: with the app installed iOS opens it straight in the app,
/// and without it the hosting site's `/u/*` page sends the person to the App
/// Store. The domain has to match the `applinks:` entry in the entitlements
/// and the `apple-app-site-association` file served from `public/`.
///
/// Keyed by uid rather than handle. Handles are optional and can change, which
/// would break every link already sent; a uid never does.
enum ProfileLink {
    static let host = "what-s-the-move-529c1.web.app"

    static func url(forUID uid: String) -> URL? {
        URL(string: "https://\(host)/u/\(uid)")
    }

    /// The uid in a profile link, or nil if `url` isn't one.
    static func uid(from url: URL) -> String? {
        guard url.scheme == "https", url.host() == host else { return nil }
        // ["/", "u", "<uid>"]
        let parts = url.pathComponents
        guard parts.count == 3, parts[1] == "u" else { return nil }
        let uid = parts[2]
        // Firebase uids are short and alphanumeric. Anything else came from a
        // hand-edited link and isn't worth a Firestore read.
        guard !uid.isEmpty, uid.count <= 128,
              uid.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return uid
    }
}
