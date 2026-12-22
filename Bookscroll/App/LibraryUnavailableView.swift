import SwiftUI

/// Shown instead of the app when the library on disk cannot be opened (a full disk, or a
/// damaged file). It changes no file, so the library can open at the next try.
struct LibraryUnavailableView: View {
    let details: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Library unavailable", systemImage: "exclamationmark.triangle")
        } description: {
            Text("Bookscroll could not open your library. Your books have not been deleted. Make sure your device has free storage, then try again. Do not delete the app: that deletes your library.")
                .accessibilityIdentifier("library.unavailable")
            ScrollView {
                Text(verbatim: details)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 160)
        } actions: {
            Button("Try Again", action: retry)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("library.unavailable.retry")
        }
    }
}
