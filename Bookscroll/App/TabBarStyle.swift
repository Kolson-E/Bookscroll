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

    /// The tab's label: its name for VoiceOver, and the outline icon as a picture in `color`.
    /// A picture, not a symbol: iOS 26 draws a symbol of a tab that is not selected itself, at
    /// its own size, dimmed to grey, whatever icon the tab bar is given.
    @MainActor
    func label(color: UIColor) -> some View {
        Label {
            Text(title)
        } icon: {
            if let picture = TabBarStyleView.image(symbol, color: color) {
                Image(uiImage: picture).renderingMode(.original)
            } else {
                Image(systemName: symbol)
            }
        }
    }
}

/// X's tab bar: icons only, with no names under them. Every icon is in the text colour, at
/// full brightness; the selected tab shows its icon filled, the others outlined. SwiftUI's TabView has no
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
        fullBrightness(in: tabBar, color: color)
        centreIcons(in: tabBar)
        if ProcessInfo.processInfo.arguments.contains("-UITestTabBarDump") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak tabBar, weak window] in
                guard let tabBar, let window else { return }
                let probe = window.viewWithTag(Self.dumpTag) ?? {
                    let view = UIView(frame: CGRect(x: 0, y: 120, width: 4, height: 4))
                    view.tag = Self.dumpTag
                    view.backgroundColor = UIColor.black.withAlphaComponent(0.02)
                    view.isAccessibilityElement = true
                    view.accessibilityIdentifier = "tabBarDump"
                    window.addSubview(view)
                    return view
                }()
                probe.accessibilityLabel = Self.dump(tabBar)
            }
        }
    }

    private static let dumpTag = 0x7AB0
    /// The tab bar's views, for a UI test that looks into where iOS puts the icons.
    private static func dump(_ tabBar: UITabBar) -> String {
        func fmt(_ r: CGRect) -> String { String(format: "(%.1f,%.1f %.1fx%.1f)", r.minX, r.minY, r.width, r.height) }
        var lines = ["bar \(fmt(tabBar.convert(tabBar.bounds, to: nil))) items \(tabBar.items?.count ?? 0) insets \(tabBar.items?.map { "\($0.imageInsets.top)" } ?? [])"]
        func walk(_ view: UIView, depth: Int) {
            guard depth < 9 else { return }
            var line = String(repeating: " ", count: depth) + String(describing: type(of: view)) + " " + fmt(view.convert(view.bounds, to: nil))
            if view.alpha < 1 { line += " a=\(view.alpha)" }
            if view.isHidden { line += " hidden" }
            if let imageView = view as? UIImageView, let image = imageView.image { line += " img=\(fmt(CGRect(origin: .zero, size: image.size)))" }
            lines.append(line)
            for subview in view.subviews { walk(subview, depth: depth + 1) }
        }
        walk(tabBar, depth: 0)
        return lines.joined(separator: "\n")
    }

    /// X draws the icons of the tabs that are not selected as bright as the selected one (only
    /// outlined, not filled). iOS dims them (iOS 26 to about half), even for pictures drawn in
    /// their own colour: the bar's colours for both states are set to the text colour, and an
    /// icon that iOS made see-through is made solid again.
    private func fullBrightness(in tabBar: UITabBar, color: UIColor) {
        if tabBar.unselectedItemTintColor != color { tabBar.unselectedItemTintColor = color }
        if tabBar.tintColor != color { tabBar.tintColor = color }
        func update(_ appearance: UITabBarAppearance) -> UITabBarAppearance? {
            let layouts = [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance]
            guard layouts.contains(where: { $0.normal.iconColor != color || $0.selected.iconColor != color }) else { return nil }
            let copy = appearance.copy()
            for layout in [copy.stackedLayoutAppearance, copy.inlineLayoutAppearance, copy.compactInlineLayoutAppearance] {
                layout.normal.iconColor = color
                layout.selected.iconColor = color
            }
            return copy
        }
        if let standard = update(tabBar.standardAppearance) { tabBar.standardAppearance = standard }
        if let edge = tabBar.scrollEdgeAppearance, let updated = update(edge) { tabBar.scrollEdgeAppearance = updated }
        for button in Self.tabButtons(in: tabBar) {
            if let imageView = Self.firstImageView(in: button), imageView.alpha < 1 { imageView.alpha = 1 }
        }
    }

    /// Without a title iOS leaves the icon where it sits above a title, near the top of the
    /// button. Each icon is put in the middle of its button: its insets are cleared, its place
    /// is measured, and the insets are set to the distance. The insets are set from zero each
    /// time, never added to, so a layout that ignores them cannot make them grow. The icon
    /// image itself has `iconDrop` of clear space at the top (see `image`), which puts the
    /// drawn icon that much below the middle.
    private func centreIcons(in tabBar: UITabBar) {
        tabBar.layoutIfNeeded()
        // The buttons are not always direct subviews (iOS 18 puts them in a container), so they
        // are found anywhere under the bar, left to right.
        let buttons = Self.tabButtons(in: tabBar)
            .sorted { $0.convert($0.bounds, to: tabBar).minX < $1.convert($1.bounds, to: tabBar).minX }
        guard let items = tabBar.items, buttons.count == items.count else { return }
        for (button, item) in zip(buttons, items) {
            let applied = item.imageInsets
            if applied != .zero {
                item.imageInsets = .zero
                button.setNeedsLayout()
            }
            button.layoutIfNeeded()
            guard let imageView = Self.firstImageView(in: button), imageView.bounds.height > 0 else {
                item.imageInsets = applied
                continue
            }
            let frame = imageView.convert(imageView.bounds, to: button)
            let shift = ((button.bounds.midY - frame.midY) * 2).rounded() / 2
            let insets = abs(shift) >= 0.5 ? UIEdgeInsets(top: shift, left: 0, bottom: -shift, right: 0) : .zero
            item.imageInsets = insets
            if insets != applied { button.setNeedsLayout() }
        }
        tabBar.setNeedsLayout()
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

    /// The icon drawn at its size, in the colour, into a picture with `iconDrop` × 2 of clear
    /// space at the top: centred in its button, the icon sits `iconDrop` below the middle.
    /// A picture, not a symbol, so iOS cannot draw it at its own symbol size (iOS 26 does).
    static func image(_ name: String, color: UIColor) -> UIImage? {
        let key = "\(name) \(color.cgColor.components ?? [])"
        if let cached = pictures[key] { return cached }
        let picture = makeImage(name, color: color)
        pictures[key] = picture
        return picture
    }

    /// The pictures made so far, by symbol and colour (the bar asks again on every update).
    private static var pictures: [String: UIImage] = [:]

    private static func makeImage(_ name: String, color: UIColor) -> UIImage? {
        guard let symbol = UIImage(systemName: name, withConfiguration: symbolConfiguration)?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return nil }
        let size = CGSize(width: symbol.size.width, height: symbol.size.height + iconDrop * 2)
        let picture = UIGraphicsImageRenderer(size: size).image { _ in
            symbol.draw(at: CGPoint(x: 0, y: iconDrop * 2))
        }
        return picture.withRenderingMode(.alwaysOriginal)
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
