import SwiftUI

/// Paste a List: turns a written list of titles (`ReadingListText`) into reading list sets of
/// books already in the library. The preview shows what each line matched before anything
/// changes.
@MainActor
struct PasteReadingListSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var replaces = false
    @State private var library: [ReadingListText.LibraryBook] = []

    private var resolved: [ReadingListText.ResolvedSet] {
        ReadingListText.resolve(ReadingListText.parse(text), in: library)
    }

    var body: some View {
        let sets = resolved
        let bookCount = sets.reduce(0) { $0 + $1.bookIDs.count }
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 140)
                        .font(.body)
                        .accessibilityLabel("List")
                        .accessibilityIdentifier("pasteList.text")
                    // The system paste button: no "Allow Paste" question.
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { text = first }
                    }
                    .accessibilityIdentifier("pasteList.paste")
                } footer: {
                    Text("One book per line, in reading order: each line is a set. Put \u{201C} | \u{201D} between books to read together. A line starting with # names a set; the lines under it, up to an empty line, are its books. \u{201C}Title by Author\u{201D} helps with books of the same name.")
                        .foregroundStyle(Theme.secondaryText)
                }
                .listRowBackground(Theme.secondaryBackground)

                if !sets.isEmpty {
                    ForEach(Array(sets.enumerated()), id: \.offset) { index, set in
                        Section {
                            ForEach(Array(set.entries.enumerated()), id: \.offset) { _, item in
                                row(item.entry, item.resolution)
                            }
                        } header: {
                            Text(setName(set, index: index))
                                .textCase(nil)
                        }
                        .listRowBackground(Theme.secondaryBackground)
                    }
                }

                if !app.readingList.sets.isEmpty && bookCount > 0 {
                    Section {
                        Picker("Put them", selection: $replaces) {
                            Text("After the current sets").tag(false)
                            Text("In place of the reading list").tag(true)
                        }
                        .accessibilityIdentifier("pasteList.where")
                    }
                    .listRowBackground(Theme.secondaryBackground)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Paste a List")
            .navigationBarTitleDisplayMode(.inline)
            .themedNavigationBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(bookCount == 1 ? String(localized: "Add 1 Book") : String(localized: "Add \(bookCount) Books")) {
                        save(sets)
                    }
                    .disabled(bookCount == 0)
                    .accessibilityIdentifier("pasteList.add")
                }
            }
            .onAppear {
                library = app.store.allBooks().map { ReadingListText.LibraryBook(id: $0.id, title: $0.title, author: $0.author) }
            }
        }
        .tint(Theme.accent)
    }

    private func setName(_ set: ReadingListText.ResolvedSet, index: Int) -> String {
        if !set.name.isEmpty { return set.name }
        let before = replaces ? 0 : app.readingList.sets.count
        return String(localized: "Set \(before + index + 1)")
    }

    @ViewBuilder
    private func row(_ entry: ReadingListText.Entry, _ resolution: ReadingListText.Resolution) -> some View {
        switch resolution {
        case let .found(id):
            let book = library.first { $0.id == id }
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(book?.title ?? entry.title)
                        .foregroundStyle(Theme.primaryText)
                    if let author = book?.author, !author.isEmpty {
                        Text(author)
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            .accessibilityIdentifier("pasteList.found")
        case .notFound:
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.text)
                        .foregroundStyle(Theme.primaryText)
                    Text("Not in your library: import it first, or use Import Books in Order")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                }
            } icon: {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(.orange)
            }
            .accessibilityIdentifier("pasteList.notFound")
        case .repeated:
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.text)
                        .foregroundStyle(Theme.primaryText)
                    Text("Listed earlier: a book is in one set only")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                }
            } icon: {
                Image(systemName: "arrow.uturn.up.circle")
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func save(_ sets: [ReadingListText.ResolvedSet]) {
        let newSets = sets.compactMap { set -> ReadingSet? in
            let ids = set.bookIDs
            return ids.isEmpty ? nil : ReadingSet(name: set.name, bookIDs: ids)
        }
        app.readingList.addSets(newSets, replacing: replaces && !app.readingList.sets.isEmpty)
        dismiss()
    }
}
