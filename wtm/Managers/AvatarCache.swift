//
//  AvatarCache.swift
//  wtm?
//
//  Profile pictures, kept in memory and on disk so a face that's been seen
//  once doesn't come back as a spinner.
//
//  Before this, every profile picture in the app was fetched on demand: the
//  screen appeared, `AsyncImage` started a download, and a placeholder sat
//  there until it landed. Cloud Storage answers with `Cache-Control: private,
//  max-age=0` unless told otherwise, so even `AsyncImage`'s own HTTP cache
//  had nothing to reuse — every appearance was a fresh transfer of the
//  full-resolution original.
//
//  Three things happen here instead. Pictures are shrunk to display size
//  before they're stored, which is what makes keeping them affordable. They
//  land in a folder under Caches, so they survive relaunches and the system
//  can reclaim the space if it ever needs to. And the decoded image is held
//  in memory, so `CachedImage` can hand it to a view on its first frame
//  rather than one `task` later.
//
//  Staleness is handled two ways, because a cache of other people's faces has
//  to notice when they change one.
//
//  The first is the URL. Replacing a profile picture writes a new Cloud
//  Storage download URL onto the user document — the token in it is reminted
//  on overwrite — and that hashes to a different file here, so a friend whose
//  URL we've re-read is a plain cache miss and downloads fresh. Nothing has
//  to expire for that to work. What it depends on is re-reading the URL,
//  which `LocalCacheManager.refreshFriendStatuses` does at launch and on the
//  friends tab, and which the friend profile screen does live.
//
//  The second is a conditional GET, for the case where the first doesn't
//  fire: a URL that somehow survives an overwrite, or a screen drawing from
//  a `profileImageURL` we haven't refreshed yet. A copy older than
//  `revalidateAfter` is re-requested with the validator the server gave us,
//  so an unchanged picture costs a bodiless 304 and a changed one comes back
//  in full and replaces what's on screen. The picture is never held up by
//  this — it's drawn from the cache first and swapped afterwards if the
//  server had something newer.
//

import UIKit
import CryptoKit
import ImageIO
import Synchronization
import UniformTypeIdentifiers

@MainActor
final class AvatarCache {
    static let shared = AvatarCache()

    /// The longest edge anything is kept at.
    ///
    /// The biggest an avatar is ever drawn is the 450pt profile banner, so
    /// this covers a 3x screen with room to spare. It's also what makes the
    /// disk budget below generous rather than tight: it turns the
    /// multi-megabyte originals older accounts uploaded into ~80KB files.
    nonisolated static let maxPixelSize = 1024

    /// Ceiling for the folder on disk. At the size above that's room for
    /// several hundred people — far more than anyone's friends list — so in
    /// practice the trim never runs.
    nonisolated private static let diskBudget = 40 * 1024 * 1024

    /// Roughly ten decoded pictures. `NSCache` empties itself under memory
    /// pressure, which is fine: the file is still on disk.
    private static let memoryBudget = 48 * 1024 * 1024

    /// How many downloads a prefetch runs at once. Enough to fill a
    /// connection, few enough that it doesn't crowd out whatever the person
    /// is actually looking at.
    private static let prefetchWidth = 4

    /// How long a stored copy is trusted before the server is asked whether
    /// it's still the current one.
    ///
    /// This is a backstop, not the main way a changed photo is noticed — a
    /// new picture usually arrives as a new URL, which doesn't wait for
    /// anything. It's short enough that a friend who changed their photo is
    /// right within a session or two, and long enough that the check costs
    /// each person a couple of hundred bytes a day.
    nonisolated static let revalidateAfter: TimeInterval = 6 * 60 * 60

    /// A copy nothing has looked at or confirmed in this long is dropped on
    /// the next trim, so the pictures people have replaced don't sit here
    /// forever waiting for the size budget to notice them.
    nonisolated private static let maximumAge: TimeInterval = 30 * 24 * 60 * 60

    /// `NSCache` is thread-safe but isn't `Sendable`, and this one is only
    /// ever touched from the main actor anyway.
    private let memory = NSCache<NSString, UIImage>()

    /// In-flight loads, so several views asking for the same face at once
    /// share one download.
    private var inFlight: [URL: Task<CGImage?, Never>] = [:]

    /// Freshness checks already running, so a screen showing the same person
    /// in two places doesn't ask the server twice.
    private var revalidating: Set<URL> = []

    private let directory: URL

