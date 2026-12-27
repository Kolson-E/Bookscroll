import SwiftUI
import UIKit

/// sRGB values of the theme colours that carry text. `PaletteTests` checks their contrast.
enum PaletteHex {
    static let lightBackground: UInt32 = 0xFFFFFF
    static let lightSecondaryBackground: UInt32 = 0xF7F9F9
    static let lightPrimary: UInt32 = 0x0F1419
    /// X's light grey.
    static let lightSecondary: UInt32 = 0x536471
    static let lightHighlight: UInt32 = 0xFDE8D9
    /// Background of the reader's own highlights (a marker pen).
    static let lightMarker: UInt32 = 0xFFF0A8
    /// Bookmark highlights (yellow uses the marker colour).
    static let lightRedMarker: UInt32 = 0xFFD9D9
    static let lightBlueMarker: UInt32 = 0xD6E9FF
    /// Bookmark icons.
    static let lightYellowIcon: UInt32 = 0xA87800
    static let lightRedIcon: UInt32 = 0xD0021B
    static let lightBlueIcon: UInt32 = 0x1A73C8

    static let darkBackground: UInt32 = 0x000000
    static let darkSecondaryBackground: UInt32 = 0x16181C
    static let darkPrimary: UInt32 = 0xE7E9EA
    /// A little lighter than X's dark grey (0x71767B, 4.6:1), for margin.
    static let darkSecondary: UInt32 = 0x7E858B
    static let darkHighlight: UInt32 = 0x452912
    static let darkMarker: UInt32 = 0x4A3D00
    static let darkRedMarker: UInt32 = 0x5A1B1F
    static let darkBlueMarker: UInt32 = 0x13324F
    static let darkYellowIcon: UInt32 = 0xFFD400
    static let darkRedIcon: UInt32 = 0xF4212E
    static let darkBlueIcon: UInt32 = 0x1D9BF0

    static let sepiaBackground: UInt32 = 0xF8F0E0
    static let sepiaSecondaryBackground: UInt32 = 0xF1E6CF
    static let sepiaPrimary: UInt32 = 0x3D2E1F
    static let sepiaSecondary: UInt32 = 0x6B5A45
    static let sepiaHighlight: UInt32 = 0xEEDCB8
    static let sepiaMarker: UInt32 = 0xF0D98A
    static let sepiaRedMarker: UInt32 = 0xF0C8BC
    static let sepiaBlueMarker: UInt32 = 0xCCDDE6
    static let sepiaYellowIcon: UInt32 = 0x946A00
    static let sepiaRedIcon: UInt32 = 0xB3261E
    static let sepiaBlueIcon: UInt32 = 0x1E64A8

