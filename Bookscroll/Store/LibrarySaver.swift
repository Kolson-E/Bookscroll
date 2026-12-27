import Foundation
import SwiftData

/// Saves the library and says so when a save fails (a full disk, for example). The changes stay
/// in the context, and each later save tries them again, so the reader hears about it once and
/// not at every page: the next message comes only after a save has gone well in between.
final class LibrarySaver {
    /// Called with the message for the reader.
    var onFailure: ((String) -> Void)?
    private(set) var isFailing = false
    private let write: (ModelContext) throws -> Void

    init(write: @escaping (ModelContext) throws -> Void = { try $0.save() }) {
        self.write = write
    }

    /// Returns false when the changes could not be saved.
    @discardableResult
    func save(_ context: ModelContext) -> Bool {
        guard context.hasChanges else { return true }
        do {
            try write(context)
            isFailing = false
            return true
        } catch {
            if !isFailing {
                isFailing = true
                onFailure?("Your last changes are not saved yet: \(error.localizedDescription) Make sure your device has free storage, and keep Bookscroll open: it tries again at the next change.")
            }
            return false
        }
    }
}
