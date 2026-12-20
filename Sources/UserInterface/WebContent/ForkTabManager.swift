// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import Combine

/// Fork: the Floating Tabs layout. The page runs edge to edge (Performance
/// with its sidebar always shut), and the Space's tabs live in panes that
/// float at the window's left (`ForkTabCardsPresenter`): the pointer at the
/// window's edge reveals them, ⌘S pins them. The tabs show as cards or as a
/// sidebar-like list (Settings › Floating Tabs › Card view).
@MainActor
final class ForkTabManager: NSObject {
    // MARK: - Mode

    nonisolated static let tabPasteboardType = NSPasteboard.PasteboardType("com.bengutteridge.phiplus.tabManagerTab")
    nonisolated static let bookmarkPasteboardType = NSPasteboard.PasteboardType("com.bengutteridge.phiplus.tabManagerBookmark")

    /// A dragged tab: the panes' own type, plus the sidebar's, so the page
    /// takes it as a split too (`SplitTabDropContainer`).
    static func pasteboardItem(for tab: Tab, windowId: Int) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(String(tab.guid), forType: tabPasteboardType)
        item.setString(String(tab.guid), forType: .normalTab)
        item.setString(String(windowId), forType: .sourceWindowId)
        return item
    }

    /// The layout is on: Performance with the Floating Tabs choice.
    nonisolated static var isLayoutActive: Bool {
        ForkSettings.floatingTabsLayout && PhiPreferences.GeneralSettings.loadLayoutMode() == .performance
    }

    /// Switches to the Floating Tabs layout, or from it to `mode`.
    nonisolated static func selectLayout(floatingTabs: Bool, otherwise mode: LayoutMode = .performance) {
        UserDefaults.standard.set(floatingTabs, forKey: ForkSettings.Key.floatingTabsLayout)
        PhiPreferences.GeneralSettings.saveLayoutMode(floatingTabs ? .performance : mode)
    }

    nonisolated static var displayName: String {
        NSLocalizedString("settings.general.layoutMode.floatingTabsOption", value: "Floating Tabs",
            comment: "Layout option - no sidebar; tabs live in a panel that opens over the page")
    }

    private static var cardPresenters: [ObjectIdentifier: ForkTabCardsPresenter] = [:]
    private static var modeObserver: AnyCancellable?
    private static var styleObserver: AnyCancellable?

    /// The layout is on with its tabs as cards (otherwise a list).
    nonisolated static var usesCards: Bool { isLayoutActive && ForkSettings.tabManagerUsesCards }

    private static func cards(for controller: SpaceSessionController) -> ForkTabCardsPresenter {
        let key = ObjectIdentifier(controller)
        if let existing = cardPresenters[key] { return existing }
        let presenter = ForkTabCardsPresenter(controller: controller)
        cardPresenters[key] = presenter
        return presenter
    }

    /// Ctrl-Tab in the card view: the panes show the switch instead of the
    /// switcher's own window. False when the card view is off.
    static func showTabSwitch(in window: NSWindow?, selected guid: Int) -> Bool {
        guard isLayoutActive, let controller = controller(for: window) else { return false }
        cards(for: controller).showTabSwitch(selected: guid)
        return true
    }

    static func highlightTabSwitch(in window: NSWindow?, selected guid: Int) {
        guard let controller = controller(for: window) else { return }
        cardPresenters[ObjectIdentifier(controller)]?.highlightTabSwitch(guid)
    }

    static func endTabSwitch(in window: NSWindow?) {
        guard let controller = controller(for: window) else { return }
        cardPresenters[ObjectIdentifier(controller)]?.endTabSwitch()
    }

    /// Follows the layout: on, every window's sidebar shuts; off, it opens
    /// again and any open panel shuts.
    static func install() {
        guard modeObserver == nil else { return }
        observeWindows()
        // Windows restored at launch come after this; shut their sidebars
        // once they are up.
        for delay in [1.0, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { collapseAllSidebarsIfActive() }
        }
        modeObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in isLayoutActive }
            .prepend(isLayoutActive)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { active in
                if !active { ForkMiniPlayerWindow.detachAll() }
                for controller in SpaceSessionControllersManager.shared.forkAllControllers {
                    if active {
                        controller.mainSplitViewController.setSidebarCollapsed(true, animated: true)
                        cards(for: controller).installPlayer()
                    } else {
                        cardPresenters[ObjectIdentifier(controller)]?.close(animated: false)
                    }
                }
            }
        // Cards or list, and the cards' picture: open panes take the new style.
        styleObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in "\(ForkSettings.tabManagerUsesCards) \(UserDefaults.standard.string(forKey: ForkSettings.Key.tabCardPicture) ?? "")" }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { _ in cardPresenters.values.forEach { $0.styleChanged() } }
    }

    private static func collapseAllSidebarsIfActive() {
        guard isLayoutActive else { return }
        for controller in SpaceSessionControllersManager.shared.forkAllControllers {
            if !controller.mainSplitViewController.isSidebarCollapsed {
                controller.mainSplitViewController.setSidebarCollapsed(true, animated: false)
            }
            cards(for: controller).installPlayer()
        }
    }

    private static var mainObserver: NSObjectProtocol?

    /// A window that opens (or is restored) while the layout is on shuts
    /// its sidebar and gets its mini player as it comes forward.
    private static func observeWindows() {
        guard mainObserver == nil else { return }
        mainObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard isLayoutActive, let window = note.object as? NSWindow,
                      let controller = controller(for: window) else { return }
                if !controller.mainSplitViewController.isSidebarCollapsed {
                    controller.mainSplitViewController.setSidebarCollapsed(true, animated: false)
                }
                // Its mini player floats in the window's corner.
                cards(for: controller).installPlayer()
            }
        }
    }

    private static func controller(for window: NSWindow?) -> SpaceSessionController? {
        guard let window else { return nil }
        return SpaceSessionControllersManager.shared.findControllerWith(window: window)
    }

    /// ⌘S: pins the panes open, or shuts them.
    static func toggle(in window: NSWindow?) {
        guard let controller = controller(for: window) else { return }
        cards(for: controller).toggle()
    }

    /// ⌘ held for the tab numbers: the panes show them, and go again on
    /// letting go if ⌘ brought them.
    static func setCommandReveal(_ held: Bool, in window: NSWindow?) {
        guard let controller = controller(for: window) else { return }
        cards(for: controller).setCommandReveal(held)
    }

    /// The address bar is about to open: open panes shut, and an anchor
    /// inside them is dropped so the address bar opens centred.
    static func omniboxWillOpen(in window: NSWindow?, anchor: NSView?) -> NSView? {
        guard let controller = controller(for: window),
              let cards = cardPresenters[ObjectIdentifier(controller)], cards.isOpen else { return anchor }
        let inside = cards.contains(anchor)
        cards.close(animated: false)
        return inside ? nil : anchor
    }

    /// The pointer reached the window's edge: the panes slide in, as the
    /// sidebar does on hover.
    static func openFromEdge(in window: NSWindow?) {
        guard let controller = controller(for: window) else { return }
        cards(for: controller).edgeEntered()
    }

    /// The rail's right-click menu, after its own buttons: Tidy and Clear
    /// All, and how the panes look and behave.
    /// A folder's or bookmark's right-click menu in the rail or a folder's
    /// popup: the bookmark bar's (Rename and New Folder in a dialog, as
    /// there is no sidebar row to edit in), Delete included.
    static func bookmarkMenu(for bookmark: Bookmark?) -> NSMenu? {
        guard let bookmark else { return nil }
        let menu = NSMenu()
        bookmark.makeContextMenu(on: menu, source: .bookmarkBar)
        return menu
    }

    /// The tab area menu's Floating Tabs part (`TabAreaContextMenuHelper`):
    /// which buttons the rail shows, and how the panes look and behave.
    static func appendContextMenuItems(to menu: NSMenu) {
        menu.addItem(.separator())
        let rail = NSMenuItem(title: NSLocalizedString("tabManager.menu.railButtons", value: "Rail Buttons",
                                  comment: "Floating Tabs - right-click submenu choosing which buttons the rail shows"),
                              action: nil, keyEquivalent: "")
        rail.submenu = railButtonsMenu()
        menu.addItem(rail)
        let options = NSMenuItem(title: displayName, action: nil, keyEquivalent: "")
        options.submenu = optionsMenu()
        menu.addItem(options)
    }

    private static func toggle(_ title: String, _ key: String, _ isOn: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(MenuTarget.toggle(_:)), keyEquivalent: "")
        item.target = MenuTarget.shared
        item.representedObject = key
        item.state = isOn ? .on : .off
        return item
    }

    private static func railButtonsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: NSLocalizedString("tabManager.menu.railButtons.navigation", value: "Navigation",
            comment: "Floating Tabs - rail buttons submenu heading for Back, Forward and Reload")))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.back", value: "Back", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.tabCardsShowsBack, ForkSettings.tabCardsShowsBack))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.forward", value: "Forward", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.tabCardsShowsForward, ForkSettings.tabCardsShowsForward))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.reload", value: "Reload", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.tabCardsShowsReload, ForkSettings.tabCardsShowsReload))
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: NSLocalizedString("tabManager.menu.railButtons.page", value: "Page",
            comment: "Floating Tabs - rail buttons submenu heading for the current page's buttons")))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.reader", value: "Reader View", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.tabCardsShowsReader, ForkSettings.tabCardsShowsReader))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.copyLink", value: "Copy Link", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.tabCardsShowsCopyLink, ForkSettings.tabCardsShowsCopyLink))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.sendToPhone", value: "Send to Phone", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.showsSendToPhoneButton, ForkSettings.showsSendToPhoneButton))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.autoplay", value: "Autoplay", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.tabCardsShowsAutoplay, ForkSettings.tabCardsShowsAutoplay))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.extensions", value: "Extensions", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.tabCardsShowsExtensions, ForkSettings.tabCardsShowsExtensions))
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: NSLocalizedString("tabManager.menu.railButtons.foot", value: "Bottom",
            comment: "Floating Tabs - rail buttons submenu heading for the buttons at the rail's foot")))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.search", value: "Search Tabs", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.tabCardsShowsSearch, ForkSettings.tabCardsShowsSearch))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.tidy", value: "Tidy Tabs", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.tabManagerShowsTidy, ForkSettings.tabManagerShowsTidy))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.clearAll", value: "Clear All Tabs", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.tabManagerShowsClearAll, ForkSettings.tabManagerShowsClearAll))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.rail.downloads", value: "Downloads", comment: "Floating Tabs - rail button toggle"),
                            ForkSettings.Key.tabCardsShowsDownloads, ForkSettings.tabCardsShowsDownloads))
        return menu
    }

    private static func optionsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.cardView", value: "Card View",
                                comment: "Floating Tabs - right-click menu item: tabs show as cards with previews; off, as a list like the sidebar's"),
                            ForkSettings.Key.tabManagerUsesCards, ForkSettings.tabManagerUsesCards))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.transparent", value: "See-Through Panes",
                                comment: "Floating Tabs - right-click menu item: the panes are see-through by the Space theme's transparency"),
                            ForkSettings.Key.tabManagerTransparent, ForkSettings.tabManagerTransparent))
        menu.addItem(toggle(NSLocalizedString("tabManager.menu.closesOnChoice", value: "Close After Choosing a Tab",
                                comment: "Floating Tabs - right-click menu item: choosing a tab closes the panes"),
                            ForkSettings.Key.tabManagerClosesOnChoice, ForkSettings.tabManagerClosesOnChoice))
        menu.addItem(.separator())
        let animation = NSMenuItem(title: NSLocalizedString("tabManager.menu.animation", value: "Animation",
                                       comment: "Floating Tabs - right-click submenu choosing how the panes come and go"),
                                   action: nil, keyEquivalent: "")
        let styles = NSMenu()
        let names: [(ForkTabCardsAnimation.Style, String)] = [
            (.spring, NSLocalizedString("settings.general.fork.tabPanesAnimation.spring", value: "Spring", comment: "Floating Tabs animation option - the panes slide in on a spring")),
            (.slide, NSLocalizedString("settings.general.fork.tabPanesAnimation.slide", value: "Slide", comment: "Floating Tabs animation option - the panes slide in smoothly, without a spring")),
            (.fade, NSLocalizedString("settings.general.fork.tabPanesAnimation.fade", value: "Fade", comment: "Floating Tabs animation option - the panes fade in with a slight drift")),
            (.none, NSLocalizedString("settings.general.fork.tabPanesAnimation.none", value: "None", comment: "Floating Tabs animation option - the panes appear and disappear at once")),
        ]
        let current = ForkSettings.tabPanesAnimation
        for (style, name) in names {
            let item = NSMenuItem(title: name, action: #selector(MenuTarget.setAnimation(_:)), keyEquivalent: "")
            item.target = MenuTarget.shared
            item.representedObject = style.rawValue
            item.state = current == style.rawValue ? .on : .off
            styles.addItem(item)
        }
        animation.submenu = styles
        menu.addItem(animation)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: NSLocalizedString("tabManager.menu.settings", value: "Floating Tabs Settings…",
                                      comment: "Floating Tabs - right-click menu item that opens Settings at the Floating Tabs section"),
                                  action: #selector(MenuTarget.openSettings(_:)), keyEquivalent: "")
        settings.target = MenuTarget.shared
        menu.addItem(settings)
        return menu
    }

    private final class MenuTarget: NSObject {
        static let shared = MenuTarget()
        @objc func toggle(_ sender: NSMenuItem) {
            guard let key = sender.representedObject as? String else { return }
            UserDefaults.standard.set(sender.state != .on, forKey: key)
        }

        @objc func setAnimation(_ sender: NSMenuItem) {
            guard let raw = sender.representedObject as? String else { return }
            UserDefaults.standard.set(raw, forKey: ForkSettings.Key.tabPanesAnimation)
        }

        @MainActor @objc func openSettings(_ sender: NSMenuItem) {
            _ = AppController.shared?.showSettings(pane: .general)
        }
    }
}