    /// The colour `t` of the way from `a` to `b`, channel by channel (0 is `a`, 1 is `b`).
    static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        let t = t.isFinite ? min(max(t, 0), 1) : 0
        var result: UInt32 = 0
        for shift: UInt32 in [16, 8, 0] {
            let x = Double((a >> shift) & 0xFF), y = Double((b >> shift) & 0xFF)
            result |= UInt32((x + (y - x) * t).rounded()) << shift
        }
        return result
    }

    /// `color`, moved towards `end` in steps of 2% until it reaches `target` contrast on every
    /// colour of `backgrounds`. Unchanged when it already does; `end` when nothing earlier does.
    static func readable(_ color: UInt32, on backgrounds: [UInt32], target: Double, toward end: UInt32) -> UInt32 {
        for step in 0...50 {
            let candidate = mix(color, end, Double(step) / 50)
            if backgrounds.allSatisfy({ contrast(candidate, $0) >= target }) { return candidate }
        }
        return end
    }

    /// WCAG 2 contrast ratio of two sRGB colours.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ hex: UInt32) -> Double {
            func channel(_ shift: UInt32) -> Double {
                let value = Double((hex >> shift) & 0xFF) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

/// Colours of the current theme at its brightness (Settings > Theme). System follows the
/// device: Light by day, Night by night. Every text colour reaches its contrast target (see
/// `ThemePalette.readable()`). Reading `AppSettings.shared` inside a view body makes the view
/// update when the theme or brightness changes.
@MainActor
enum Theme {
    private static var cache: (theme: AppTheme, brightness: Double, palette: ThemePalette)?
    private static let systemLight = AppTheme.light.palette(brightness: AppTheme.light.defaultBrightness)
    private static let systemDark = AppTheme.night.palette(brightness: AppTheme.night.defaultBrightness)

    /// The current palette; nil for System, whose colours change with the device.
    static var palette: ThemePalette? {
        let settings = AppSettings.shared
        let theme = settings.theme
        guard theme.hasBrightness else { return nil }
        let brightness = settings.brightness(for: theme)
        if let cache, cache.theme == theme, cache.brightness == brightness { return cache.palette }
        let palette = theme.palette(brightness: brightness)
        cache = (theme, brightness, palette)
        return palette
    }

    private static func color(_ value: (ThemePalette) -> UInt32) -> Color {
        if let palette { return Color(uiColor: UIColor(hex: value(palette))) }
        let (light, dark) = (value(systemLight), value(systemDark))
        return Color(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    static var background: Color { color(\.background) }
    /// Grouped rows (Settings) and cards.
    static var secondaryBackground: Color { color(\.secondaryBackground) }
    static var primaryText: Color { color(\.primary) }
    static var secondaryText: Color { color(\.secondary) }
    static var separator: Color { color(\.separator) }
    /// Background of the tapped post in the reader. Opaque, so text on it keeps full contrast.
    static var highlight: Color { color(\.highlight) }
    /// Background of the reader's own highlights. Opaque; primary text keeps 7:1 or more.
    static var marker: Color { color(\.marker) }
    static var accent: Color { accent(AppSettings.shared.accent) }
    /// The shade of `choice` that reads as text on the current background.
    static func accent(_ choice: AccentChoice) -> Color { color { $0.accent(choice) } }
    /// The colour of a switch that is on. A switch's knob is white, so with the White accent
    /// switches keep iOS's green; with any other accent they use the accent.
    static var switchTint: Color {
        AppSettings.shared.accent == .white ? Color(uiColor: .systemGreen) : accent
    }

    /// Text background of a bookmark in `color`; nil for a bookmark without a highlight.
    static func bookmarkHighlight(_ color: MarkColor) -> Color? {
        switch color {
        case .noHighlight: return nil
        case .yellow: return marker
        case .red: return self.color(\.redMarker)
        case .blue: return self.color(\.blueMarker)
        }
    }

    /// Colour of a bookmark icon or colour dot. A bookmark without a highlight uses the accent.
    static func bookmarkIcon(_ color: MarkColor) -> Color {
        switch color {
        case .noHighlight: return accent
        case .yellow: return self.color(\.yellowIcon)
        case .red: return self.color(\.redIcon)
        case .blue: return self.color(\.blueIcon)
        }
    }

    /// A small preview of `theme` at its stored brightness: background and text colours.
    static func swatch(_ theme: AppTheme) -> (background: Color, text: Color) {
        guard theme.hasBrightness else {
            func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
                Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
            }
            return (dynamic(systemLight.background, systemDark.background), dynamic(systemLight.primary, systemDark.primary))
        }
        let palette = theme.palette(brightness: AppSettings.shared.brightness(for: theme))
        return (Color(uiColor: UIColor(hex: palette.background)), Color(uiColor: UIColor(hex: palette.primary)))
    }
}

@MainActor
extension View {
    /// Solid navigation bar in the theme's background colour (the default material looks
    /// grey on sepia).
    func themedNavigationBar() -> some View {
        toolbarBackground(Theme.background, for: .navigationBar)
    }
}

/// A one-point line in the theme's separator colour (X uses hairlines between posts).
@MainActor
/// One book mode: the faint bar on top of the post where the reader was when they left: the
/// separator's colour, 4 pt tall, so it stands out from the one-pixel separator under every post.
struct ResumeLine: View {
    var body: some View {
        Theme.separator
            .frame(height: 4)
            .accessibilityHidden(true)
    }
}

/// X's separator: a hairline, one pixel of the screen (1/3 pt on most iPhones).
struct ThemedDivider: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Theme.separator
            .frame(height: 1 / max(displayScale, 1))
            .accessibilityHidden(true)
    }
}

/// Stable colour per book (FNV-1a hash of title and author; Swift's hashValue is randomized per launch).
enum BookColor {
    static func hue(for seed: String) -> Double {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return Double(hash % 360) / 360
    }

    /// Dark enough for white text at 4.5:1 or more for every hue (yellow is the worst case).
    static func color(title: String, author: String) -> Color {
        Color(hue: hue(for: title + "|" + author), saturation: 0.6, brightness: 0.45)
    }
}

