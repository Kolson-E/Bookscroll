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
    func label(color: UIColor, space: CGFloat) -> some View {
        Label {
            Text(title)
        } icon: {
            if let picture = TabBarStyleView.image(symbol, color: color, space: space) {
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
    /// `TabIconLayout.topSpace`: a change updates the bar.
    let space: CGFloat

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

/// The clear space above each tab icon, inside its picture. The tab labels (SwiftUI) and the
/// tab bar items (UIKit) both draw their pictures with it, and `TabBarStyleView` changes it
/// until the icons sit where they should.
@MainActor
@Observable
final class TabIconLayout {
    static let shared = TabIconLayout()

    /// Where iOS 26 puts the pictures, this space puts the icon `iconDrop` below the middle.
    private(set) var topSpace: CGFloat = 20
    /// The last change, and how far the icon moved per point of it (1: iOS keeps the picture's
    /// top in place; 0.5: it keeps its middle).
    @ObservationIgnored private var lastChange: CGFloat = 0
    @ObservationIgnored private var lastOffset: CGFloat?
    @ObservationIgnored private var response: CGFloat = 0.5

    /// The icon is `offset` above (positive) where it should be.
    func adjust(by offset: CGFloat) {
        if let lastOffset, abs(lastChange) >= 0.5 {
            let moved = lastOffset - offset
            response = min(max(moved / lastChange, 0.25), 1)
        }
        lastOffset = offset
        guard abs(offset) >= 0.5 else {
            lastChange = 0
            return
        }
        let next = ((topSpace + offset / response) * 2).rounded() / 2
        let clamped = min(max(next, 0), 44)
        lastChange = clamped - topSpace
        guard lastChange != 0 else { return }
        topSpace = clamped
    }
}

final class TabBarStyleView: UIView {
    var icons: [TabBarIcon] = []
    var color: UIColor = .label

    /// About the stroke of X's icons, about 12 % smaller than iOS's 21 pt.
    static let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 18.5, weight: .regular)
    /// The icons sit this far below the middle of their buttons, so they are not too close to
    /// the bar's top edge (see `placeIcons`).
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
        let space = TabIconLayout.shared.topSpace
        for (item, icon) in zip(tabBar.items ?? [], icons) {
            if item.title != nil { item.title = nil }
            item.accessibilityLabel = icon.title
            item.largeContentSizeImage = UIImage(systemName: icon.symbol)
            item.image = Self.image(icon.symbol, color: color, space: space)
            item.selectedImage = Self.image(icon.selectedSymbol, color: color, space: space)
        }
        fullBrightness(in: tabBar, color: color)
        placeIcons(in: tabBar)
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

    /// Puts each icon `iconDrop` below the middle of its button. iOS places a tab's picture
    /// itself (iOS 26 centres it at a fixed height, a little above the middle, and resets
    /// `imageInsets`), so the icon is moved inside its picture: the clear space above it
    /// (`TabIconLayout.topSpace`). The icon's place is measured and the space changed by the
    /// difference; the next update measures again, so it settles whichever way iOS places
    /// the picture. Each step uses how far the last change moved the icon.
    private func placeIcons(in tabBar: UITabBar) {
        tabBar.layoutIfNeeded()
        for item in tabBar.items ?? [] where item.imageInsets != .zero { item.imageInsets = .zero }
        let layout = TabIconLayout.shared
        var offsets: [CGFloat] = []
        var showsOldPictures = false
        for button in Self.tabButtons(in: tabBar) {
            button.layoutIfNeeded()
            guard let imageView = Self.firstImageView(in: button), let image = imageView.image,
                  imageView.bounds.height > 0,
                  let space = Self.space(of: image) else { continue }
            if space != layout.topSpace { showsOldPictures = true }
            let frame = imageView.convert(imageView.bounds, to: button)
            let scale = frame.height / image.size.height
            let iconMid = frame.minY + (space + (image.size.height - space) / 2) * scale
            offsets.append(button.bounds.midY + Self.iconDrop - iconMid)
        }
        if showsOldPictures {
            // iOS has not swapped in the pictures with the new space yet: measure again soon.
            if pendingRetries < 10 {
                pendingRetries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.apply() }
            }
            return
        }
        pendingRetries = 0
        guard !offsets.isEmpty else { return }
        layout.adjust(by: offsets.reduce(0, +) / CGFloat(offsets.count))
    }

    private var pendingRetries = 0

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

    /// The icon drawn at its size, in the colour, into a picture with clear space above it
    /// (`TabIconLayout.topSpace`), which puts the icon where `placeIcons` measured it should
    /// be. A picture, not a symbol, so iOS cannot draw it at its own symbol size or dim it
    /// (iOS 26 does both to symbols).
    static func image(_ name: String, color: UIColor, space: CGFloat) -> UIImage? {
        let key = "\(name) \(color.cgColor.components ?? []) \(space)"
        if let cached = pictures[key] { return cached }
        let picture = makeImage(name, color: color, topSpace: space)
        if pictures.count > 200 { pictures.removeAll() }
        pictures[key] = picture
        if let picture { spaces[sizeKey(picture.size)] = space }
        return picture
    }

    /// The pictures made so far, by symbol, colour and space (the bar asks on every update).
    private static var pictures: [String: UIImage] = [:]
    /// The space above the icon of each picture made, by the picture's size: the tab bar
    /// may show a picture that iOS copied.
    private static var spaces: [String: CGFloat] = [:]

    private static func sizeKey(_ size: CGSize) -> String {
        String(format: "%.2fx%.2f", size.width, size.height)
    }

    /// The space above the icon in a picture this view made, or nil for another image.
    static func space(of image: UIImage) -> CGFloat? {
        spaces[sizeKey(image.size)]
    }

    private static func makeImage(_ name: String, color: UIColor, topSpace: CGFloat) -> UIImage? {
        guard let symbol = UIImage(systemName: name, withConfiguration: symbolConfiguration)?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return nil }
        let size = CGSize(width: symbol.size.width, height: symbol.size.height + topSpace)
        let picture = UIGraphicsImageRenderer(size: size).image { _ in
            symbol.draw(at: CGPoint(x: 0, y: topSpace))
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
