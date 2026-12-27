import SwiftUI

/// Shelves: the reader's own groups of books, and the reading plans. A shelf can be read as
/// its own feed; a plan is read one book after another.
@MainActor
struct ShelvesView: View {
    @Environment(AppModel.self) private var app
    @State private var path = NavigationPath()
    @State private var isNaming = false
    @State private var isImportingPlan = false
    /// Select mode: plans and shelves are ticked, then deleted together.
    @State private var isSelecting = false
    @State private var selection: Set<UUID> = []
    @State private var isConfirmingDelete = false

    private var plans: [ReadingPlan] { app.readingPlans.plans }
    private var allIDs: [UUID] { plans.map(\.id) + app.shelves.shelves.map(\.id) }
    private var isEmpty: Bool { plans.isEmpty && app.shelves.shelves.isEmpty && app.planImport == nil }

    var body: some View {
        NavigationStack(path: $path) {
            List(selection: isSelecting ? $selection : nil) {
                if !plans.isEmpty || app.planImport != nil || app.planImportNote != nil {
                    Section {
                        ForEach(plans) { plan in
                            NavigationLink(value: PlanRoute(id: plan.id)) {
                                ReadingPlanRow(plan: plan)
                            }
                            .listRowBackground(Theme.background)
                            .accessibilityIdentifier("plan.row")
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { plans[$0].id }
                            for id in ids { app.readingPlans.delete(id) }
                        }
                        .onMove { app.readingPlans.move(fromOffsets: $0, toOffset: $1) }
                        planImportStatus
                    } header: {
                        sectionHeader(String(localized: "Reading Plans"))
                    }
                }
                Section {
                    ForEach(app.shelves.shelves) { shelf in
                        NavigationLink(value: shelf.id) {
                            ShelfRow(shelf: shelf)
                        }
                        .listRowBackground(Theme.background)
                        .accessibilityIdentifier("shelf.row")
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { app.shelves.shelves[$0].id }
                        for id in ids { app.shelves.delete(id) }
                    }
                    .onMove { app.shelves.move(fromOffsets: $0, toOffset: $1) }
                } header: {
                    if !plans.isEmpty && !app.shelves.shelves.isEmpty {
                        sectionHeader(String(localized: "Shelves"))
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .modifier(ForcedEditMode(isOn: isSelecting))
            .overlay {
                if isEmpty {
                    ContentUnavailableView {
                        Label("No shelves", systemImage: "square.stack")
                    } description: {
                        Text("Group books, like \u{201C}Holiday reading\u{201D} or \u{201C}Philosophy\u{201D}. A book can be on more than one shelf, and a shelf can be read as its own feed. A reading plan reads a numbered folder of books one after another.")
                            .foregroundStyle(Theme.secondaryText)
                    } actions: {
                        Button { startNaming() } label: {
                            Text("New Shelf").foregroundStyle(Theme.background)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("shelves.empty.new")
                        Button { isImportingPlan = true } label: {
                            Label("Reading Plan from Folder", systemImage: "books.vertical")
                                .foregroundStyle(Theme.primaryText)
                        }
                        .buttonStyle(.bordered)
                        // The text colour on a faint fill: the accent on its own tint was only
                        // just readable on Sepia.
                        .tint(Theme.secondaryText)
                        .accessibilityIdentifier("shelves.empty.plan")
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if !isSelecting { ReadingListEntry() }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isSelecting {
                    SelectionBar(
                        count: selection.count,
                        total: allIDs.count,
                        selectAll: { selection = Set(allIDs) },
                        deselectAll: { selection = [] },
                        delete: { isConfirmingDelete = true },
                        identifierPrefix: "shelves"
                    )
                }
            }
            .navigationTitle("Shelves")
            .themedNavigationBar()
            .navigationDestination(for: UUID.self) { id in
                ShelfDetailView(shelfID: id)
            }
            .navigationDestination(for: PlanRoute.self) { route in
                ReadingPlanDetailView(planID: route.id)
            }
            .toolbar {
                if !isSelecting && !allIDs.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        EditButton()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if isSelecting {
                        Button(String(localized: "Done")) {
                            withAnimation {
                                isSelecting = false
                                selection = []
                            }
                        }
                        .fontWeight(.semibold)
                        .accessibilityHint("Leaves select mode")
                        .accessibilityIdentifier("shelves.doneSelecting")
                    } else {
                        Menu {
                            Button { startNaming() } label: {
                                Label("New Shelf", systemImage: "square.stack")
                            }
                            .accessibilityIdentifier("shelves.newShelf")
                            Button { isImportingPlan = true } label: {
                                Label("Reading Plan from Folder\u{2026}", systemImage: "books.vertical")
                            }
                            .accessibilityIdentifier("shelves.planFromFolder")
                            if !allIDs.isEmpty {
                                Divider()
                                Button {
                                    withAnimation {
                                        selection = []
                                        isSelecting = true
                                    }
                                } label: {
                                    Label("Select", systemImage: "checkmark.circle")
                                }
                                .accessibilityIdentifier("shelves.select")
                            }
                        } label: {
                            Label("New", systemImage: "plus")
                        }
                        .accessibilityHint("A new shelf, a reading plan from a folder, or select plans and shelves")
                        .accessibilityIdentifier("shelves.new")
                    }
                }
            }
            .onChange(of: allIDs) { _, ids in selection.formIntersection(ids) }
            .confirmationDialog(deleteTitle, isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button(String(localized: "Delete"), role: .destructive) {
                    for id in selection {
                        if app.readingPlans.plan(id: id) != nil {
                            app.readingPlans.delete(id)
                        } else {
                            app.shelves.delete(id)
                        }
                    }
                    selection = []
                    isSelecting = false
                }
            } message: {
                Text("The books stay in your library, with their places.")
            }
            .nameSheet(isPresented: $isNaming, title: String(localized: "New Shelf"), confirmTitle: String(localized: "Create"), allowsEmpty: true, identifier: "shelf.name") { name in
                if let id = app.shelves.create(name: ShelfStore.newShelfName(name)) { path.append(id) }
            }
            .readingPlanFolderImport(isPresented: $isImportingPlan) { id in
                path.append(PlanRoute(id: id))
            }
        }
    }

    private var deleteTitle: String {
        let planCount = selection.filter { app.readingPlans.plan(id: $0) != nil }.count
        let shelfCount = selection.count - planCount
        switch (planCount, shelfCount) {
        case (_, 0): return planCount == 1 ? String(localized: "Delete 1 reading plan?") : String(localized: "Delete \(planCount) reading plans?")
        case (0, _): return shelfCount == 1 ? String(localized: "Delete 1 shelf?") : String(localized: "Delete \(shelfCount) shelves?")
        default: return String(localized: "Delete \(planCount) plans and \(shelfCount) shelves?")
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.secondaryText)
            .textCase(nil)
            .accessibilityAddTraits(.isHeader)
    }

    /// A plan import: its progress, then anything it could not add.
    @ViewBuilder
    private var planImportStatus: some View {
        if let progress = app.planImport {
            VStack(alignment: .leading, spacing: 6) {
                Text("Adding books to the plan: \(progress.done) of \(progress.total)")
                    .font(.subheadline)
                    .foregroundStyle(Theme.primaryText)
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                Text("If Bookscroll closes, the import goes on when you open it again.")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            .padding(.vertical, 4)
            .listRowBackground(Theme.background)
            .selectionDisabled()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("shelves.planImportProgress")
        } else if let note = app.planImportNote {
            HStack(alignment: .top, spacing: 8) {
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 0)
                Button {
                    app.planImportNote = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.secondaryText)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
            }
            .listRowBackground(Theme.background)
            .selectionDisabled()
        }
    }

    private func startNaming() {
        isNaming = true
    }
}

/// Select mode: the list is in edit mode, with ticks. Otherwise the list keeps the edit mode
/// it has, so the Edit button still reorders.
private struct ForcedEditMode: ViewModifier {
    let isOn: Bool
    @Environment(\.editMode) private var inherited

    func body(content: Content) -> some View {
        let mode: Binding<EditMode>? = isOn ? .constant(.active) : inherited
        return content.environment(\.editMode, mode)
    }
}

/// The way into the reading list, above the shelves.
@MainActor
private struct ReadingListEntry: View {
    @Environment(AppModel.self) private var app

    private var detail: String {
        let sets = app.readingList.sets
        guard !sets.isEmpty else { return String(localized: "Read sets of books in order, like a playlist") }
        _ = app.libraryVersion
        let books = app.store.allBooks()
        let finished = Set(books.filter { $0.finishedAt != nil }.map(\.id))
        let statuses = ReadingListStore.statuses(of: sets, finished: finished, library: Set(books.map(\.id)))
        guard let index = statuses.firstIndex(of: .current) else { return String(localized: "Every set is done") }
        return String(localized: "Now: \(app.readingList.displayName(of: sets[index])) of \(sets.count) sets")
    }

    var body: some View {
        VStack(spacing: 0) {
            Button { app.presentReadingList() } label: {
                HStack(spacing: 12) {
                    Image(systemName: "list.number")
                        .font(.title3)
                        .foregroundStyle(Theme.accent)
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reading List")
                            .font(.headline)
                            .foregroundStyle(Theme.primaryText)
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("shelves.readingList")
            ThemedDivider()
        }
        .background(Theme.background)
    }
}

/// A shelf in the list: the first covers, the name and the number of books.
@MainActor
private struct ShelfRow: View {
    @Environment(AppModel.self) private var app
    let shelf: ShelfRecord
    @ScaledMetric(relativeTo: .headline) private var scaledSize: CGFloat = 32
    private var size: CGFloat { min(scaledSize, 48) }

    private var books: [Book] {
        shelf.bookIDs.prefix(3).compactMap { app.store.book(id: $0) }
    }

    private var count: Int {
        shelf.bookIDs.filter { app.store.book(id: $0) != nil }.count
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                if books.isEmpty {
                    Circle()
                        .fill(Theme.secondaryBackground)
                        .frame(width: size, height: size)
                        .overlay(Image(systemName: "square.stack").foregroundStyle(Theme.secondaryText))
                }
                ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                    AvatarView(title: book.title, author: book.author, size: size, textStyle: .headline, bookID: book.id)
                        .overlay(Circle().stroke(Theme.background, lineWidth: 2))
                        .offset(x: CGFloat(index) * size * 0.55)
                        .zIndex(Double(3 - index))
                }
            }
            .frame(width: size * (1 + 0.55 * 2), alignment: .leading)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(shelf.name)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                Text("\(count) books")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// The books of one shelf, in the reader's order.
@MainActor
struct ShelfDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("feedMode") private var feedModeRaw = "mix"
    @AppStorage("feedShelfID") private var feedShelfID = ""
    @AppStorage(FocusFeed.key) private var focusShelfID = ""
    let shelfID: UUID
    @State private var isAddingBooks = false
    @State private var isRenaming = false
    @State private var isConfirmingDelete = false
    @State private var newName = ""

    private var shelf: ShelfRecord? { app.shelves.shelf(id: shelfID) }

    private var books: [Book] {
        _ = app.libraryVersion
        return (shelf?.bookIDs ?? []).compactMap { app.store.book(id: $0) }
    }

    var body: some View {
        let books = self.books
        List {
            if !books.isEmpty {
                Button { readInFeed() } label: {
                    // An HStack, not a Label: see the Finished line in the Library.
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: "text.bubble")
                            .accessibilityHidden(true)
                        Text("Read as Feed")
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.headline)
                }
                .listRowBackground(Theme.background)
                .accessibilityHint("Shows the books of this shelf, mixed, in the feed")
                .accessibilityIdentifier("shelf.readInFeed")
            }
            ForEach(books) { book in
                Button { app.presentJump(bookID: book.id) } label: {
                    ShelfBookRow(book: book)
                }
                .buttonStyle(.plain)
                .listRowBackground(Theme.background)
                .accessibilityHint("Opens Jump to")
                .contextMenu {
                    Button { app.presentJump(bookID: book.id) } label: {
                        Label("Jump to\u{2026}", systemImage: "list.bullet.indent")
                    }
                    Button(role: .destructive) { app.shelves.remove([book.id], from: shelfID) } label: {
                        Label("Remove from Shelf", systemImage: "minus.circle")
                    }
                }
            }
            .onDelete { offsets in
                let ids = Set(offsets.map { books[$0].id })
                app.shelves.remove(ids, from: shelfID)
            }
            .onMove { app.shelves.moveBooks(on: shelfID, fromOffsets: $0, toOffset: $1) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .overlay {
            if books.isEmpty {
                ContentUnavailableView {
                    Label("No books on this shelf", systemImage: "books.vertical")
                } description: {
                    Text("Add books from your library.")
                        .foregroundStyle(Theme.secondaryText)
                } actions: {
                    Button { isAddingBooks = true } label: {
                        Text("Add Books").foregroundStyle(Theme.background)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("shelf.empty.add")
                }
            }
        }
        .navigationTitle(shelf?.name ?? "Shelf")
        .navigationBarTitleDisplayMode(.inline)
        .themedNavigationBar()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !books.isEmpty { EditButton() }
                Menu {
                    Button { isAddingBooks = true } label: {
                        Label("Add or Remove Books\u{2026}", systemImage: "checklist")
                    }
                    Button {
                        newName = shelf?.name ?? ""
                        isRenaming = true
                    } label: {
                        Label("Rename\u{2026}", systemImage: "pencil")
                    }
                    Button(role: .destructive) { isConfirmingDelete = true } label: {
                        Label("Delete Shelf", systemImage: "trash")
                    }
                } label: {
                    Label("Shelf actions", systemImage: "ellipsis.circle")
                }
                .accessibilityIdentifier("shelf.actions")
            }
        }
        .sheet(isPresented: $isAddingBooks) {
            ShelfMembersSheet(shelfID: shelfID)
                .environment(app)
        }
        .nameSheet(isPresented: $isRenaming, title: String(localized: "Rename Shelf"), initial: newName, confirmTitle: String(localized: "Rename"), identifier: "shelf.rename") { name in
            app.shelves.rename(shelfID, to: name)
        }
        .confirmationDialog("Delete \u{201C}\(shelf?.name ?? "")\u{201D}?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Delete Shelf", role: .destructive) {
                app.shelves.delete(shelfID)
                dismiss()
            }
        } message: {
            Text("The books stay in your library.")
        }
    }

    private func readInFeed() {
        focusShelfID = ""
        feedShelfID = shelfID.uuidString
        feedModeRaw = "shelf"
        app.selectedTab = .feed
    }
}

/// A book on a shelf: avatar, title, author and progress.
@MainActor
struct ShelfBookRow: View {
    let book: Book
    @ScaledMetric(relativeTo: .headline) private var scaledSize: CGFloat = 40
    private var size: CGFloat { min(scaledSize, 56) }

    private var status: String {
        if book.finishedAt != nil { return "Finished" }
        return "\(TextUtils.percent(book.positionOffset, of: book.totalCharacters))% read"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(title: book.title, author: book.author, size: size, textStyle: .title3, bookID: book.id)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                Text(book.author)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(book.title), by \(book.author). \(status).")
    }
}

/// Choose which library books are on a shelf.
@MainActor
struct ShelfMembersSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let shelfID: UUID
    @State private var selected: Set<UUID> = []
    @State private var loaded = false

    @State private var sorted = SortedLibrary()

    var body: some View {
        let library = sorted.items(app.store.allBooks(), version: app.libraryVersion)
        NavigationStack {
            List {
                ForEach(library) { item in
                    let book = item.book
                    let isOn = selected.contains(item.id)
                    Button {
                        if isOn { selected.remove(item.id) } else { selected.insert(item.id) }
                    } label: {
                        HStack(spacing: 12) {
                            ShelfBookRow(book: book)
                            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isOn ? Theme.accent : Theme.secondaryText)
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Theme.background)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(book.title), by \(book.author)")
                    .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
                    .accessibilityIdentifier("shelf.member")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .overlay {
                if library.isEmpty {
                    ContentUnavailableView("Your library is empty", systemImage: "books.vertical")
                }
            }
            .navigationTitle(app.shelves.shelf(id: shelfID)?.name ?? "Shelf")
            .navigationBarTitleDisplayMode(.inline)
            .themedNavigationBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        let order = library.map(\.id).filter { selected.contains($0) }
                        app.shelves.setMembers(order, of: shelfID)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("shelf.members.done")
                }
            }
        }
        .tint(Theme.accent)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            selected = Set(app.shelves.shelf(id: shelfID)?.bookIDs ?? [])
        }
    }
}
