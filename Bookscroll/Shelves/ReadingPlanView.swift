import SwiftUI

/// The navigation value of a reading plan in the Shelves tab.
struct PlanRoute: Hashable {
    let id: UUID
}

/// The plan's books in the library and which are finished, for its progress. Each book is
/// looked up by id, so a book that has just arrived from an import counts at once (the
/// library list is read again at most every two seconds during an import).
@MainActor
private func planLibrary(_ app: AppModel, plan: ReadingPlan) -> (finished: Set<UUID>, library: Set<UUID>) {
    _ = app.libraryVersion
    let books = plan.bookIDs.compactMap { app.store.book(id: $0) }.filter { !$0.deletionPending }
    return (Set(books.filter { $0.finishedAt != nil }.map(\.id)), Set(books.map(\.id)))
}

/// "Book 3 of 120 · Plato's Republic", "Every book is finished", or "No books yet".
@MainActor
func planProgressText(_ app: AppModel, plan: ReadingPlan) -> String {
    let (finished, library) = planLibrary(app, plan: plan)
    let progress = ReadingPlanStore.progress(of: plan, finished: finished, library: library)
    guard progress.count > 0 else { return String(localized: "No books yet") }
    guard let number = progress.currentNumber, let id = progress.currentID else {
        return String(localized: "Every book is finished \u{00B7} \(progress.count) books")
    }
    let title = app.store.book(id: id)?.title ?? ""
    return String(localized: "Book \(number) of \(progress.count) \u{00B7} \(title)")
}

/// A reading plan in the Shelves tab: its name and where the reader is.
@MainActor
struct ReadingPlanRow: View {
    @Environment(AppModel.self) private var app
    let plan: ReadingPlan

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "books.vertical")
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(plan.name)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                Text(planProgressText(app, plan: plan))
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// The books of one reading plan, numbered, in reading order. The feed reads them one after
/// another (Read in Feed); the first book that is not finished is the one it reads now.
@MainActor
struct ReadingPlanDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("feedMode") private var feedModeRaw = "mix"
    @AppStorage(FeedModeChoice.planIDKey) private var feedPlanID = ""
    @AppStorage(FocusFeed.key) private var focusShelfID = ""
    let planID: UUID
    @State private var isChoosingBooks = false
    @State private var isRenaming = false
    @State private var isConfirmingDelete = false
    @State private var newName = ""

    private var plan: ReadingPlan? { app.readingPlans.plan(id: planID) }

    private var books: [Book] {
        _ = app.libraryVersion
        return (plan?.bookIDs ?? []).compactMap { app.store.book(id: $0) }.filter { !$0.deletionPending }
    }

    private var isFeedShowingPlan: Bool {
        feedModeRaw == FeedModeChoice.planTag && feedPlanID == planID.uuidString && focusShelfID.isEmpty
    }

    var body: some View {
        let books = self.books
        let currentID = books.first(where: { $0.finishedAt == nil })?.id
        List {
            if let plan {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(planProgressText(app, plan: plan))
                            .font(.subheadline)
                            .foregroundStyle(Theme.primaryText)
                        if !books.isEmpty {
                            let finished = books.filter { $0.finishedAt != nil }.count
                            ProgressView(value: Double(finished), total: Double(books.count))
                                .tint(Theme.accent)
                            Text("\(finished) of \(books.count) finished")
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("plan.progress")
                    if let progress = app.planImport {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Adding books: \(progress.done) of \(progress.total)")
                                .font(.subheadline)
                                .foregroundStyle(Theme.primaryText)
                            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                            Text("If Bookscroll closes, the import goes on when you open it again.")
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryText)
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("plan.importProgress")
                    }
                    if let report = plan.importReport, !report.notAdded.isEmpty {
                        NavigationLink {
                            PlanImportReportView(planID: planID)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(report.notAdded.count) of \(report.found) files not added")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.orange)
                                Text("See which files, and why")
                                    .font(.caption)
                                    .foregroundStyle(Theme.secondaryText)
                            }
                            .padding(.vertical, 2)
                        }
                        .accessibilityIdentifier("plan.notAdded")
                    }
                }
                .listRowBackground(Theme.secondaryBackground)
            }
            Section {
                ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                    Button { app.presentJump(bookID: book.id) } label: {
                        PlanBookRow(book: book, number: index + 1, isCurrent: book.id == currentID)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .leading) {
                        if book.finishedAt == nil {
                            Button { app.setFinished(true, bookID: book.id) } label: {
                                Label("Finished", systemImage: "checkmark.circle")
                            }
                            .tint(.green)
                        } else {
                            Button { app.setFinished(false, bookID: book.id) } label: {
                                Label("Not Finished", systemImage: "arrow.uturn.backward.circle")
                            }
                            .tint(.orange)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            app.readingPlans.remove([book.id], from: planID)
                        } label: {
                            Label("Take Out", systemImage: "minus.circle")
                        }
                    }
                    .contextMenu {
                        Button {
                            app.setFinished(book.finishedAt == nil, bookID: book.id)
                        } label: {
                            if book.finishedAt == nil {
                                Label("Mark as Finished", systemImage: "checkmark.circle")
                            } else {
                                Label("Mark as Not Finished", systemImage: "arrow.uturn.backward.circle")
                            }
                        }
                        Button { app.presentJump(bookID: book.id) } label: {
                            Label("Jump to\u{2026}", systemImage: "list.bullet.indent")
                        }
                        Button(role: .destructive) {
                            app.readingPlans.remove([book.id], from: planID)
                        } label: {
                            Label("Take Out of the Plan", systemImage: "minus.circle")
                        }
                    }
                    .accessibilityIdentifier("plan.book")
                }
                .onMove { app.readingPlans.moveBooks(in: planID, fromOffsets: $0, toOffset: $1) }
            } footer: {
                if !books.isEmpty {
                    Text("The feed reads these books one after another. Scrolling past a book's last post marks it finished, and the next book follows in the same feed. Hold and drag a book to change the order; swipe a book to mark it finished or take it out.")
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .listRowBackground(Theme.secondaryBackground)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .overlay {
            if books.isEmpty && app.planImport == nil && plan?.importReport?.notAdded.isEmpty != false {
                ContentUnavailableView {
                    Label("No books in this plan", systemImage: "books.vertical")
                } description: {
                    Text("Add books from your library.")
                        .foregroundStyle(Theme.secondaryText)
                } actions: {
                    Button { isChoosingBooks = true } label: {
                        Text("Add Books").foregroundStyle(Theme.background)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("plan.empty.add")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !books.isEmpty && currentID != nil && !isFeedShowingPlan {
                Button { readInFeed() } label: {
                    Text("Read in Feed")
                        .font(.headline)
                        .foregroundStyle(Theme.background)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Theme.background)
                .accessibilityHint("Reads the plan's books one after another in the feed")
                .accessibilityIdentifier("plan.read")
            }
        }
        .navigationTitle(plan?.name ?? String(localized: "Reading Plan"))
        .navigationBarTitleDisplayMode(.inline)
        .themedNavigationBar()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !books.isEmpty { EditButton() }
                Menu {
                    Button { isChoosingBooks = true } label: {
                        Label("Add or Remove Books\u{2026}", systemImage: "checklist")
                    }
                    Button {
                        newName = plan?.name ?? ""
                        isRenaming = true
                    } label: {
                        Label("Rename\u{2026}", systemImage: "pencil")
                    }
                    Button(role: .destructive) { isConfirmingDelete = true } label: {
                        Label("Delete Plan", systemImage: "trash")
                    }
                } label: {
                    Label("Plan actions", systemImage: "ellipsis.circle")
                }
                .accessibilityIdentifier("plan.actions")
            }
        }
        .sheet(isPresented: $isChoosingBooks) {
            ChooseFeedBooksSheet(
                initial: plan?.bookIDs ?? [],
                onChoose: { ids in app.readingPlans.setBooks(ids, of: planID) },
                purpose: .plan(title: plan?.name ?? String(localized: "Reading Plan"))
            )
            .environment(app)
        }
        .nameSheet(isPresented: $isRenaming, title: String(localized: "Rename Plan"), initial: newName, confirmTitle: String(localized: "Rename"), identifier: "plan.rename") { name in
            app.readingPlans.rename(planID, to: name)
        }
        .confirmationDialog("Delete \u{201C}\(plan?.name ?? "")\u{201D}?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Delete Plan", role: .destructive) {
                app.readingPlans.delete(planID)
                dismiss()
            }
        } message: {
            Text("The books stay in your library, with their places.")
        }
    }

    private func readInFeed() {
        focusShelfID = ""
        feedPlanID = planID.uuidString
        feedModeRaw = FeedModeChoice.planTag
        app.selectedTab = .feed
    }
}

