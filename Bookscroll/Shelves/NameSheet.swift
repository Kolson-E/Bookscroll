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

    /// Reading plan from a folder: asks for a name, then opens Files (`ReadingPlanFolderImport`).
    /// `onCreated` gets the new plan's id.
    func readingPlanFolderImport(isPresented: Binding<Bool>, onCreated: @escaping (UUID) -> Void = { _ in }) -> some View {
        modifier(ReadingPlanFolderImport(isActive: isPresented, onCreated: onCreated))
    }
}

/// Name first, then pick a folder (or books) in Files: the books are imported and become one
/// reading plan with that name, read one book after another in file-number order.
@MainActor
struct ReadingPlanFolderImport: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var isActive: Bool
    let onCreated: (UUID) -> Void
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
                    title: String(localized: "Reading Plan from Folder"),
                    placeholder: String(localized: "Plan name"),
                    message: String(localized: "Then choose a folder (or books) in Files. Its books become one plan with this name, in the order of their file numbers (002 before 003 before 010). The feed reads them one after another: when you finish a book, the next one starts in the same feed."),
                    confirmTitle: String(localized: "Choose Folder"),
                    identifier: "planImport.name"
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
                    if let id = app.importReadingPlan(urls, name: name) { onCreated(id) }
                case let .failure(error):
                    app.planImportNote = error.localizedDescription
                }
                // A problem found at once (no books there) shows as an alert.
                if let note = app.planImportNote, app.planImport == nil {
                    app.errorMessage = note
                    app.planImportNote = nil
                }
            }
    }
}