@MainActor
struct AvatarView: View {
    let title: String
    let author: String
    let size: CGFloat
    /// The letter follows Dynamic Type through this style; `size` should be a @ScaledMetric.
    var textStyle: Font.TextStyle = .title2
    /// The book, to show its cover or the reader's photo. Nil shows the initial.
    var bookID: UUID? = nil
    /// An image to show instead of looking one up.
    var image: UIImage? = nil
    /// Reads the cover at once (share cards draw off screen in one pass, with no later redraw).
    var loadsSynchronously = false

    @State private var loaded: (id: UUID, image: UIImage)?

    private var cache: CoverCache { CoverCache.shared }

    private var shownImage: UIImage? {
        if let image { return image }
        guard let bookID else { return nil }
        if let cached = cache.cachedImage(for: bookID) { return cached }
        if let loaded, loaded.id == bookID, !cache.hasNoImage(bookID) { return loaded.image }
        return loadsSynchronously ? cache.imageNow(for: bookID) : nil
    }

    var body: some View {
        Group {
            if let shownImage {
                // A cover is taller than wide; the circle shows its top centre, where titles are.
                Image(uiImage: shownImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size, alignment: .top)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Theme.separator, lineWidth: 0.5))
            } else {
                Circle()
                    .fill(BookColor.color(title: title, author: author))
                    .frame(width: size, height: size)
                    .overlay {
                        Text(initial)
                            .font(.system(textStyle, design: .serif).weight(.bold))
                            .foregroundStyle(.white)
                            .minimumScaleFactor(0.5)
                            .lineLimit(1)
                            .padding(size * 0.12)
                    }
            }
        }
        // The file is read and decoded off the main thread (`CoverCache.load`).
        .task(id: loadKey) {
            guard image == nil, !loadsSynchronously, let bookID, cache.cachedImage(for: bookID) == nil, !cache.hasNoImage(bookID) else { return }
            if let image = await cache.load(bookID) { loaded = (bookID, image) }
        }
    }

    private var loadKey: String {
        "\(bookID?.uuidString ?? "")|\(cache.version)"
    }

    private var initial: String {
        if let first = title.first(where: { $0.isLetter || $0.isNumber }) {
            return String(first).uppercased()
        }
        return "?"
    }
}

/// Chapter row above a thread in One book mode. At the start of a chapter it says so in the
/// accent colour.
@MainActor
struct ChapterHeaderRow: View {
    let title: String
    var isStart = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isStart ? "book.pages" : "text.book.closed")
                .imageScale(.small)
            Text(isStart ? "New chapter \u{00B7} \(title)" : title)
                .font(.footnote.weight(.semibold))
            Spacer(minLength: 0)
        }
        .foregroundStyle(isStart ? Theme.accent : Theme.secondaryText)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isStart ? "Chapter: \(title). New chapter begins." : "Chapter: \(title)")
        .accessibilityAddTraits(.isHeader)
    }
}

/// Plan mode: above the first post of the plan's next book.
struct NextBookHeaderRow: View {
    let title: String
    let author: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "books.vertical")
                .imageScale(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Next in your reading plan")
                    .font(.footnote.weight(.semibold))
                Text(author.isEmpty ? title : "\(title) \u{00B7} \(author)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.accent)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Next in your reading plan: \(title), by \(author)")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("post.nextBook")
    }
}

/// What a post can do. Built by `AppModel.actions(for:)`.
struct PostActions {
    /// The book's current Mix weight, to tick the right menu item.
    var bookFeedWeight: Double = 1
    /// Adds a bookmark (no highlight), or removes the post's bookmarks.
    var bookmark: () -> Void
    /// Adds a bookmark (no highlight) when the post has none (double tap).
    var addBookmark: () -> Void = {}
    /// Gives the post's bookmark a colour, bookmarking it first when needed.
    var setBookmarkColor: (_ color: MarkColor) -> Void = { _ in }
    var open: () -> Void
    var shareText: () -> Void
    var shareImage: () -> Void
    var copy: (_ withCitation: Bool) -> Void
    var hideFromMix: () -> Void = {}
    var snooze: (_ days: Int) -> Void = { _ in }
    var setWeight: (_ weight: Double) -> Void = { _ in }
    var peek: () -> PeekContent? = { nil }
    var lookUp: () -> Void = {}
    var continueHere: () -> Void = {}
    /// Highlights the whole post, or removes the highlights in it.
    var highlight: () -> Void = {}
}

