import Foundation
import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

/// One image of a book: where it is in the text and how big it is.
struct BookImageEntry: Codable, Equatable, Hashable, Sendable {
    /// End of the text of the paragraph the image follows (see `ImageAnchor`).
    var offset: Int
    /// File name inside the book's image folder.
    var file: String
    var width: Int
    var height: Int
    var alt: String

    /// Height divided by width.
    var aspectRatio: CGFloat {
        width > 0 ? CGFloat(height) / CGFloat(width) : 1
    }

    /// The image belongs to the post (or segment) with this range: the range holds the end
    /// of the text before the image.
    func belongs(toStart start: Int, end: Int) -> Bool {
        start < offset && offset <= end
    }
}

/// The images inside books, as files in Application Support
/// (`BookImages/<book id>/<n>.<ext>`, with `images.json` listing them in text order).
/// Thread-safe: it only reads and writes files.
enum BookImageStore {
    /// Longest side of a kept original, in pixels. Larger pictures are scaled down to this.
    static let maximumPixelSize = 4096
    /// Larger files are scaled down, even when they are small enough in pixels.
    static let maximumKeptBytes = 10_000_000
    /// JPEG quality when a picture over the limits is scaled down (the only lossy step).
    static let scaledQuality: CGFloat = 0.92
    /// Formats whose bytes are kept as they are.
    static let keptTypes: [UTType] = [.jpeg, .png, .gif, .heic, .webP]
    /// Images whose longest side is under this are decoration (dots, bullets, a letter drawn
    /// as an image) and are left out. Small pictures larger than that are kept: a formula, a
    /// small figure or a sign that a note or caption refers to.
    static let smallestKeptSide = 24
    /// Thinner images (spacers, lines) are left out.
    static let thinnestKeptSide = 8

    /// True for an image too small or too thin to be more than decoration: dots, spacers and
    /// rules (a line at least 12 times as long as it is thick, under 24 pixels thick).
    static func isDecoration(width: Int, height: Int) -> Bool {
        let longest = max(width, height), shortest = min(width, height)
        if longest < smallestKeptSide || shortest < thinnestKeptSide { return true }
        return shortest < smallestKeptSide && longest >= shortest * 12
    }
    static let manifestName = "images.json"

    /// UI tests use a temporary folder (set before anything reads it).
    static var directory = URL.applicationSupportDirectory.appendingPathComponent("BookImages", isDirectory: true)

    static func folder(bookID: UUID, in root: URL = directory) -> URL {
        root.appendingPathComponent(bookID.uuidString, isDirectory: true)
    }

    /// A new, empty temporary folder for the images of one import.
    static func makeStagingFolder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BookImages-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Checks image data and writes it as `<name>.<ext>` in `folder`, losing as little as possible:
    ///
    /// - JPEG, PNG, GIF, HEIC and WebP up to `maximumPixelSize` and `maximumKeptBytes` keep
    ///   their original bytes. A rotated photo stays as it is; its rotation tag is applied when
    ///   it is shown (`BookImageCache`).
    /// - Other formats (TIFF, BMP and the rest ImageIO reads) become PNG, which is lossless.
    /// - Only a picture over the limits is scaled down to `maximumPixelSize`: JPEG at
    ///   `scaledQuality`, or PNG when it has transparency.
    ///
    /// Width and height are as shown (after rotation). Nil when the data is not an image
    /// ImageIO can show, or the image is too small to be more than decoration.
    static func prepare(_ data: Data, name: String, in folder: URL) -> (file: URL, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = properties[kCGImagePropertyPixelWidth] as? Int,
              var height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        if let orientation = properties[kCGImagePropertyOrientation] as? UInt32, (5...8).contains(orientation) {
            swap(&width, &height)
        }
        guard !isDecoration(width: width, height: height) else { return nil }

        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let withinLimits = max(width, height) <= maximumPixelSize && data.count <= maximumKeptBytes
        if withinLimits, let type, keptTypes.contains(type), let ext = type.preferredFilenameExtension {
            let url = folder.appendingPathComponent("\(name).\(ext)")
            guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
            return (url, width, height)
        }

        // Decoded with its rotation applied, at full size unless it is over the limits.
        let side = withinLimits ? max(width, height) : min(max(width, height), maximumPixelSize)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let hasAlpha: Bool
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: hasAlpha = false
        default: hasAlpha = true
        }
        let lossless = withinLimits || hasAlpha
        let outputType = lossless ? UTType.png : UTType.jpeg
        let url = folder.appendingPathComponent("\(name).\(lossless ? "png" : "jpg")")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, outputType.identifier as CFString, 1, nil) else { return nil }
        let encoding: [CFString: Any] = lossless ? [:] : [kCGImageDestinationLossyCompressionQuality: scaledQuality]
        CGImageDestinationAddImage(destination, image, encoding as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (url, image.width, image.height)
    }

    /// Moves a new book's images into its folder and writes the list. Images without an
    /// anchor are left out. Returns the stored entries, in text order.
    @discardableResult
    static func save(_ images: [ParsedImage], anchors: [ImageAnchor], bookID: UUID, in root: URL = directory) -> [BookImageEntry] {
        guard !anchors.isEmpty else { return [] }
        let folder = folder(bookID: bookID, in: root)
        let manager = FileManager.default
        try? manager.removeItem(at: folder)
        guard (try? manager.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return [] }
        var entries: [BookImageEntry] = []
        for (n, anchor) in anchors.enumerated() where images.indices.contains(anchor.image) {
            let image = images[anchor.image]
            let name = "\(n).\(image.file.pathExtension)"
            let target = folder.appendingPathComponent(name)
            do {
                if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
                try manager.copyItem(at: image.file, to: target)
            } catch {
                continue
            }
            entries.append(BookImageEntry(offset: anchor.offset, file: name, width: image.width, height: image.height, alt: image.alt))
        }
        entries.sort { $0.offset < $1.offset }
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: folder.appendingPathComponent(manifestName), options: .atomic)
        }
        return entries
    }

    /// A book's images in text order; empty when it has none.
    static func entries(bookID: UUID, in root: URL = directory) -> [BookImageEntry] {
        let url = folder(bookID: bookID, in: root).appendingPathComponent(manifestName)
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([BookImageEntry].self, from: data) else { return [] }
        return entries
    }

    static func url(of entry: BookImageEntry, bookID: UUID, in root: URL = directory) -> URL {
        folder(bookID: bookID, in: root).appendingPathComponent(entry.file)
    }

    static func remove(bookID: UUID, in root: URL = directory) {
        try? FileManager.default.removeItem(at: folder(bookID: bookID, in: root))
    }

    /// Bytes used by one book's images.
    static func size(bookID: UUID, in root: URL = directory) -> Int {
        folderSize(folder(bookID: bookID, in: root))
    }

    /// Bytes used by the images of all books.
    static func totalSize(in root: URL = directory) -> Int {
        folderSize(root)
    }

    private static func folderSize(_ folder: URL) -> Int {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in enumerator {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }
}

