import SwiftUI

/// The bar of a select mode: Select All or Deselect All, and Delete with the count.
@MainActor
struct SelectionBar: View {
    let count: Int
    let total: Int
    let selectAll: () -> Void
    let deselectAll: () -> Void
    let delete: () -> Void
    /// "readingList" gives "readingList.selectAll" and "readingList.deleteSelected".
    let identifierPrefix: String

    private var allSelected: Bool { total > 0 && count >= total }

    var body: some View {
        HStack {
            Button(allSelected ? String(localized: "Deselect All") : String(localized: "Select All")) {
                if allSelected { deselectAll() } else { selectAll() }
            }
            .disabled(total == 0)
            .accessibilityIdentifier("\(identifierPrefix).selectAll")
            Spacer()
            Button(role: .destructive, action: delete) {
                Text(count == 0 ? String(localized: "Delete") : String(localized: "Delete (\(count))"))
                    .fontWeight(.semibold)
            }
            .disabled(count == 0)
            .accessibilityIdentifier("\(identifierPrefix).deleteSelected")
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Theme.background)
        .overlay(alignment: .top) { ThemedDivider() }
    }
}
