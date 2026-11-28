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
/// (the name stays as the VoiceOver label), the two icons, and the icon moved down to the
/// middle of the bar, where the name used to be.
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

    /// Without a title the icon would sit at the top of the bar: this moves it to the middle.
    static let iconDrop: CGFloat = 6
    /// About the size and stroke of X's icons.
    static let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 21, weight: .regular)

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
            let insets = UIEdgeInsets(top: Self.iconDrop, left: 0, bottom: -Self.iconDrop, right: 0)
            if item.imageInsets != insets { item.imageInsets = insets }
        }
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