/// The book images the views show: each book's list, read once, and decoded images, scaled
/// for the screen and decoded off the main thread.
@MainActor
final class BookImageCache {
    static let shared = BookImageCache()

    /// The folder the images are in. UI tests use a temporary folder.
    var root = BookImageStore.directory {
        didSet { entriesByBook = [:]; decoded.removeAllObjects() }
    }

    private var entriesByBook: [UUID: [BookImageEntry]] = [:]
    private let decoded: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    /// The images that belong to a post or segment with this range, in text order.
    func images(bookID: UUID, start: Int, end: Int) -> [BookImageEntry] {
        let all = entries(bookID: bookID)
        guard !all.isEmpty else { return [] }
        // Entries are sorted by offset: find the first one after `start`.
        var low = 0
        var high = all.count
        while low < high {
            let mid = (low + high) / 2
            if all[mid].offset <= start { low = mid + 1 } else { high = mid }
        }
        var result: [BookImageEntry] = []
        var index = low
        while index < all.count, all[index].offset <= end {
            result.append(all[index])
            index += 1
        }
        return result
    }

    func entries(bookID: UUID) -> [BookImageEntry] {
        if let cached = entriesByBook[bookID] { return cached }
        let entries = BookImageStore.entries(bookID: bookID, in: root)
        entriesByBook[bookID] = entries
        return entries
    }

    func url(of entry: BookImageEntry, bookID: UUID) -> URL {
        BookImageStore.url(of: entry, bookID: bookID, in: root)
    }

    /// Books whose lists are being read in the background.
    private var loadingEntries: Set<UUID> = []

    /// Reads the picture lists of these books in the background, so a post row finds its
    /// book's list in memory (`entries` reads it at once only when this has not run).
    func prefetchEntries(_ bookIDs: some Sequence<UUID>) {
        let missing = Array(Set(bookIDs).filter { entriesByBook[$0] == nil && !loadingEntries.contains($0) })
        guard !missing.isEmpty else { return }
        loadingEntries.formUnion(missing)
        let root = root
        Task {
            let lists = await Task.detached(priority: .utility) {
                missing.map { ($0, BookImageStore.entries(bookID: $0, in: root)) }
            }.value
            for (id, entries) in lists {
                loadingEntries.remove(id)
                if entriesByBook[id] == nil, root == self.root { entriesByBook[id] = entries }
            }
        }
    }

    /// Decodes, in the background, the pictures of posts about to come on screen.
    func prefetch(posts: [(bookID: UUID, start: Int, end: Int)]) {
        let unknown = posts.map { $0.bookID }.filter { entriesByBook[$0] == nil }
        if !unknown.isEmpty { prefetchEntries(unknown) }
        for post in posts where entriesByBook[post.bookID] != nil {
            for entry in images(bookID: post.bookID, start: post.start, end: post.end)
            where cachedImage(entry, bookID: post.bookID, pixels: PostImageTile.feedPixels) == nil {
                Task { _ = await image(entry, bookID: post.bookID, pixels: PostImageTile.feedPixels) }
            }
        }
    }

    /// Forgets a book's images (after it was deleted or replaced).
    func invalidate(_ bookID: UUID) {
        entriesByBook[bookID] = nil
    }

    /// A decoded image already in memory, at least `pixels` on its longest side.
    func cachedImage(_ entry: BookImageEntry, bookID: UUID, pixels: Int) -> UIImage? {
        decoded.object(forKey: key(entry, bookID: bookID, pixels: pixels))
    }

    /// The image decoded at most `pixels` on its longest side (nil: full size).
    func image(_ entry: BookImageEntry, bookID: UUID, pixels: Int) async -> UIImage? {
        let key = key(entry, bookID: bookID, pixels: pixels)
        if let image = decoded.object(forKey: key) { return image }
        let url = url(of: entry, bookID: bookID)
        let image = await Task.detached(priority: .userInitiated) {
            Self.decode(url, pixels: pixels)
        }.value
        if let image {
            decoded.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        }
        return image
    }

    private func key(_ entry: BookImageEntry, bookID: UUID, pixels: Int) -> NSString {
        "\(bookID.uuidString)/\(entry.file)@\(pixels)" as NSString
    }

    /// Decodes and scales in one step, so the full-size bitmap is never in memory.
    nonisolated private static func decode(_ url: URL, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, pixels),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