/// The files of the plan's folder import that are not in the plan, each with the reason.
@MainActor
struct PlanImportReportView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let planID: UUID

    var body: some View {
        let report = app.readingPlans.plan(id: planID)?.importReport
        let items = (report?.notAdded ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        List {
            Section {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                        Text(item.reason)
                            .font(.footnote)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("plan.notAdded.item")
                }
            } header: {
                if let report {
                    Text("\(report.notAdded.count) of \(report.found) files not added")
                }
            } footer: {
                Text("Bookscroll reads EPUB, PDF, text, Markdown, HTML and RTF files. When you have a file in one of these formats, add it in the Library tab, then put it in the plan with Add or Remove Books.")
                    .foregroundStyle(Theme.secondaryText)
            }
            .listRowBackground(Theme.secondaryBackground)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("Not Added")
        .navigationBarTitleDisplayMode(.inline)
        .themedNavigationBar()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Clear") {
                    app.readingPlans.setImportReport(nil, of: planID)
                    dismiss()
                }
                .accessibilityHint("Removes this list from the plan")
                .accessibilityIdentifier("plan.notAdded.clear")
            }
        }
    }
}

/// A book of a plan: its number, the book, and whether the feed reads it now.
@MainActor
private struct PlanBookRow: View {
    let book: Book
    let number: Int
    let isCurrent: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("\(number)")
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(isCurrent ? Theme.accent : Theme.secondaryText)
                .frame(minWidth: 28, alignment: .trailing)
            ShelfBookRow(book: book)
            if isCurrent {
                Text("Reading now")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .fixedSize()
            } else if book.finishedAt != nil {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isCurrent ? String(localized: "Reading now") : "")
    }
}