/// Single tap opens the reader. With double-tap to bookmark on, a double tap bookmarks the post
/// and the single tap waits for the double tap to fail.
@MainActor
private struct PostTapGestures: ViewModifier {
    let doubleTapEnabled: Bool
    let onSingle: () -> Void
    let onDouble: () -> Void

    func body(content: Content) -> some View {
        if doubleTapEnabled {
            content
                .onTapGesture(count: 2, perform: onDouble)
                .onTapGesture(perform: onSingle)
        } else {
            content.onTapGesture(perform: onSingle)
        }
    }
}

/// One timeline post in X's layout: avatar, bold title with the author in grey, chapter and
/// progress, and the text. Bookmark, read in context, share and "⋯" sit in one row at the top
/// right, so there is no action bar under the text and nothing under the avatar. A bookmark with a
/// colour highlights the text in it. Focus mode shows the text only.
@MainActor
struct PostRow: View {
    let post: FeedPost
    /// Colour of the post's bookmark; nil when the post has no bookmark.
    let bookmarkColor: MarkColor?
    /// The reader's highlights inside this post, as UTF-16 ranges of the post text.
    var highlights: [NSRange] = []
    /// Coloured bookmarks inside this post, as UTF-16 ranges of the post text.
    var bookmarkHighlights: [MarkerRange] = []
    let actions: PostActions
    /// One book mode: a faint bar on top marks where the reader was when they left.
    var showsResumeLine = false
    /// Settings › "Scroll up to read on": the feed runs upward, so the post's parts go the
    /// other way round: the separator on top, the chapter line and "you were here" under it
    /// (they sit between this post and the one before it, which is now below).
    var upward = false

    private var isBookmarked: Bool { bookmarkColor != nil }

    @State private var expanded = false
    /// Posts opened with "Show more": they stay open when the reader scrolls away and back.
    /// A row built again closed would change its height above the reader.
    private static var expandedIDs: Set<String> = []
    private var isExpanded: Bool { expanded || Self.expandedIDs.contains(post.id) }
    /// Width of the post text, for counting its lines (`PostTextMeasure`). It starts with the
    /// width of the last post: a row must have its full height, with "Show more", in its first
    /// layout. When the row found its width only after it appeared, a long post that came in
    /// at the top while scrolling up grew by a line on screen and pushed the feed down.
    @State private var textWidth: CGFloat = PostTextMeasure.lastWidth
    @State private var bookmarkBurst = false
    /// The bubble of bookmark colours beside the bookmark button.
    @State private var showsColorBubble = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var comfortableAvatar: CGFloat = 40
    @ScaledMetric(relativeTo: .body) private var compactAvatar: CGFloat = 32

    private var settings: AppSettings { AppSettings.shared }
    private var isCompact: Bool { settings.density == .compact }
    private var focusMode: Bool { settings.focusMode }
    /// Grows with Dynamic Type but stops at 56 pt, so large text keeps a wide text column.
    private var avatarSize: CGFloat { min(isCompact ? compactAvatar : comfortableAvatar, 56) }
    private var horizontalPadding: CGFloat { isCompact ? 12 : 16 }
    private var topPadding: CGFloat { isCompact ? 8 : 12 }
    /// "Show more" appears when the text would fill more than this share of the screen height.
    /// The limit is screen space, not lines: a larger text size shows fewer lines.
    private static let collapsedScreenShare: CGFloat = 0.5
    /// Width of each button in the top-right row. Narrower than 44 pt so the four icons sit
    /// close together; each target is still 44 pt tall.
    private static let rowButtonWidth: CGFloat = 30
    /// The row reaches this far past the post's padding, so the last icon lines up with the edge.
    private static let rowOutset: CGFloat = 8
    /// Room kept free at the right of the title line for the four buttons.
    private static let topTrailingInset: CGFloat = rowButtonWidth * 4 - rowOutset + 4
    /// The colour bubble closes by itself after this many seconds.
    /// The colour bubble closes by itself after this time. UI tests on a slow runner get
    /// longer, so a test's tap outside the bubble is not raced by this timer.
    private static let bubbleSeconds: UInt64 =
        ProcessInfo.processInfo.arguments.contains("-UITestInMemoryStore") ? 30 : 5

    /// The text has more lines than the collapsed post shows. The lines are counted once per
    /// text, width and font (`PostTextMeasure`), instead of laying out a hidden full copy.
    private var isTruncated: Bool {
        guard !isExpanded, textWidth > 0 else { return false }
        let font = settings.postTypeface.uiFont(size: textSize)
        return PostTextMeasure.lineCount(post.segment.text, font: font, width: textWidth) > collapsedLineLimit
    }

