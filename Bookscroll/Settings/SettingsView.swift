import SwiftUI

@MainActor
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var storageTotal = ""
    @AppStorage("postStyle") private var styleRaw = PostStyle.paragraph.rawValue
    @State private var openChoice: SettingChoice?
    @AppStorage(ConversionChoice.key) private var conversionRaw = ConversionChoice.ask.rawValue
    @State private var isConverting = false

    /// The settings that open a list of choices.
    enum SettingChoice: String, Identifiable, Hashable {
        case density
        case postFont
        case postStyle
        case wordLimit
        case storage
        case folderSync
        case backup
        case conversion

        var id: Self { self }
    }

    var body: some View {
        @Bindable var settings = AppSettings.shared
        NavigationStack {
            Form {
                Section {
                    Text("Theme").foregroundStyle(Theme.primaryText)
                    ForEach(AppTheme.allCases) { theme in
                        CheckRow(title: theme.title, isSelected: settings.theme == theme, swatch: Theme.swatch(theme)) {
                            settings.theme = theme
                        }
                    }
                    if settings.theme.hasBrightness {
                        ThemeBrightnessRow(theme: settings.theme)
                    }
                    AccentPicker(selection: $settings.accent)
                    ChoiceRow(title: "Density", value: settings.density.title) { openChoice = .density }
                } header: {
                    SectionHeader("Appearance")
                } footer: {
                    Text("Brightness moves the theme from its darkest to its lightest shade. Each theme keeps its own brightness. Text, accent and highlight colours change with it so that they stay readable.")
                        .foregroundStyle(Theme.secondaryText)
                }
                .listRowBackground(Theme.secondaryBackground)

                Section {
                    ChoiceRow(title: "Post font", value: settings.postTypeface.title) { openChoice = .postFont }
                    PostTextSizeRow(size: $settings.postTextSize)
                    ChoiceRow(title: "Post style", value: PostStyle(rawValue: styleRaw)?.title ?? styleRaw) { openChoice = .postStyle }
                    ChoiceRow(title: "Maximum words per post", value: settings.wordLimit.title) { openChoice = .wordLimit }
                        .accessibilityIdentifier("settings.wordLimit")
                    Toggle("Focus mode", isOn: $settings.focusMode)
                        .tint(Theme.switchTint)
                        .accessibilityIdentifier("settings.focusMode")
                    Toggle("Show title and author", isOn: $settings.showsTitleAndAuthor)
                        .tint(Theme.switchTint)
                        .accessibilityIdentifier("settings.showsTitleAndAuthor")
                    Toggle("Double-tap to bookmark", isOn: $settings.doubleTapToBookmark)
                        .tint(Theme.switchTint)
                    Toggle("Scroll back through the book", isOn: $settings.scrollBackInOneBook)
                        .tint(Theme.switchTint)
                        .accessibilityIdentifier("settings.scrollBack")
                    Toggle("Scroll up to read on", isOn: $settings.scrollsUpward)
                        .tint(Theme.switchTint)
                        .accessibilityIdentifier("settings.scrollsUpward")
                } header: {
                    SectionHeader("Posts")
                } footer: {
                    Text("Maximum words per post: a longer paragraph continues in the next post (1/2, 2/2), cut between sentences. Auto (the default) picks, for each book, the smallest limit that fits 95% of its paragraphs in one post (at least 40 words). No limit keeps every paragraph whole in one post. Focus mode shows only the text of each post. Show title and author: off keeps the avatar, the chapter line and the buttons, without the book's name above each post. Post text size is in points: type a number or use \u{2212} and +, in steps of 0.5. The default, 16.5, and the line spacing match the X iPhone app. The accessibility text sizes in iOS Settings still make posts larger. Read in context uses the same font and size as the feed. A post shows “Show more” only when its text would fill more than half of the screen. Scroll back through the book: in One book mode, scroll up past where you started to read earlier posts, back to the start of the book. Your place stays at the furthest post you read. Scroll up to read on: the feed runs the other way, so the next post comes in above and you swipe down to move on. Off (the default), the next post is below, as on X.")
                        .foregroundStyle(Theme.secondaryText)
                }
                .listRowBackground(Theme.secondaryBackground)

                Section {
                    ChoiceRow(title: "Synced folder", value: app.folderSync.folderName ?? "Off") { openChoice = .folderSync }
                        .accessibilityIdentifier("settings.folderSync")
                    ChoiceRow(title: "Storage", value: storageTotal) { openChoice = .storage }
                        .accessibilityIdentifier("settings.storage")
                    ChoiceRow(title: "Back Up and Restore", value: "") { openChoice = .backup }
                        .accessibilityIdentifier("settings.backup")
                } header: {
                    SectionHeader("Library")
                }
                .listRowBackground(Theme.secondaryBackground)

                Section {
                    ChoiceRow(title: "Kindle and Word files", value: ConversionChoice(rawValue: conversionRaw)?.title ?? "") { openChoice = .conversion }
                        .accessibilityIdentifier("settings.conversion")
                    Button {
                        isConverting = true
                    } label: {
                        Text("Convert Files to EPUB\u{2026}")
                    }
                    .accessibilityIdentifier("settings.convert")
                } header: {
                    SectionHeader("EPUB Conversion")
                } footer: {
                    Text("Bookscroll reads Kindle (MOBI, AZW, AZW3), Word (DOCX), OpenDocument (ODT), FictionBook (FB2) and RTFD files by converting them to EPUB when you import them. Kindle and Word files sets whether it asks first. Convert Files to EPUB converts any of these, and RTF, HTML, Markdown, text and PDF files, and lets you save, share or add the EPUBs. Your files stay as they are. Kindle books with DRM cannot be converted.")
                        .foregroundStyle(Theme.secondaryText)
                }
                .listRowBackground(Theme.secondaryBackground)

                Section {
                    Toggle("Reading on the Lock Screen", isOn: $settings.liveActivity)
                        .tint(Theme.switchTint)
                        .accessibilityIdentifier("settings.liveActivity")
                } header: {
                    SectionHeader("Lock Screen")
                } footer: {
                    Text("While you read, the book, how far you are and today\u{2019}s reading time show on the Lock Screen and in the Dynamic Island. When you leave the app they stay for an hour; tap to continue. Add the Current Book widget to the Lock Screen or Home Screen for the same at any time.")
                        .foregroundStyle(Theme.secondaryText)
                }
                .listRowBackground(Theme.secondaryBackground)

                Section {
                    HStack {
                        Text("Version").foregroundStyle(Theme.primaryText)
                        Spacer(minLength: 8)
                        Text(Self.version).foregroundStyle(Theme.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                } header: {
                    SectionHeader("About")
                } footer: {
                    Text("Bookscroll works fully offline. It has no account, no analytics and makes no network calls.")
                        .foregroundStyle(Theme.secondaryText)
                }
                .listRowBackground(Theme.secondaryBackground)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .themedNavigationBar()
            .navigationDestination(item: $openChoice) { choice in
                choiceList(choice)
            }
            .convertToEPUBSheet(isPresented: $isConverting)
            .task(id: app.libraryVersion) {
                storageTotal = StorageReport.format(await app.storageReport().total)
            }
        }
    }

    @ViewBuilder
    private func choiceList(_ choice: SettingChoice) -> some View {
        @Bindable var settings = AppSettings.shared
        switch choice {
        case .density:
            ChoiceList(title: "Density", selection: $settings.density, choices: Density.allCases) { $0.title }
        case .postFont:
            ChoiceList(title: "Post font", selection: $settings.postTypeface, choices: Typeface.allCases, font: { $0.font(.body) }) { $0.title }
        case .postStyle:
            ChoiceList(title: "Post style", selection: $styleRaw, choices: PostStyle.allCases.map(\.rawValue)) {
                PostStyle(rawValue: $0)?.title ?? $0
            }
        case .wordLimit:
            ChoiceList(
                title: "Maximum words per post",
                selection: $settings.wordLimit,
                choices: WordLimit.choices,
                footer: "No limit keeps every paragraph whole. Auto picks, for each book, the smallest limit that fits 95% of its paragraphs in one post."
            ) { $0.title }
        case .storage:
            StorageView()
        case .folderSync:
            FolderSyncView()
        case .backup:
            BackupView()
        case .conversion:
            ChoiceList(
                title: "Kindle and Word files",
                selection: $conversionRaw,
                choices: ConversionChoice.allCases.map(\.rawValue),
                footer: "When you import Kindle, Word, OpenDocument, FictionBook or RTFD files. Ask Each Time shows a pop-up. Always Convert converts them to EPUB and imports the EPUBs. Never Convert leaves them out."
            ) { ConversionChoice(rawValue: $0)?.title ?? $0 }
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }
}

/// The seven accent swatches. Each swatch is a button with its colour name for VoiceOver.
@MainActor
private struct AccentPicker: View {
    @Binding var selection: AccentChoice
    @ScaledMetric(relativeTo: .body) private var swatch: CGFloat = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Accent colour")
            HStack(spacing: 0) {
                ForEach(AccentChoice.allCases) { choice in
                    Button {
                        selection = choice
                    } label: {
                        Circle()
                            .fill(Theme.accent(choice))
                            .frame(width: min(swatch, 44), height: min(swatch, 44))
                            .overlay {
                                if choice == selection {
                                    Image(systemName: "checkmark")
                                        .font(.footnote.weight(.bold))
                                        .foregroundStyle(Theme.background)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.title)
                    .accessibilityAddTraits(choice == selection ? [.isSelected] : [])
                    .accessibilityIdentifier("accent.\(choice.rawValue)")
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Accent colour")
    }
}

/// A section header in the theme's secondary text colour (the system grey is too light on
/// the sepia rows).
@MainActor
struct SectionHeader: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .foregroundStyle(Theme.secondaryText)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row that is one choice of a list, with a checkmark when selected. A font choice shows
/// its name in that font; a theme choice shows a swatch of the theme.
@MainActor
private struct CheckRow: View {
    let title: String
    let isSelected: Bool
    var font: Font? = nil
    var swatch: (background: Color, text: Color)? = nil
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var swatchSize: CGFloat = 28

    var body: some View {
        Button(action: action) {
            HStack {
                if let swatch {
                    Text(verbatim: "Aa")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(swatch.text)
                        .frame(width: swatchSize, height: swatchSize)
                        .background(swatch.background, in: Circle())
                        .overlay(Circle().stroke(Theme.separator, lineWidth: 1))
                        .accessibilityHidden(true)
                }
                Text(title).font(font).foregroundStyle(Theme.primaryText)
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// A setting with a few choices: the title and the current choice in the row. A tap opens
/// the list of choices. The row and its chevron are drawn here, not by the system menu or
/// navigation link, so they follow Dynamic Type, wrap at large text sizes and use the theme's
/// colours.
@MainActor
struct ChoiceRow: View {
    let title: LocalizedStringKey
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                // Title and value share the line when they fit; at large text sizes they stack.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(title).foregroundStyle(Theme.primaryText)
                        Spacer(minLength: 8)
                        Text(value).foregroundStyle(Theme.secondaryText)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).foregroundStyle(Theme.primaryText)
                        Text(value).foregroundStyle(Theme.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .imageScale(.small)
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityAddTraits(.isButton)
    }
}

/// The choices of one setting, with a checkmark on the current one.
@MainActor
struct ChoiceList<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let choices: [Value]
    var footer: LocalizedStringKey?
    /// Shows each choice in its own font (font choices).
    var font: ((Value) -> Font)? = nil
    let label: (Value) -> String

    var body: some View {
        List {
            Section {
                ForEach(choices, id: \.self) { choice in
                    CheckRow(title: label(choice), isSelected: choice == selection, font: font?(choice)) {
                        selection = choice
                    }
                    .frame(minHeight: 44)
                }
            } footer: {
                if let footer {
                    Text(footer).foregroundStyle(Theme.secondaryText)
                }
            }
            .listRowBackground(Theme.secondaryBackground)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .themedNavigationBar()
    }
}

/// The brightness of the current theme, from its darkest shade (0%) to its lightest (100%).
/// Each theme keeps its own value; Reset goes back to the theme's default.
@MainActor
struct ThemeBrightnessRow: View {
    let theme: AppTheme

    var body: some View {
        let settings = AppSettings.shared
        let brightness = Binding(
            get: { settings.brightness(for: theme) },
            set: { settings.setBrightness($0, for: theme) }
        )
        let isDefault = abs(brightness.wrappedValue - theme.defaultBrightness) < 0.005
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Brightness").foregroundStyle(Theme.primaryText)
                Spacer(minLength: 8)
                Text(brightness.wrappedValue, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondaryText)
                if !isDefault {
                    Button("Reset") { settings.resetBrightness(for: theme) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Theme.accent)
                        .accessibilityHint("Goes back to the theme's usual brightness")
                        .accessibilityIdentifier("settings.themeBrightness.reset")
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "sun.min")
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityHidden(true)
                Slider(value: brightness, in: 0...1)
                    .accessibilityLabel("\(theme.title) brightness")
                    .accessibilityValue(Text(brightness.wrappedValue, format: .percent.precision(.fractionLength(0))))
                    .accessibilityIdentifier("settings.themeBrightness")
                Image(systemName: "sun.max")
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Post text size: type a number (rounded to the nearest 0.5 when you finish) or step by 0.5.
@MainActor
struct PostTextSizeRow: View {
    @Binding var size: Double
    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("Post text size")
                .foregroundStyle(Theme.primaryText)
            Spacer(minLength: 8)
            TextField("Size", text: $text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(minWidth: 44, maxWidth: 64)
                .focused($editing)
                .accessibilityLabel("Post text size in points")
                .accessibilityIdentifier("settings.postTextSize")
                .onChange(of: text) { _, typed in
                    if editing, let value = PostTextSize.parse(typed) { size = value }
                }
                .onChange(of: editing) { _, isEditing in
                    if !isEditing { text = PostTextSize.format(size) }
                }
                .onSubmit { editing = false }
            Text("pt")
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
            Stepper(
                "Post text size",
                value: Binding(get: { size }, set: { size = PostTextSize.clamped($0) }),
                in: PostTextSize.range,
                step: PostTextSize.step
            )
            .labelsHidden()
            .accessibilityValue("\(PostTextSize.format(size)) points")
            .accessibilityIdentifier("settings.postTextSize.stepper")
        }
        .onAppear { text = PostTextSize.format(size) }
        .onChange(of: size) { _, newSize in
            // The stepper changed the size: show it. Typing that already reads as this size stays.
            if PostTextSize.parse(text) != newSize { text = PostTextSize.format(newSize) }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { editing = false }
            }
        }
    }
}
