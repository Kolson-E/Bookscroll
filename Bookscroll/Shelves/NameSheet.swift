import SwiftUI
import UniformTypeIdentifiers

/// Asks for a name in a sheet with a large text field (an alert's field is small and hard to
/// read). The field has focus at once; Return saves.
@MainActor
struct NameSheet: View {
    let title: String
    var placeholder: String = String(localized: "Name")
    var message: String?
    let confirmTitle: String
    /// False: the confirm button waits for a name.
    var allowsEmpty = false
    /// Accessibility identifier of the text field.
    let identifier: String
    let onSave: (String) -> Void

    @State private var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(
        title: String,
        initial: String = "",
        placeholder: String = String(localized: "Name"),
        message: String? = nil,
        confirmTitle: String,
        allowsEmpty: Bool = false,
        identifier: String,
        onSave: @escaping (String) -> Void
    ) {
        self.title = title
        self.placeholder = placeholder
        self.message = message
        self.confirmTitle = confirmTitle
        self.allowsEmpty = allowsEmpty
        self.identifier = identifier
        self.onSave = onSave
        _text = State(initialValue: initial)
    }

    private var canSave: Bool {
        allowsEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // Two lines tall at least, growing to four: a long name wraps and stays
                    // visible instead of scrolling out of a one-line field.
                    TextField(placeholder, text: $text, axis: .vertical)
                        .lineLimit(2...4)
                        .font(.title3)
                        .foregroundStyle(Theme.primaryText)
                        .padding(.vertical, 6)
                        .focused($isFocused)
                        .submitLabel(.done)
                        .onChange(of: text) { _, value in
                            // Return in a field that wraps types a line break: it saves instead.
                            guard value.contains(where: \.isNewline) else { return }
                            text = value.filter { !$0.isNewline }
                            save()
                        }
                        .accessibilityIdentifier(identifier)
                } footer: {
                    if let message {
                        Text(message)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                .listRowBackground(Theme.secondaryBackground)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .themedNavigationBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("name.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, action: save)
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                        .accessibilityIdentifier("name.save")
                }
            }
            .onAppear { isFocused = true }
        }
        .presentationDetents([.medium, .large])
        .tint(Theme.accent)
    }

    private func save() {
        guard canSave else { return }
        onSave(text.trimmingCharacters(in: .whitespacesAndNewlines))
        dismiss()
    }
}

extension View {
    /// Presents `NameSheet` while `isPresented` is true. `initial` is read when it opens.
    func nameSheet(
        isPresented: Binding<Bool>,
        title: String,
        initial: @autoclosure @escaping () -> String = "",
        message: String? = nil,
        confirmTitle: String,
        allowsEmpty: Bool = false,
        identifier: String,
        onSave: @escaping (String) -> Void
    ) -> some View {
        sheet(isPresented: isPresented) {
            NameSheet(
                title: title, initial: initial(), message: message, confirmTitle: confirmTitle,
                allowsEmpty: allowsEmpty, identifier: identifier, onSave: onSave
            )
        }
    }

    /// Reading list from a folder: asks for a name, then opens Files (`ReadingListFolderImport`).
    func readingListFolderImport(isPresented: Binding<Bool>, showsProblemsAsAlert: Bool) -> some View {
        modifier(ReadingListFolderImport(isActive: isPresented, showsProblemsAsAlert: showsProblemsAsAlert))
    }
}

/// Name first, then pick a folder (or books) in Files: the books are imported and become
/// reading list sets in name order, called by the name ("Name 1", "Name 2", … or just "Name"
/// for one set). An empty name keeps the folder's own names.
@MainActor
struct ReadingListFolderImport: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var isActive: Bool
    /// Outside the reading list, a problem found at once (no books in the folder) shows as an
    /// alert; inside it, as its note.
    let showsProblemsAsAlert: Bool
    @State private var name = ""
    @State private var picksAfterNaming = false
    @State private var isPicking = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isActive, onDismiss: {
                if picksAfterNaming {
                    picksAfterNaming = false
                    isPicking = true
                }
            }) {
                NameSheet(
                    title: String(localized: "Reading List from Folder"),
                    message: String(localized: "Then choose a folder (or books) in Files. Each book becomes a set, in name order, so the books are read one after another; a subfolder becomes one set of books read together. The sets are called by this name: \u{201C}Name 1\u{201D}, \u{201C}Name 2\u{201D}, and so on."),
                    confirmTitle: String(localized: "Choose Folder"),
                    identifier: "readingListImport.name"
                ) { entered in
                    name = entered
                    picksAfterNaming = true
                }
            }
            .fileImporter(
                isPresented: $isPicking,
                allowedContentTypes: [.folder] + BookFormat.importableTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case let .success(urls):
                    app.importReadingList(urls, name: name)
                case let .failure(error):
                    app.readingListImportNote = error.localizedDescription
                }
                if showsProblemsAsAlert, let note = app.readingListImportNote, app.readingListImport == nil {
                    app.errorMessage = note
                    app.readingListImportNote = nil
                }
            }
    }
}
