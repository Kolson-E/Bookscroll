import CoreSpotlight
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
struct BookscrollApp: App {
    private let container: ModelContainer
    @State private var app: AppModel

    init() {
        let container: ModelContainer
        let searchIndex: SearchIndex?
        let stats: ReadingStats
        // Spotlight, widgets and the Live Activity; off for UI tests, which use a throwaway library.
        var platform = true
        #if DEBUG
        if MainThreadWatchdog.isRequested { MainThreadWatchdog.shared.start() }
        if let testContainer = UITestSupport.makeContainerIfRequested() {
            container = testContainer
            searchIndex = try? SearchIndex.inMemory()
            stats = ReadingStats(fileURL: nil)
            platform = false
        } else {
            container = Self.makeContainer()
            searchIndex = try? SearchIndex(url: SearchIndex.defaultURL)
            stats = ReadingStats()
        }
        #else
        container = Self.makeContainer()
        searchIndex = try? SearchIndex(url: SearchIndex.defaultURL)
        stats = ReadingStats()
        #endif
        // Before any import can stage a file (a book opened from Files at launch).
        FileStaging.removeLeftovers()
        // The old index file can be large; deleting it waits, so it never blocks the launch.
        if platform {
            Task.detached(priority: .background) { SearchIndex.removeOlderFiles() }
        }
        self.container = container
        let app = AppModel(container: container, searchIndex: searchIndex, stats: stats, platform: platform)
        AppModel.current = app
        _app = State(initialValue: app)
    }

    private static func makeContainer() -> ModelContainer {
        // SwiftData stores the library in Application Support, which does not exist on first launch.
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        // Space left by deleted books goes back to the phone (see `LibraryCompactor`).
        LibraryCompactor.compactBeforeOpening(storeURL: LibraryContainer.defaultStoreURL)
        do {
            return try LibraryContainer.make()
        } catch {
            fatalError("The Bookscroll library could not be opened: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .onOpenURL { url in app.handleOpenURL(url) }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    if let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
                        app.openSpotlightItem(id)
                    }
                }
        }
        .modelContainer(container)
    }
}

@MainActor
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var isDropTargeted = false
    @Environment(\.colorScheme) private var colorScheme

    /// The text colour of the theme, for the tab icons.
    private var tabIconColor: UIColor {
        UIColor(Theme.primaryText).resolvedColor(with: UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light))
    }

    var body: some View {
        @Bindable var app = app
        let settings = AppSettings.shared
        // Read here, so a change of the icons' space draws the tabs again.
        let tabIconSpace = TabIconLayout.shared.topSpace
        TabView(selection: $app.selectedTab) {
            FeedView()
                .themedTabBar()
                .tabItem { TabBarIcon.feed.label(color: tabIconColor, space: tabIconSpace) }
                .tag(AppModel.Tab.feed)
            LibraryView()
                .themedTabBar()
                .tabItem { TabBarIcon.library.label(color: tabIconColor, space: tabIconSpace) }
                .tag(AppModel.Tab.library)
            ShelvesView()
                .themedTabBar()
                .tabItem { TabBarIcon.shelves.label(color: tabIconColor, space: tabIconSpace) }
                .tag(AppModel.Tab.shelves)
            SavedView()
                .themedTabBar()
                .tabItem { TabBarIcon.saved.label(color: tabIconColor, space: tabIconSpace) }
                .tag(AppModel.Tab.saved)
            SettingsView()
                .themedTabBar()
                .tabItem { TabBarIcon.settings.label(color: tabIconColor, space: tabIconSpace) }
                .tag(AppModel.Tab.settings)
        }
        .background {
            TabBarStyle(icons: TabBarIcon.all, color: UIColor(Theme.primaryText), space: tabIconSpace)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .watchdogReadout()
        .feedProbeReadout()
        .tint(Theme.accent)
        .preferredColorScheme(settings.theme.colorScheme)
        .fileImporter(
            isPresented: $app.isImporterPresented,
            // A folder imports the books inside it.
            allowedContentTypes: BookFormat.acceptedTypes + [.folder],
            allowsMultipleSelection: true
        ) { result in
            app.handleImporterResult(result)
        }
        .sheet(isPresented: $app.isFinderPresented) {
            FindBooksView()
                .environment(app)
        }
        .sheet(isPresented: $app.isReadingListPresented) {
            ReadingListView()
                .environment(app)
        }
        .sheet(item: $app.readerRequest) { request in
            ContextReaderView(model: request.model)
                .environment(app)
        }
        .sheet(item: $app.jumpRequest) { request in
            JumpSheet(bookID: request.bookID)
                .environment(app)
        }
        .sheet(item: $app.lookUpPost) { post in
            LookUpSheet(post: post)
        }
        .sheet(item: $app.shareCardRequest) { request in
            ShareCardSheet(content: request.content)
        }
        .sheet(item: $app.shareRequest) { request in
            ActivityView(items: request.items)
                .presentationDetents([.medium, .large])
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { app.errorMessage != nil },
                set: { if !$0 { app.errorMessage = nil } }
            ),
            actions: { Button("OK", role: .cancel) {} },
            message: { Text(app.errorMessage ?? "") }
        )
        // Its own view: two alerts on one view would hide each other.
        .background { Color.clear.conversionPrompts() }
        .onDrop(of: BookFormat.acceptedTypes, delegate: BookDropDelegate(isTargeted: $isDropTargeted) { providers in
            Task {
                let urls = await DroppedFiles.copy(from: providers)
                if !urls.isEmpty { app.importFiles(urls) }
            }
        })
        .overlay {
            if isDropTargeted {
                DropOverlay()
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                app.sceneDidBecomeActive()
            } else {
                app.sceneDidLeaveForeground(toBackground: phase == .background)
            }
        }
    }
}

private extension View {
    /// X's tab bar: solid in the theme's background (black on Night, white on Light) with a
    /// hairline on top, not iOS's grey blur. SwiftUI reads the tab bar's background from each
    /// tab's own view, so every tab sets it.
    func themedTabBar() -> some View {
        toolbarBackground(Theme.background, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
    }
}
