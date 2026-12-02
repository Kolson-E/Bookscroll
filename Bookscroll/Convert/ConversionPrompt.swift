import Foundation
import SwiftUI

/// What to do with Kindle, Word and other files that Bookscroll reads only as EPUB.
enum ConversionChoice: String, CaseIterable, Identifiable, Sendable {
    /// Ask each time such files are imported (the default).
    case ask
    /// Convert them without asking.
    case always
    /// Leave them out.
    case never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: return String(localized: "Ask Each Time")
        case .always: return String(localized: "Always Convert")
        case .never: return String(localized: "Never Convert")
        }
    }

    static let key = "convertToEPUB"

    static func current(_ defaults: UserDefaults = .standard) -> ConversionChoice {
        defaults.string(forKey: key).flatMap(ConversionChoice.init) ?? .ask
    }
}

/// An import waiting for the reader's answer: convert its files to EPUB, or leave them out.
struct ConversionPrompt: Identifiable {
    let id = UUID()
    let files: [URL]
    /// Called once with the answer.
    let decide: (Bool) -> Void

    var title: String {
        files.count == 1
            ? String(localized: "Convert \u{201C}\(files[0].lastPathComponent)\u{201D} to EPUB?")
            : String(localized: "Convert \(files.count) Files to EPUB?")
    }

    var message: String {
        let kinds = EPUBConverter.summary(of: files)
        return String(localized: "Bookscroll reads these as EPUB: \(kinds). It can convert them and import the EPUBs. Your files stay as they are. Kindle books bought from the Kindle store have DRM and cannot be converted.")
    }
}

extension AppModel {
    /// Asks whether to convert `files` to EPUB (or follows the setting), then calls `then`
    /// with the answer. No files: nothing is asked and `then` is not called.
    func confirmConversion(of files: [URL], defaults: UserDefaults = .standard, then: @escaping (Bool) -> Void) {
        guard !files.isEmpty else { return }
        switch ConversionChoice.current(defaults) {
        case .always: then(true)
        case .never: then(false)
        case .ask: conversionPrompts.append(ConversionPrompt(files: files, decide: then))
        }
    }

    /// The reader's answer to the first prompt. `always` also stops the asking.
    func answerConversion(_ prompt: ConversionPrompt, convert: Bool, always: Bool = false, defaults: UserDefaults = .standard) {
        conversionPrompts.removeAll { $0.id == prompt.id }
        if always { defaults.set(ConversionChoice.always.rawValue, forKey: ConversionChoice.key) }
        prompt.decide(convert)
    }
}

/// Shows the first waiting conversion prompt as an alert.
struct ConversionPromptModifier: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        let prompt = app.conversionPrompts.first
        content.alert(
            prompt?.title ?? "",
            isPresented: Binding(get: { prompt != nil }, set: { _ in }),
            presenting: prompt
        ) { prompt in
            Button(String(localized: "Convert and Import")) { app.answerConversion(prompt, convert: true) }
                .accessibilityIdentifier("conversion.convert")
            Button(String(localized: "Always Convert")) { app.answerConversion(prompt, convert: true, always: true) }
                .accessibilityIdentifier("conversion.always")
            Button(String(localized: "Don\u{2019}t Import"), role: .cancel) { app.answerConversion(prompt, convert: false) }
                .accessibilityIdentifier("conversion.skip")
        } message: { prompt in
            Text(prompt.message)
        }
    }
}

extension View {
    /// Asks whether to convert imported Kindle, Word and other files to EPUB.
    func conversionPrompts() -> some View {
        modifier(ConversionPromptModifier())
    }
}