    /// Post text size from Settings, in points. The title and author use it too, as on X.
    /// The accessibility text sizes (Larger Accessibility Sizes) still enlarge it.
    private var textSize: CGFloat {
        PostTextSize.points(settings.postTextSize, dynamicTypeSize: dynamicTypeSize)
    }

    /// Lines shown before "Show more": as many as fit in `collapsedScreenShare` of the screen.
    private var collapsedLineLimit: Int {
        let lineHeight = PostTextSize.lineHeight(for: textSize)
        return max(3, Int(UIScreen.main.bounds.height * Self.collapsedScreenShare / lineHeight))
    }

    private var textFont: Font { settings.postTypeface.font(size: textSize) }

    /// The chapter and progress line, at X's 13:15 ratio to the text.
    private var smallFont: Font { .system(size: textSize * 13 / 15) }

    /// Extra space between lines so lines are 1.25 times the text size, as in the X app.
    private var textLineSpacing: CGFloat {
        let natural = settings.postTypeface.uiFont(size: textSize).lineHeight
        return max(0, PostTextSize.lineHeight(for: textSize) - natural)
    }

    var body: some View {
        let _ = FeedBuildCount.row()
        VStack(spacing: 0) {
            if upward {
                ThemedDivider()
                content
                if let header = post.chapterHeader {
                    ThemedDivider()
                    ChapterHeaderRow(title: header, isStart: post.startsChapter)
                }
                if post.startsBook {
                    ThemedDivider()
                    NextBookHeaderRow(title: post.bookTitle, author: post.bookAuthor)
                }
            } else {
                if post.startsBook {
                    NextBookHeaderRow(title: post.bookTitle, author: post.bookAuthor)
                    ThemedDivider()
                }
                if let header = post.chapterHeader {
                    ChapterHeaderRow(title: header, isStart: post.startsChapter)
                    ThemedDivider()
                }
                content
                // Every post ends with X's one-pixel separator, threads too: each paragraph reads as its
                // own post. It is fainter than the 3 pt "you were here" bar.
                ThemedDivider()
            }
        }
        // Over the post's own margin: the line comes when earlier posts load, and a line that
        // took space would push the posts under it down in front of the reader.
        .overlay(alignment: upward ? .bottom : .top) {
            if showsResumeLine { ResumeLine() }
        }
        .background(Theme.background)
    }

