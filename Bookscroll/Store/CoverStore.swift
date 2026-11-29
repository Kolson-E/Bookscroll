import Foundation
import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

/// Book covers and the reader's own avatar photos, as small JPEG files in Application Support
/// (`Covers/<book id>.jpg` and `Covers/<book id>-photo.jpg`). They stay out of the database so
/// the library store stays small. Thread-safe: it only reads and writes files.
enum CoverStore {
    /// Longest side of a stored image, in pixels. An avatar is at most 56 points (168 pixels at 3x).
    static let maximumPixelSize = 360

    static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Covers", isDirectory: true)
    }

    static func url(bookID: UUID, photo: Bool, in folder: URL = directory) -> URL {
        folder.appendingPathComponent(bookID.uuidString + (photo ? "-photo" : "") + ".jpg")
    }

    /// Scales `data` (any image format ImageIO reads) down and stores it as JPEG.
    /// Returns false when the data is not an image.
    @discardableResult
    static func save(_ data: Data, bookID: UUID, photo: Bool = false, in folder: URL = directory) -> Bool {
        guard let jpeg = thumbnailJPEG(from: data) else { return false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try jpeg.write(to: url(bookID: bookID, photo: photo, in: folder), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func remove(bookID: UUID, photo: Bool, in folder: URL = directory) {
        try? FileManager.default.removeItem(at: url(bookID: bookID, photo: photo, in: folder))
    }

    static func removeAll(bookID: UUID, in folder: URL = directory) {
        remove(bookID: bookID, photo: false, in: folder)
        remove(bookID: bookID, photo: true, in: folder)
    }

    static func hasImage(bookID: UUID, photo: Bool, in folder: URL = directory) -> Bool {
        FileManager.default.fileExists(atPath: url(bookID: bookID, photo: photo, in: folder).path)
    }

    /// The reader's photo when there is one, else the cover.
    static func imageData(bookID: UUID, in folder: URL = directory) -> Data? {
        (try? Data(contentsOf: url(bookID: bookID, photo: true, in: folder)))
            ?? (try? Data(contentsOf: url(bookID: bookID, photo: false, in: folder)))
    }

    /// The file an avatar shows: the reader's photo, else the cover; nil when there is neither.
    /// Safe on any thread.
    static func thumbnailURL(bookID: UUID, in folder: URL = directory) -> URL? {
        let photo = url(bookID: bookID, photo: true, in: folder)
        if FileManager.default.fileExists(atPath: photo.path) { return photo }
        let cover = url(bookID: bookID, photo: false, in: folder)
        return FileManager.default.fileExists(atPath: cover.path) ? cover : nil
    }

    /// Bytes used by all covers and photos.
    static func totalSize(in folder: URL = directory) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    static func thumbnailJPEG(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

/// Decoded avatars for the views, keyed by book. Files are read and decoded off the main
/// thread (`load`, `prefetch`), at the size an avatar shows, so drawing a row never waits for
/// a file. `version` changes when an image changes, so views that read it redraw.
@MainActor
@Observable
final class CoverCache {
    static let shared = CoverCache()

    /// Longest side an avatar is decoded at: the largest avatar (about 64 points) at 3x.
    static let avatarPixels = 200

    private(set) var version = 0
    @ObservationIgnored private let images: NSCache<NSUUID, UIImage> = {
        let cache = NSCache<NSUUID, UIImage>()
        // About 160 KB each: up to about 60 MB.
        cache.totalCostLimit = 60 * 1024 * 1024
        return cache
    }()
    @ObservationIgnored private var missing: Set<UUID> = []
    /// Books whose avatar shows the initial by choice.
    @ObservationIgnored private var hidden: Set<UUID> = []
    @ObservationIgnored private var loads: [UUID: Task<UIImage?, Never>] = [:]
    @ObservationIgnored var folder = CoverStore.directory

    /// The decoded avatar when it is in memory; nil when it is not loaded yet, there is none,
    /// or the reader chose the initial. Never reads a file.
    func cachedImage(for bookID: UUID) -> UIImage? {
        _ = version
        if hidden.contains(bookID) { return nil }
        return images.object(forKey: bookID as NSUUID)
    }

    /// True when the book is known to have no picture (or shows its initial): nothing to load.
    func hasNoImage(_ bookID: UUID) -> Bool {
        hidden.contains(bookID) || missing.contains(bookID)
    }

    /// Reads and decodes the avatar off the main thread.
    func load(_ bookID: UUID) async -> UIImage? {
        if hidden.contains(bookID) || missing.contains(bookID) { return nil }
        if let image = images.object(forKey: bookID as NSUUID) { return image }
        if let running = loads[bookID] { return await running.value }
        let folder = folder
        let generation = version
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            Self.decode(bookID: bookID, folder: folder)
        }
        loads[bookID] = task
        let image = await task.value
        loads[bookID] = nil
        // An image that changed while it loaded is loaded again by the views (`version`).
        guard generation == version else { return image }
        if let image {
            images.setObject(image, forKey: bookID as NSUUID, cost: Self.cost(of: image))
        } else {
            missing.insert(bookID)
        }
        return image
    }

    /// Starts loading the avatars of books about to come on screen.
    func prefetch(_ bookIDs: some Sequence<UUID>) {
        var seen = Set<UUID>()
        for id in bookIDs where seen.insert(id).inserted {
            guard !hasNoImage(id), images.object(forKey: id as NSUUID) == nil, loads[id] == nil else { continue }
            Task { _ = await load(id) }
        }
    }

    /// Reads and decodes at once, on the calling thread. Only for images drawn off screen in
    /// one pass (share cards), where there is no later redraw.
    func imageNow(for bookID: UUID) -> UIImage? {
        if hidden.contains(bookID) { return nil }
        if let image = images.object(forKey: bookID as NSUUID) { return image }
        guard let image = Self.decode(bookID: bookID, folder: folder) else { return nil }
        images.setObject(image, forKey: bookID as NSUUID, cost: Self.cost(of: image))
        return image
    }

    /// The file the avatar shows (photo, else cover), or nil when it shows the first letter.
    func thumbnailURL(for bookID: UUID) -> URL? {
        hidden.contains(bookID) ? nil : CoverStore.thumbnailURL(bookID: bookID, in: folder)
    }

    /// Forgets a book's images after they changed on disk.
    func invalidate(_ bookID: UUID) {
        images.removeObject(forKey: bookID as NSUUID)
        missing.remove(bookID)
        version += 1
    }

    func setHidden(_ bookIDs: Set<UUID>) {
        guard bookIDs != hidden else { return }
        hidden = bookIDs
        version += 1
    }

    func invalidateAll() {
        images.removeAllObjects()
        missing = []
        version += 1
    }

    private static func cost(of image: UIImage) -> Int {
        Int(image.size.width * image.size.height * image.scale * image.scale * 4)
    }

    /// The photo or the cover, decoded and scaled in one step to `avatarPixels`.
    nonisolated static func decode(bookID: UUID, folder: URL) -> UIImage? {
        guard let url = CoverStore.thumbnailURL(bookID: bookID, in: folder),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: avatarPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
