//
//  ProfileSyncManager.swift
//  wtm?
//
//  Pulls the signed-in user's own profile down from the server and mirrors it
//  into the two places the rest of the app reads it from: UserDefaults for the
//  name, status and substatus, and the on-disk image store for the avatar.
//
//  This used to live in `OnboardingModel.verifyCode` and run exactly once —
//  on the sign-in that created the install. Nothing ever re-ran it, so an
//  existing account signing in on a fresh install got one attempt at its own
//  profile, and anything that went wrong on that attempt left the status and
//  the avatar sitting at their defaults for the life of the install. Launch
//  calls this too now, so the profile heals itself on the next cold start,
//  and edits made on another device turn up here as well.
//

import Foundation
import UIKit
import FirebaseStorage

@MainActor
final class ProfileSyncManager {
    static let shared = ProfileSyncManager()

    private init() {}

    /// Key the avatar is stored under in `ImageStoreManager`.
    private static let imageKey = "profileImage"

    /// Which download URL the image on disk came from, so a launch that finds
    /// the picture unchanged doesn't re-transfer it.
    private static let syncedImageURLKey = "profileImageSyncedURL"

    /// Downloads the user document and mirrors it locally.
    ///
    /// Best-effort throughout: a failure leaves whatever is already cached in
    /// place rather than blanking it, because a launch with no connection
    /// shouldn't wipe the profile someone can otherwise still see.
    func refresh(uid: String) async {
        // Before the round-trip, not after it. Whatever is already on disk
        // is almost always the right picture, and decoding it here — while
        // the launch screen is still up — is what lets the profile tab draw
        // it on its first frame. A launch with no connection gets the same
        // treatment, which is the point of doing it ahead of the fetch
        // rather than inside the success path.
        await warmLocalImage()

        guard let user = try? await DatabaseManager.shared.downloadUser(uid: uid) else {
            Log.database.error("couldn't refresh the signed-in user's own profile")
            return
        }

        apply(user)
        await refreshProfileImage(uid: uid, urlString: user.profileImageURL)
    }

    /// Mirrors a profile into the values the rest of the app reads out of
    /// UserDefaults.
    ///
    /// Deliberately not copying `user.fcmToken` into SecureStorage: it's
    /// whatever install last wrote to this account, which on a reinstall or a
    /// second device isn't this one. `PushManager` resolves the real one.
    func apply(_ user: User) {
        let defaults = UserDefaults.standard
        defaults.set(user.name, forKey: "name")
        defaults.set(user.status, forKey: "status")
        defaults.set(user.substatus, forKey: "substatus")
        defaults.set(user.profileImageURL, forKey: "profileImageURL")
        defaults.set(user.joinedTime, forKey: "joinedTime")
        defaults.set(user.explicit, forKey: "explicit")
        defaults.set(user.hidesPhoneNumber, forKey: PhoneNumberPrivacy.defaultsKey)
        defaults.set(user.tips, forKey: Self.tipCountKey)
        Handles.mine = user.handle
    }

    /// Key the tip count is mirrored under, so the profile can draw its stars
    /// without a round trip.
    static let tipCountKey = "tipCount"

    /// The number of stars to draw on the signed-in user's own profile.
    static var localTipCount: Int {
        UserDefaults.standard.integer(forKey: tipCountKey)
    }

    /// Fetches the avatar and stores it where `MyProfileView` and
    /// `PictureEditView` look for it.
    func refreshProfileImage(uid: String, urlString: String) async {
        guard !AvatarCache.isPlaceholder(urlString) else { return }

        guard needsImageDownload(from: urlString) else {
            // Nothing to transfer, but the profile screen is about to want
            // this decoded. Reading it now — while the launch screen is
            // still up — is what lets the banner open on the photo instead
            // of fading it in.
            await warmLocalImage()
            return
        }

        guard let data = await Self.imageData(uid: uid, urlString: urlString),
              let image = UIImage(data: data) else { return }

        ImageStoreManager.shared.store(image: image, forKey: Self.imageKey)
        UserDefaults.standard.set(urlString, forKey: Self.syncedImageURLKey)
    }

    /// Decodes the avatar on disk into memory ahead of anything asking for it.
    func warmLocalImage() async {
        _ = await ImageStoreManager.shared.loadImage(forKey: Self.imageKey)
    }

    /// Records that the image already on disk is the one at `urlString`, so a
    /// launch refresh doesn't pull back down a picture this device just
    /// uploaded.
    func noteLocalImage(url urlString: String) {
        UserDefaults.standard.set(urlString, forKey: Self.syncedImageURLKey)
    }

    /// Whether the copy on disk is missing or came from a different URL.
    private func needsImageDownload(from urlString: String) -> Bool {
        guard UserDefaults.standard.string(forKey: Self.syncedImageURLKey) == urlString,
              let path = ImageStoreManager.shared.filePath(forKey: Self.imageKey)?.path,
              FileManager.default.fileExists(atPath: path) else { return true }
        return false
    }

    /// The stored download URL is authoritative, so it's tried first. The
    /// Storage path is only reconstructed as a fallback, for accounts whose
    /// document holds a URL that no longer resolves — that reconstruction was
    /// the only route before, and it quietly fails for any picture that
    /// wasn't uploaded under today's file name.
    nonisolated private static func imageData(uid: String, urlString: String) async -> Data? {
        if let url = URL(string: urlString) {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                if (200..<300).contains(status) { return data }
                Log.storage.error("profile image URL returned \(status, privacy: .public)")
            } catch {
                Log.storage.error("profile image URL fetch failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        let reference = Storage.storage().reference(withPath: "profile images/\(uid) - profile image.png")
        do {
            return try await reference.data(maxSize: 2 * 2048 * 2048)
        } catch {
            Log.storage.error("profile image storage fetch failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