/// A pane: the floating sidebar's glass and Space colour, holding one view.
final class ForkTabManagerPanelView: NSView {
    static let cornerRadius: CGFloat = 12

    /// Before macOS 26: the Space's blur, as the sidebar's own backdrop.
    private let fill = ColoredVisualEffectView()
    private var glass: NSView?
    /// On macOS 26, as the sidebar revealed on hover: Liquid Glass holding
    /// the theme's colour (its transparency the theme's own) and the Space's
    /// colour run, the page showing through.
    private let tint = NSView()
    private let palette: CAGradientLayer = {
        let layer = CAGradientLayer()
        layer.startPoint = CGPoint(x: 0.5, y: 1)
        layer.endPoint = CGPoint(x: 0.5, y: 0)
        layer.contentsFormat = .RGBA16Float
        layer.isHidden = true
        // Follows the tint view's layer as the glass lays it out.
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        return layer
    }()
    private var isTransparent = true
    private var currentTheme: (theme: Theme, appearance: Appearance)?
    private var themeObservation: AnyObject?
    private var contentInset = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    private weak var paneContent: NSView?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        shadow = nil

        if #available(macOS 26.0, *) {
            tint.wantsLayer = true
            tint.layer?.addSublayer(palette)
            let glass = NSGlassEffectView()
            glass.cornerRadius = Self.cornerRadius
            glass.style = .regular
            glass.contentView = tint
            self.glass = glass
            addSubview(glass)
        } else {
            fill.themedBackgroundColor = .windowOverlayBackground
            fill.usesThemePalette = true
            fill.material = .fullScreenUI
            fill.blendingMode = .behindWindow
            fill.state = .active
            fill.wantsLayer = true
            addSubview(fill)
        }
        themeObservation = subscribe { [weak self] theme, appearance in
            guard let self else { return }
            self.currentTheme = (theme, appearance)
            self.updateTint()
        }
    }

    /// See-through by the Space theme's own transparency, or opaque.
    func applyTransparency(_ transparent: Bool) {
        isTransparent = transparent
        fill.colorAlphaComponent = transparent ? nil : 1
        updateTint()
    }

    /// The theme's colour and the Space's colour run, at the theme's own
    /// transparency, or solid.
    private func updateTint() {
        guard glass != nil, let (theme, appearance) = currentTheme else { return }
        let solid: (NSColor) -> NSColor = { [isTransparent] color in
            isTransparent ? color : color.withAlphaComponent(1)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let colors = theme.navigationColors(for: appearance) {
            tint.layer?.backgroundColor = nil
            palette.colors = ColoredVisualEffectView.gradientColors(colors.map(solid))
            palette.isHidden = false
        } else {
            palette.isHidden = true
            tint.layer?.backgroundColor = solid(ThemedColor.windowOverlayBackground.resolve(theme: theme, appearance: appearance)).cgColor
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Holds `content`, edge to edge or inset.
    func install(content: NSView, themeSource: BrowserThemeContext,
                 inset: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)) {
        fill.subtreeThemeSource = themeSource
        subtreeThemeSource = themeSource
        content.translatesAutoresizingMaskIntoConstraints = true
        contentInset = inset
        addSubview(content)
        paneContent = content
        needsLayout = true
    }

    override func layout() {
        super.layout()
        (glass ?? fill).frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        palette.frame = tint.bounds
        CATransaction.commit()
        if let paneContent {
            paneContent.frame = NSRect(x: contentInset.left, y: contentInset.top,
                                       width: max(0, bounds.width - contentInset.left - contentInset.right),
                                       height: max(0, bounds.height - contentInset.top - contentInset.bottom))
        }
    }

    /// Clicks on the panel's own surface stay in it.
    override func mouseDown(with event: NSEvent) {}
    override var mouseDownCanMoveWindow: Bool { false }
}
