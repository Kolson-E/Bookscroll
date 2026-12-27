import Foundation

/// How much a file inside a ZIP archive (EPUB, DOCX, ODT, FBZ) may unpack to. A few kilobytes
/// can hold gigabytes of zeros; iOS would stop the app for the memory they need. No real book
/// comes near these limits: "War and Peace" is about 4 MB of text.
final class UnpackLimit {
    struct TooLarge: Error {}

    /// The most one file may unpack to.
    let file: Int
    /// The most all files that are kept in memory may unpack to together.
    let total: Int
    private var used = 0

    init(file: Int = 100 << 20, total: Int = 300 << 20) {
        self.file = file
        self.total = total
    }

    /// Reads one file. `extract` hands over its parts; reading stops at a limit. `isKept`: the
    /// file counts for `total` (a picture that is made small and dropped does not).
    func read(isKept: Bool, _ extract: (_ consumer: (Data) throws -> Void) throws -> Void) throws -> Data {
        var data = Data()
        try extract { part in
            guard data.count + part.count <= file, !isKept || used + part.count <= total else { throw TooLarge() }
            if isKept { used += part.count }
            data.append(part)
        }
        return data
    }
}