    private init() {
        memory.totalCostLimit = Self.memoryBudget
        directory = URL.cachesDirectory.appending(path: "avatars", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - Reads

    /// The picture if it's already decoded in memory.
    ///
    /// Synchronous, which is the whole point: a view can draw it on the frame
    /// it's created on instead of showing a placeholder and waiting.
    func cached(_ url: URL) -> UIImage? {
        memory.object(forKey: Self.key(for: url) as NSString)
    }

    /// Memory, then disk, then the network.
    func image(for url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }

        let task: Task<CGImage?, Never>
        if let existing = inFlight[url] {
            task = existing
        } else {
            let directory = self.directory
            task = Task.detached(priority: .userInitiated) {
                if let onDisk = Self.decode(fileAt: Self.fileURL(for: url, in: directory)) {
                    return onDisk
                }
                return await Self.fetch(url: url, in: directory)
            }
            inFlight[url] = task
        }

        let decoded = await task.value
        inFlight[url] = nil

        guard let decoded else { return nil }
        return remember(decoded, for: url)
    }

    /// Asks the server whether a face we're already showing is still the
    /// current one, and returns the replacement if it isn't.
    ///
    /// Callers draw what the cache gave them first and call this after, so
    /// nothing waits on it. `nil` covers every case where what's on screen is
    /// fine: the copy is recent enough not to ask, the server said it hadn't
    /// changed, or the check didn't get through.
    ///
    /// This is what catches a friend replacing their photo when their new
    /// URL hasn't reached us — if it has, the new URL is a cache miss and
    /// `image(for:)` has already fetched it.
    func revalidate(_ url: URL) async -> UIImage? {
        guard !revalidating.contains(url) else { return nil }
        revalidating.insert(url)
        defer { revalidating.remove(url) }

        let directory = self.directory
        let replaced = await Task.detached(priority: .utility) {
            await Self.cacheOnDisk(url: url, in: directory)
        }.value
        guard replaced else { return nil }

        let decoded = await Task.detached(priority: .utility) {
            Self.decode(fileAt: Self.fileURL(for: url, in: directory))
        }.value
        guard let decoded else { return nil }

        return remember(decoded, for: url)
    }

    // MARK: - Writes

    /// Files away a picture this device already holds — the one just chosen
    /// in the picture editor — under the URL it was uploaded to, so nothing
    /// downloads back a photo that never left.
    func store(_ image: UIImage, for url: URL) {
        if let cgImage = image.cgImage {
            remember(cgImage, for: url)
        }

        let destination = Self.fileURL(for: url, in: directory)
        guard let data = image.jpegData(compressionQuality: Self.jpegQuality) else { return }
        Task.detached(priority: .utility) {
            try? data.write(to: destination, options: .atomic)
        }
    }

    /// Brings the folder up to date with a list of people, a few at a time.
    ///
    /// Downloads the faces that aren't here and re-checks the ones that are
    /// past `revalidateAfter`, which is where most changed photos are caught
    /// — launch runs this over the whole friends list, so by the time anyone
    /// opens a profile the picture is both present and current.
    ///
    /// Nothing is decoded or held in memory: the point is only that the right
    /// bytes are local by the time a screen asks for them.
    func prefetch(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let directory = self.directory

        await withTaskGroup(of: Void.self) { group in
            var remaining = urls.makeIterator()

            for _ in 0..<Self.prefetchWidth {
                guard let url = remaining.next() else { break }
                group.addTask(priority: .background) { _ = await Self.cacheOnDisk(url: url, in: directory) }
            }

            // One more starts each time one finishes, so the width above is a
            // ceiling on concurrent transfers rather than a batch size.
            while await group.next() != nil {
                guard let url = remaining.next() else { continue }
                group.addTask(priority: .background) { _ = await Self.cacheOnDisk(url: url, in: directory) }
            }
        }
    }

    /// Brings the whole friends list's faces up to date, in the background.
    ///
    /// Shared by launch and by signing in, which want exactly the same
    /// thing: the image URLs re-read, then every picture either fetched or
    /// confirmed still current, with none of it on the path to getting the
    /// app on screen.
    ///
    /// `refreshFriendStatuses` has to run first because it's what fills in
    /// the image URLs — the friends refresh itself only carries names. It
    /// also means the friends tab opens on a warm cache instead of making
    /// that round-trip itself.
    static func warmFriendAvatars(myUID: String) {
        Task {
            let cache = AvatarCache.shared
            cache.pruneDisk()

            // Whatever the last run already knew about, in case this one's
            // refresh is slow or the network is gone.
            await cache.prefetch(LocalCacheManager.shared.cachedAvatarURLs())

            await LocalCacheManager.shared.refreshFriendStatuses(myUID: myUID)
            await cache.prefetch(LocalCacheManager.shared.cachedAvatarURLs())
        }
    }

    /// Trims the folder back under budget, oldest first.
    ///
    /// Fire-and-forget: it's a directory listing and, almost always, no
    /// deletions, so there's nothing for a caller to wait on.
    func pruneDisk() {
        let directory = self.directory
        Task.detached(priority: .background) { Self.prune(directory) }
    }

    /// Empties the cache. Called when someone signs out, so the next account
    /// on this device doesn't inherit the last one's friends' faces.
    func wipe() {
        memory.removeAllObjects()
        inFlight.removeAll()
        Self.deadURLs.withLock { $0.removeAll() }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    @discardableResult
    private func remember(_ image: CGImage, for url: URL) -> UIImage {
        let wrapped = UIImage(cgImage: image)
        memory.setObject(
            wrapped,
            forKey: Self.key(for: url) as NSString,
            cost: image.bytesPerRow * image.height
        )
        return wrapped
    }

    // MARK: - Placeholder URLs

    /// The strings the backend writes when there's no picture.
    nonisolated private static let placeholders: Set<String> = [
        "No profile picture yet", "No profile image yet", "no url", "user deleted", ""
    ]

    /// The picture a stored URL string points at, or `nil` when it's one of
    /// the backend's "no picture" markers.
    ///
    /// Everywhere that reads a `profileImageURL` has to know these, or it
    /// shows a broken image where the rest of the app shows a silhouette.
    nonisolated static func pictureURL(from urlString: String?) -> URL? {
        guard let urlString, !placeholders.contains(urlString) else { return nil }
        return URL(string: urlString)
    }

    /// Whether a stored URL string is one of those markers.
    nonisolated static func isPlaceholder(_ urlString: String) -> Bool {
        placeholders.contains(urlString)
    }
}

// MARK: - Off the main actor
//
// All of this runs inside detached tasks, so none of it is isolated to the
// main actor the way the rest of the type is.

nonisolated private extension AvatarCache {
    static let jpegQuality: CGFloat = 0.8

    /// Statuses that mean the file is gone or off limits, not that the
    /// request was unlucky. Asking again won't change the answer.
    static let permanentFailures: Set<Int> = [401, 403, 404, 410]

    /// URLs that came back with one of those this session. Skipped from then
    /// on, so a friend whose stored URL is stale costs one request and one
    /// log line instead of one per prefetch and per appearance.
    static let deadURLs = Mutex<Set<URL>>([])

    /// Downloads, shrinks and writes. Returns the decoded picture.
    static func fetch(url: URL, in directory: URL) async -> CGImage? {
        _ = await cacheOnDisk(url: url, in: directory)
        return decode(fileAt: fileURL(for: url, in: directory))
    }

    /// Makes sure the display-sized copy on disk exists and is current.
    ///
    /// Returns whether the bytes changed, so a caller showing the old ones
    /// knows to redraw.
    static func cacheOnDisk(url: URL, in directory: URL) async -> Bool {
        if deadURLs.withLock({ $0.contains(url) }) { return false }

        let destination = fileURL(for: url, in: directory)
        let validated = try? destination
            .resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate

        // Recent enough to take on trust. This is the answer almost every
        // time, and it costs one stat call.
        if let validated, Date().timeIntervalSince(validated) < revalidateAfter {
            return false
        }

        var request = URLRequest(url: url)
        // Our own copy is the cache, so URLSession shouldn't keep a second
        // one — its would be of the full-size original, which is the thing
        // this whole file exists to avoid holding onto.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // With a copy already here, ask the server only whether it still
        // matches. An unchanged picture comes back as a bodiless 304.
        if validated != nil, let etag = storedETag(of: destination) {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            Log.storage.error("avatar download failed")
            return false
        }

        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200

        // Unchanged. Push the validation date forward so the next few hours
        // of appearances don't ask again.
        if status == 304 {
            touch(destination)
            return false
        }

        guard (200..<300).contains(status) else {
            if permanentFailures.contains(status) {
                // Two concurrent requests for the same URL can both land
                // here; only the first one to record it logs.
                guard deadURLs.withLock({ $0.insert(url).inserted }) else { return false }
                // The friends store is main-actor only, so the name is looked
                // up there. Not awaited: nothing here depends on it.
                Task { @MainActor in
                    let owner = LocalCacheManager.shared.cachedFriendName(forAvatarURL: url)
                        ?? (UserDefaults.standard.string(forKey: "profileImageURL") == url.absoluteString ? "you" : "someone not in your friends list")
                    Log.storage.error("avatar URL returned \(status, privacy: .public) for \(owner, privacy: .private), not retrying it this session: \(url.path(), privacy: .private)")
                }
            } else {
                Log.storage.error("avatar URL returned \(status, privacy: .public)")
            }
            return false
        }

        guard let shrunk = downsampledJPEG(from: data),
              (try? shrunk.write(to: destination, options: .atomic)) != nil else { return false }

        // After the write, because an atomic write swaps in a new file and
        // takes the old one's attributes with it.
        if let etag = http?.value(forHTTPHeaderField: "ETag") {
            storeETag(etag, on: destination)
        }

        // A first download isn't a change anyone is looking at.
        return validated != nil
    }

    /// The validator the server last gave us for the bytes on disk.
    ///
    /// Kept as an extended attribute rather than in a table somewhere so it
    /// lives and dies with the file it describes — a trimmed picture can't
    /// leave a validator behind for a copy that no longer exists.
    static func storedETag(of file: URL) -> String? {
        file.withUnsafeFileSystemRepresentation { path -> String? in
            guard let path else { return nil }
            let length = getxattr(path, etagAttribute, nil, 0, 0, 0)
            guard length > 0 else { return nil }

            var bytes = [UInt8](repeating: 0, count: length)
            guard getxattr(path, etagAttribute, &bytes, length, 0, 0) == length else { return nil }
            return String(bytes: bytes, encoding: .utf8)
        }
    }

    static func storeETag(_ etag: String, on file: URL) {
        let bytes = Array(etag.utf8)
        file.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = setxattr(path, etagAttribute, bytes, bytes.count, 0, 0)
        }
    }

    static var etagAttribute: String { "com.matthew.wtm.avatar-etag" }

    /// Records that the file was confirmed current just now. Doubles as the
    /// "recently used" mark the trim sorts on.
    static func touch(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    /// Re-encodes at display size.
    ///
    /// `CGImageSourceCreateThumbnailAtIndex` is what keeps this cheap: it
    /// scales during decode, so a 3024px original never exists as a full
    /// bitmap in memory.
    static func downsampledJPEG(from data: Data) -> Data? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions(cacheImmediately: false)) else {
            return nil
        }

        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            encoded,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }

