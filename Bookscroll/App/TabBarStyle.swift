import SwiftUI
import UIKit

/// One tab of the tab bar: its name (read by VoiceOver, not shown) and its two icons.
struct TabBarIcon: Equatable {
    let title: String
    /// Outline icon, for a tab that is not selected.
    let symbol: String
    /// Filled icon, for the selected tab.
    let selectedSymbol: String

    static let feed = TabBarIcon(title: String(localized: "Feed"), symbol: "house", selectedSymbol: "house.fill")
    static let library = TabBarIcon(title: String(localized: "Library"), symbol: "books.vertical", selectedSymbol: "books.vertical.fill")
    static let shelves = TabBarIcon(title: String(localized: "Shelves"), symbol: "square.stack", selectedSymbol: "square.stack.fill")
    static let saved = TabBarIcon(title: String(localized: "Saved"), symbol: "bookmark", selectedSymbol: "bookmark.fill")
    static let settings = TabBarIcon(title: String(localized: "Settings"), symbol: "gearshape", selectedSymbol: "gearshape.fill")

    /// In the order of the tabs.
    static let all: [TabBarIcon] = [.feed, .library, .shelves, .saved, .settings]
}

/// X's tab bar: icons only, with no names under them. Every icon is in the text colour; the
/// selected tab shows its icon filled, the others outlined. SwiftUI's TabView has no
/// icon-only style, so this view finds the window's UITabBar and sets its items: no title
/// (the name stays as the VoiceOver label), the two icons, and each icon moved to the middle
/// of its button, a little lower (`iconDrop`). The move is measured: the app finds where iOS drew the icon and shifts it by
/// the difference, so it is centred whatever the iOS version's own layout.
struct TabBarStyle: UIViewRepresentable {
    let icons: [TabBarIcon]
    let color: UIColor

    func makeUIView(context: Context) -> TabBarStyleView {
        let view = TabBarStyleView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: TabBarStyleView, context: Context) {
        view.icons = icons
        view.color = color
        view.applySoon()
    }
}

final class TabBarStyleView: UIView {
    var icons: [TabBarIcon] = []
    var color: UIColor = .label

    /// About the stroke of X's icons, about 12 % smaller than iOS's 21 pt.
    static let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 18.5, weight: .regular)
    /// The icons sit this far below the middle of their buttons, so they are not too close to
    /// the bar's top edge.
    static let iconDrop: CGFloat = 4

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applySoon()
    }

    /// After SwiftUI has finished its own update of the tab bar items.
    func applySoon() {
        DispatchQueue.main.async { [weak self] in self?.apply() }
    }

    private func apply() {
        guard let window, let tabBar = Self.firstTabBar(in: window) else { return }
        let color = color.resolvedColor(with: tabBar.traitCollection)
        for (item, icon) in zip(tabBar.items ?? [], icons) {
            if item.title != nil { item.title = nil }
            item.accessibilityLabel = icon.title
            item.largeContentSizeImage = UIImage(systemName: icon.symbol)
            item.image = Self.image(icon.symbol, color: color)
            item.selectedImage = Self.image(icon.selectedSymbol, color: color)
        }
        centreIcons(in: tabBar)
    }

    /// Without a title iOS leaves the icon where it sits above a title, near the top of the
    /// button. Each icon is moved by the distance between its centre and its place: the
    /// button's centre, `iconDrop` lower.
    private func centreIcons(in tabBar: UITabBar) {
        tabBar.layoutIfNeeded()
        // The buttons are not always direct subviews (iOS 18 puts them in a container), so they
        // are found anywhere under the bar, left to right.
        let buttons = Self.tabButtons(in: tabBar)
            .sorted { $0.convert($0.bounds, to: tabBar).minX < $1.convert($1.bounds, to: tabBar).minX }
        guard let items = tabBar.items, buttons.count == items.count else { return }
        var moved = false
        for (button, item) in zip(buttons, items) {
            button.layoutIfNeeded()
            guard let imageView = Self.firstImageView(in: button), imageView.bounds.height > 0 else { continue }
            let frame = imageView.convert(imageView.bounds, to: button)
            let shift = ((button.bounds.midY + Self.iconDrop - frame.midY) * 2).rounded() / 2
            guard abs(shift) >= 0.5 else { continue }
            var insets = item.imageInsets
            insets.top += shift
            insets.bottom -= shift
            item.imageInsets = insets
            moved = true
        }
        if moved { tabBar.setNeedsLayout() }
    }

    /// The tab buttons: controls under the bar that show an icon, not nested in one another.
    private static func tabButtons(in view: UIView) -> [UIControl] {
        var result: [UIControl] = []
        for subview in view.subviews {
            if let control = subview as? UIControl, firstImageView(in: control) != nil {
                result.append(control)
            } else {
                result += tabButtons(in: subview)
            }
        }
        return result
    }

    private static func firstImageView(in view: UIView) -> UIImageView? {
        for subview in view.subviews {
            if let imageView = subview as? UIImageView, imageView.image != nil, !imageView.isHidden { return imageView }
            if let found = firstImageView(in: subview) { return found }
        }
        return nil
    }

    private static func image(_ name: String, color: UIColor) -> UIImage? {
        UIImage(systemName: name, withConfiguration: symbolConfiguration)?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }

    /// The app's tab bar: the first one in the window (sheets come after it).
    static func firstTabBar(in view: UIView) -> UITabBar? {
        if let bar = view as? UITabBar { return bar }
        for subview in view.subviews {
            if let bar = firstTabBar(in: subview) { return bar }
        }
        return nil
    }
}
