//
//  ImageStoreManager.swift
//  wtm?
//
//  Created by Matthew McDonnell on 5/31/21.
//
//  Where the signed-in user's own avatar lives. Friends' pictures go through
//  `AvatarCache` instead: those are derived from the server and can be
//  reclaimed at any time, whereas this one is the copy your own profile shows
//  offline, so it sits in Documents and isn't pruned.
//

import Foundation
import UIKit

// The only stored property is an `NSCache`, which is thread-safe.
final class ImageStoreManager: @unchecked Sendable {
    static let shared = ImageStoreManager()

    /// Decoded images, so a screen that's shown the avatar once doesn't read
    /// and decode the file again on the next visit — and so the profile can
    /// draw it on its first frame instead of fading it in.
    private let memory = NSCache<NSString, UIImage>()

    private init() {
        memory.countLimit = 4
    }

    public func filePath(forKey key: String) -> URL? {
        let fileManager = FileManager.default
        guard let documentURL = fileManager.urls(for: .documentDirectory, in: FileManager.SearchPathDomainMask.userDomainMask).first else { return nil }
        
        return documentURL.appendingPathComponent(key + ".png")
    }
    
    /// Writes a display-sized JPEG.
    ///
    /// This used to keep the full-resolution PNG the picker handed over —
    /// fifteen-odd megabytes for a modern phone camera, which is a slow read
    /// and a slower decode every single time the profile screen wants it.
    /// Nothing draws this larger than a full-width banner.
    ///
    /// The file name still ends `.png`, because several places reconstruct
    /// that path and the format is read from the bytes rather than the
    /// extension.
    public func store(image: UIImage, forKey key: String) {
        let sized = image.avatarSized()
        guard let jpegRepresentation = sized.jpegData(compressionQuality: 0.85),
              let filePath = filePath(forKey: key) else { return }

        memory.setObject(sized, forKey: key as NSString)

        do {
            try jpegRepresentation.write(to: filePath, options: .atomic)
        } catch let err {
            Log.storage.error("Saving file resulted in error: \(err.localizedDescription, privacy: .public)")
        }
    }

    /// The image if it's already decoded in memory. Synchronous, so a view
    /// can draw it without waiting on a `task`.
    public func cachedImage(forKey key: String) -> UIImage? {
        memory.object(forKey: key as NSString)
    }

    /// Reads and decodes off the main thread, then remembers the result.
    public func loadImage(forKey key: String) async -> UIImage? {
        if let hit = cachedImage(forKey: key) { return hit }

        guard let filePath = filePath(forKey: key) else { return nil }
        let data = await Task.detached(priority: .userInitiated) {
            try? Data(contentsOf: filePath)
        }.value

        guard let data, let image = UIImage(data: data) else { return nil }
        memory.setObject(image, forKey: key as NSString)
        return image
    }

    public func retrieveImage(forKey key: String) -> UIImage? {
        if let hit = cachedImage(forKey: key) { return hit }

        guard let filePath = self.filePath(forKey: key),
              let fileData = FileManager.default.contents(atPath: filePath.path) else { return nil }
        let image = UIImage(data: fileData)
        if let image { memory.setObject(image, forKey: key as NSString) }
        return image
    }
}