        CGImageDestinationAddImage(
            destination,
            thumbnail,
            [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return encoded as Data
    }

    /// Reads a stored copy, decoding it fully here rather than lazily at draw
    /// time — this runs off the main actor, and the first draw doesn't.
    ///
    /// Deliberately doesn't touch the file: the modification date is when the
    /// bytes were last confirmed current, and a read proves nothing about
    /// that.
    static func decode(fileAt file: URL) -> CGImage? {
        guard FileManager.default.fileExists(atPath: file.path),
              let source = CGImageSourceCreateWithURL(file as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions(cacheImmediately: true))
    }

    static func thumbnailOptions(cacheImmediately: Bool) -> CFDictionary {
        [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: cacheImmediately
        ] as CFDictionary
    }

    static func prune(_ directory: URL) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys
        ) else { return }

        let entries = files
            .compactMap { file -> (url: URL, validated: Date, size: Int)? in
                guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
                return (file, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
            }
            .sorted { $0.validated > $1.validated }

        let now = Date()
        var kept = 0
        for entry in entries {
            // A picture nobody has looked at in a month — most often one
            // somebody has since replaced — goes regardless of the budget.
            if now.timeIntervalSince(entry.validated) > maximumAge {
                try? FileManager.default.removeItem(at: entry.url)
                continue
            }

            kept += entry.size
            if kept > diskBudget {
                try? FileManager.default.removeItem(at: entry.url)
            }
        }
    }

    /// Cloud Storage download URLs are long and carry a token, so they're
    /// hashed rather than escaped into a file name.
    static func key(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func fileURL(for url: URL, in directory: URL) -> URL {
        directory.appending(path: key(for: url) + ".jpg")
    }
}

// MARK: - Shrinking

extension UIImage {
    /// A copy no larger than `AvatarCache.maxPixelSize` on its longest edge.
    ///
    /// Everything that keeps or uploads a profile picture goes through this.
    /// A photo straight out of the picker is around 3000px square, which is
    /// eight times more than anything here draws and, as a PNG, fifteen-odd
    /// megabytes for every friend to download.
    func avatarSized() -> UIImage {
        let longestEdge = max(size.width, size.height)
        let limit = CGFloat(AvatarCache.maxPixelSize) / scale
        guard longestEdge > limit else { return self }

        let ratio = limit / longestEdge
        let target = CGSize(width: size.width * ratio, height: size.height * ratio)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.opaque = true

        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
