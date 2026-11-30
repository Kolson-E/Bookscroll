import SwiftUI

/// Where the top post of One book mode is: its chapter and how far into it.
struct ChapterPlace: Equatable {
    /// The chapter's label; nil when the book has no chapter labels here.
    var title: String?
    /// 1-based chapter number and the number of chapters (nil without a chapter table).
    var number: Int?
    var count: Int?
    /// Share of the chapter (or, without chapters, of the book) before the top post, 0...1.
    var fraction: Double

    /// The place of `offset`: the last chapter that starts at or before it, running to the
    /// next chapter's start (or the book's end). Before the first chapter, or in a book without
    /// a chapter table, the post's own chapter label and the share of the book.
    static func at(offset: Int, chapters: [ChapterEntry], total: Int, label: String) -> ChapterPlace {
        if let i = chapters.lastIndex(where: { $0.charStart <= offset }) {
            let start = chapters[i].charStart
            let end = i + 1 < chapters.count ? chapters[i + 1].charStart : total
            let fraction = end > start ? Double(offset - start) / Double(end - start) : 0
            return ChapterPlace(title: chapters[i].title, number: i + 1, count: chapters.count, fraction: min(max(fraction, 0), 1))
        }
        let fraction = total > 0 ? Double(offset) / Double(total) : 0
        return ChapterPlace(title: label.isEmpty ? nil : label, fraction: min(max(fraction, 0), 1))
    }

    /// "Chapter 3 of 12 · 42%", or "18% of the book" without chapters.
    var progressText: String {
        let percent = Int((fraction * 100).rounded(.down))
        if let number, let count {
            return String(localized: "Chapter \(number) of \(count) \u{00B7} \(percent)%")
        }
        return String(localized: "\(percent)% of the book")
    }
}

/// One book mode's title: the book, and under it the current chapter, which stays until the
/// next chapter comes to the top. A tap shows the place in the chapter for 3 seconds, or
/// until the feed moves on. It sits in the navigation bar, so it hides with the bars.
@MainActor
struct ChapterTitleView: View {
    let feed: FeedViewModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsProgress = false
    @State private var hideTask: Task<Void, Never>?

    static let progressSeconds: Double = 3

    var body: some View {
        let place = feed.chapterPlace
        Button {
            setProgress(!showsProgress)
        } label: {
            VStack(spacing: 2) {
                Text(feed.title)
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                if showsProgress, let place {
                    HStack(spacing: 6) {
                        ProgressView(value: place.fraction)
                            .tint(Theme.accent)
                            .frame(width: 72)
                        Text(place.progressText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                    }
                    .transition(.opacity)
                } else if let title = place?.title {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: 240)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.2), value: showsProgress)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("feed.chapterTitle")
        .accessibilityLabel(feed.title)
        .accessibilityValue(accessibilityValue(place))
        .accessibilityHint("Shows your place in the chapter")
        .accessibilityAddTraits(.isHeader)
        .onChange(of: feed.scrolledID) { setProgress(false) }
        .onDisappear { setProgress(false) }
    }

    /// Half a point larger than the post text (17 at the standard 16.5), at most 20 so the
    /// two lines fit in the navigation bar.
    private var titleSize: CGFloat {
        min(PostTextSize.points(AppSettings.shared.postTextSize, dynamicTypeSize: dynamicTypeSize) + 0.5, 20)
    }

    private func accessibilityValue(_ place: ChapterPlace?) -> String {
        guard let place else { return "" }
        if showsProgress { return place.progressText }
        return place.title.map { String(localized: "Chapter: \($0)") } ?? ""
    }

    private func setProgress(_ shows: Bool) {
        hideTask?.cancel()
        hideTask = nil
        guard showsProgress != shows else { return }
        showsProgress = shows
        guard shows else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.progressSeconds))
            guard !Task.isCancelled else { return }
            showsProgress = false
        }
    }
}