    private var content: some View {
        HStack(alignment: .top, spacing: isCompact ? 8 : 12) {
            if !focusMode {
                // Only the avatar: no buttons under it, so a short post is only as tall as its text.
                Button(action: actions.open) {
                    AvatarView(title: post.bookTitle, author: post.bookAuthor, size: avatarSize, textStyle: .title3, bookID: post.bookID)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Read \(post.bookTitle) in context")
                .frame(width: avatarSize)
            }

            VStack(alignment: .leading, spacing: 2) {
                textGroup
                    .overlay(alignment: .topTrailing) {
                        if !focusMode { topTrailingButtons }
                    }
                if isTruncated {
                    Button("Show more") {
                        Self.expandedIDs.insert(post.id)
                        expanded = true
                    }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .accessibilityHint("Shows the whole post")
                        .accessibilityIdentifier("post.showMore")
                        .font(.system(size: textSize, weight: .semibold))
                        // Always X's blue, whatever the accent, as on X. The theme's readable
                        // shade of blue, so it keeps 4.5:1.
                        .foregroundStyle(Theme.accent(.blue))
                        .buttonStyle(.borderless)
                }
                // The book's pictures after this text, as on X: the post ends at the picture
                // and the next post goes on with the book.
                let images = BookImageCache.shared.images(bookID: post.bookID, start: post.segment.charStart, end: post.segment.charEnd)
                if !images.isEmpty {
                    PostImages(
                        bookID: post.bookID,
                        images: images,
                        post: ViewerPost(post: post, isBookmarked: isBookmarked, actions: actions)
                    )
                    .padding(.top, isTruncated ? 4 : 10)
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, focusMode ? topPadding + 6 : topPadding)
        .padding(.bottom, focusMode ? topPadding + 6 : topPadding)
    }

    /// Split into steps so the type checker stays fast (Xcode 16 times out on one long chain).
    private var textGroup: some View {
        postAccessibility(postInteractions(textStack))
    }

    private var textStack: some View {
        VStack(alignment: .leading, spacing: isCompact ? 1 : 2) {
            if showsChapterStartLine {
                Label("New chapter \u{00B7} \(post.segment.chapter)", systemImage: "book.pages")
                    .font(.system(size: textSize * 13 / 15, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.trailing, focusMode ? 0 : Self.topTrailingInset)
                    .padding(.bottom, 2)
            }
            if !focusMode && settings.showsTitleAndAuthor {
                // Title and author share a line when they fit, otherwise they stack. Nothing is cut off.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        titleText
                        authorText
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        titleText
                        authorText
                    }
                }
                .padding(.trailing, showsChapterStartLine ? 0 : Self.topTrailingInset)
                if !post.progressLine.isEmpty {
                    Text(post.progressLine)
                        .font(smallFont)
                        .foregroundStyle(Theme.secondaryText)
                }
            } else if !focusMode {
                // No title line: a row beside the buttons comes first, so the post text never
                // runs under them. Mix: the chapter and percent. One book mode: only the part
                // number of a split paragraph, else nothing but the buttons.
                Text(post.leadLine)
                    .font(smallFont)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .padding(.trailing, showsChapterStartLine ? 0 : Self.topTrailingInset)
                    .frame(minHeight: 22, alignment: .center)
            }
            postText
                .padding(.top, focusMode ? 0 : 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// Taps, the bookmark burst, drag and the long-press peek.
    private func postInteractions<Content: View>(_ content: Content) -> some View {
        content
        .modifier(PostTapGestures(doubleTapEnabled: settings.doubleTapToBookmark, onSingle: actions.open, onDouble: doubleTapBookmark))
        .overlay {
            if bookmarkBurst {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(Theme.bookmarkIcon(bookmarkColor ?? .noHighlight))
                    .shadow(color: .black.opacity(0.25), radius: 6)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        // Drag the post to another app (iPad, Mac) as text with its citation.
        .draggable(ShareFormatter.citation(post))
        .contextMenu {
            contextMenuItems
        } preview: {
            // SwiftUI builds this closure each time the row draws, so it only makes a view
            // whose body reads the paragraphs: that runs when the preview shows (a long press),
            // not for every post that scrolls by.
            PeekPreview(post: post, peek: actions.peek)
        }
    }

    /// One VoiceOver element per post, with its actions.
    private func postAccessibility<Content: View>(_ content: Content) -> some View {
        content
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Double-tap to read in context")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, actions.open)
        .accessibilityAction(named: isBookmarked ? "Remove bookmark" : "Bookmark", actions.bookmark)
        .accessibilityAction(named: "Bookmark with no highlight") { actions.setBookmarkColor(.noHighlight) }
        .accessibilityAction(named: "Bookmark in yellow") { actions.setBookmarkColor(.yellow) }
        .accessibilityAction(named: "Bookmark in red") { actions.setBookmarkColor(.red) }
        .accessibilityAction(named: "Bookmark in blue") { actions.setBookmarkColor(.blue) }
        .accessibilityAction(named: highlights.isEmpty ? "Highlight" : "Remove highlight", actions.highlight)
        .accessibilityAction(named: "Copy with citation") { actions.copy(true) }
        .accessibilityIdentifier("post")
    }

    /// Long-press menu under the context peek.
    @ViewBuilder
    private var contextMenuItems: some View {
        Button(action: actions.bookmark) {
            Label(isBookmarked ? "Remove bookmark" : "Bookmark", systemImage: isBookmarked ? "bookmark.slash" : "bookmark")
        }
        Menu {
            ForEach(MarkColor.allCases) { color in
                Button { actions.setBookmarkColor(color) } label: {
                    if bookmarkColor == color {
                        Label(color.title, systemImage: "checkmark")
                    } else {
                        Text(color.title)
                    }
                }
            }
        } label: {
            Label("Bookmark colour", systemImage: "paintpalette")
        }
        Button(action: actions.highlight) {
            Label(highlights.isEmpty ? "Highlight" : "Remove highlight", systemImage: "highlighter")
        }
        Button { actions.copy(true) } label: {
            Label("Copy with citation", systemImage: "quote.bubble")
        }
        Button(action: actions.lookUp) {
            Label("Look up a word", systemImage: "character.book.closed")
        }
        Divider()
        Button(action: actions.open) {
            Label("Read in context", systemImage: "book")
        }
        Button(action: actions.continueHere) {
            Label("Continue from here", systemImage: "arrow.down.forward.circle")
        }
    }

    /// The chapter-start line inside the post. One book mode shows it in the chapter row instead.
    private var showsChapterStartLine: Bool {
        post.startsChapter && post.chapterHeader == nil
    }

    /// X's "⋯" menu: feed controls for this post's book.
    private var moreMenu: some View {
        Menu {
            Section(post.bookTitle) {
                Button { actions.setWeight(2) } label: {
                    Label("Show more from this book", systemImage: actions.bookFeedWeight > 1 ? "checkmark" : "plus.circle")
                }
                Button { actions.setWeight(1) } label: {
                    Label("Normal amount", systemImage: actions.bookFeedWeight == 1 ? "checkmark" : "equal.circle")
                }
                Button { actions.setWeight(0.5) } label: {
                    Label("Show less from this book", systemImage: actions.bookFeedWeight < 1 ? "checkmark" : "minus.circle")
                }
            }
            Section {
                Button { actions.snooze(1) } label: {
                    Label("Snooze book for a day", systemImage: "moon.zzz")
                }
                Button { actions.snooze(7) } label: {
                    Label("Snooze book for a week", systemImage: "moon.zzz")
                }
                Button(role: .destructive, action: actions.hideFromMix) {
                    Label("Hide book from Mix", systemImage: "eye.slash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .frame(width: Self.rowButtonWidth, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More options for \(post.bookTitle)")
        .accessibilityIdentifier("post.more")
    }

    /// Bookmark, read in context, share and X's "⋯" menu in one row at the top right of the
    /// post. The colour bubble is a popover from the bookmark: a tap outside it only closes it
    /// (the system keeps that tap from reaching the post or the tab bar behind it).
    private var topTrailingButtons: some View {
        HStack(spacing: 0) {
            Button(action: bookmarkTapped) {
                Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                    .font(.subheadline)
                    .foregroundStyle(isBookmarked ? Theme.bookmarkIcon(bookmarkColor ?? .noHighlight) : Theme.secondaryText)
                    .frame(width: Self.rowButtonWidth, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isBookmarked ? "Change bookmark" : "Bookmark")
            .accessibilityValue(bookmarkValue)
            .accessibilityIdentifier("post.bookmark")
            .popover(isPresented: $showsColorBubble, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                colorBubble
                    .presentationCompactAdaptation(.popover)
                    .presentationBackground(Theme.secondaryBackground)
            }
            readButton
            shareMenu
            moreMenu
        }
        .offset(x: Self.rowOutset, y: -12)
        .task(id: showsColorBubble) {
            guard showsColorBubble else { return }
            try? await Task.sleep(nanoseconds: Self.bubbleSeconds * 1_000_000_000)
            if !Task.isCancelled { setBubble(false) }
        }
        .onDisappear { showsColorBubble = false }
    }

    private var bookmarkValue: String {
        guard let bookmarkColor else { return String(localized: "Not bookmarked") }
        return bookmarkColor.highlightsText
            ? String(localized: "Bookmarked, \(bookmarkColor.title) highlight")
            : String(localized: "Bookmarked, no highlight")
    }

    /// The first tap bookmarks the post (no highlight) and opens the colours; on a bookmarked
    /// post the tap opens or closes the colours, which also hold Remove.
    private func bookmarkTapped() {
        if !isBookmarked {
            actions.bookmark()
            setBubble(true)
        } else {
            setBubble(!showsColorBubble)
        }
    }

    private func setBubble(_ shown: Bool) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.75)) {
            showsColorBubble = shown
        }
        if shown {
            UIAccessibility.post(notification: .announcement, argument: String(localized: "Bookmarked. Choose a highlight colour."))
        }
    }

    /// No highlight, yellow, red and blue, then Remove bookmark.
    private var colorBubble: some View {
        HStack(spacing: 0) {
            ForEach(MarkColor.allCases) { color in
                Button {
                    actions.setBookmarkColor(color)
                    setBubble(false)
                } label: {
                    BookmarkColorDot(color: color, size: 22, isSelected: bookmarkColor == color)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(color.title)
                .accessibilityAddTraits(bookmarkColor == color ? .isSelected : [])
                .accessibilityIdentifier("bookmark.color.\(color.rawValue)")
            }
            Button {
                actions.bookmark()
                setBubble(false)
            } label: {
                Image(systemName: "bookmark.slash")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Remove bookmark")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bookmark colours")
    }

    /// Double tap only bookmarks (never removes), shows a bookmark and opens the colours.
    private func doubleTapBookmark() {
        if !isBookmarked {
            actions.addBookmark()
            setBubble(true)
        }
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.6)) { bookmarkBurst = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { bookmarkBurst = false }
        }
    }

    /// The book's title: a point larger than the post text, so it stands out from it.
    private var titleText: some View {
        Text(post.bookTitle)
            .font(settings.postTypeface.font(size: textSize + 1, bold: true))
            .foregroundStyle(Theme.primaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var authorText: some View {
        Text(post.bookAuthor)
            .font(settings.postTypeface.font(size: textSize))
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The post text with the bookmark colour and the reader's highlights (drawn over it).
    private var markedText: AttributedString {
        var text = AttributedString(post.segment.text)
        for marker in bookmarkHighlights {
            guard let color = Theme.bookmarkHighlight(marker.color), let bounds = Range(marker.range, in: text) else { continue }
            text[bounds][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = color
        }
        for range in highlights {
            guard let bounds = Range(range, in: text) else { continue }
            text[bounds][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = Theme.marker
        }
        return text
    }

    /// The post's text; plain when nothing in it is marked (most posts), which skips building
    /// an attributed copy of the text each time the row draws.
    /// A post always has words, so an empty one means that the book's text file is gone.
    private var plainOrMarkedText: Text {
        if post.segment.text.isEmpty {
            return Text("The text of this book is missing. Import the same file again to get it back.")
        }
        return bookmarkHighlights.isEmpty && highlights.isEmpty ? Text(verbatim: post.segment.text) : Text(markedText)
    }

    private var postText: some View {
        plainOrMarkedText
            .font(textFont)
            .lineSpacing(textLineSpacing)
            .foregroundStyle(Theme.primaryText)
            .lineLimit(isExpanded ? nil : collapsedLineLimit)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            if textWidth != proxy.size.width { textWidth = proxy.size.width }
                            PostTextMeasure.lastWidth = proxy.size.width
                        }
                        .onChange(of: proxy.size.width) { _, width in
                            textWidth = width
                            PostTextMeasure.lastWidth = width
                        }
                }
            )
    }

    private var readButton: some View {
        Button(action: actions.open) {
            Image(systemName: "book")
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .frame(width: Self.rowButtonWidth, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Read in context")
    }

    private var shareMenu: some View {
            Menu {
                Button { actions.copy(false) } label: {
                    Label("Copy text", systemImage: "doc.on.doc")
                }
                Button { actions.copy(true) } label: {
                    Label("Copy with citation", systemImage: "quote.bubble")
                }
                Divider()
                Button(action: actions.shareText) {
                    Label("Share as text", systemImage: "text.quote")
                }
                Button(action: actions.shareImage) {
                    Label("Share as image", systemImage: "photo")
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: Self.rowButtonWidth, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Share")
    }

    private var accessibilityText: String {
        var parts: [String] = []
        if showsResumeLine { parts.append("You were here.") }
        if post.continuesThread { parts.append("Continues thread.") }
        if showsChapterStartLine { parts.append("New chapter: \(post.segment.chapter).") }
        parts.append("\(post.bookTitle), by \(post.bookAuthor).")
        if !post.segment.chapter.isEmpty && !post.chapterInTitle { parts.append("\(post.segment.chapter).") }
        parts.append("\(post.percent) percent.")
        if post.partCount > 1 { parts.append("Part \(post.part) of \(post.partCount).") }
        if let bookmarkColor {
            parts.append(bookmarkColor.highlightsText ? "Bookmarked, \(bookmarkColor.title) highlight." : "Bookmarked.")
        }
        if !highlights.isEmpty { parts.append("Highlighted.") }
        parts.append(post.segment.text)
        return parts.joined(separator: " ")
    }
}

/// A bookmark colour as a dot: a filled circle, or a struck-through circle for no highlight.
/// A selected colour has a ring.
@MainActor
struct BookmarkColorDot: View {
    let color: MarkColor
    var size: CGFloat = 22
    var isSelected = false

    var body: some View {
        ZStack {
            if color.highlightsText {
                Circle()
                    .fill(Theme.bookmarkIcon(color))
            } else {
                Image(systemName: "circle.slash")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Theme.secondaryText)
            }
            if isSelected {
                Circle()
                    .strokeBorder(Theme.primaryText, lineWidth: 2)
                    .padding(-4)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
