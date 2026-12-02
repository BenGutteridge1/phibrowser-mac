// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import Combine

/// Fork: the Floating Tabs layout. The page runs edge to edge (Performance
/// with its sidebar always shut), and the Space's tabs live in a panel that
/// opens over the page where the floating address bar does: ⌘S opens and
/// shuts it, and, if set, so does the pointer at the window's sidebar edge.
///
/// The panel's top row is the top bar's own (`TopBarController` in its tab
/// manager variant): back and forward, the Space picker, pinned tiles and the
/// address field, with the tab search where the tabs would be, then Tidy and
/// Clear All. Below it, the Space's folders, its ungrouped tabs and one
/// column per tab group (`ForkTabManagerColumnsView`).
///
/// Esc, a click outside the panel, or (if set) choosing a tab shuts it.
@MainActor
final class ForkTabManager: NSObject {
    // MARK: - Mode

    nonisolated static let tabPasteboardType = NSPasteboard.PasteboardType("com.bengutteridge.phiplus.tabManagerTab")
    nonisolated static let bookmarkPasteboardType = NSPasteboard.PasteboardType("com.bengutteridge.phiplus.tabManagerBookmark")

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

    private static var managers: [ObjectIdentifier: ForkTabManager] = [:]
    private static var modeObserver: AnyCancellable?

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
                for controller in SpaceSessionControllersManager.shared.forkAllControllers {
                    if active {
                        controller.mainSplitViewController.setSidebarCollapsed(true, animated: true)
                    } else {
                        managers[ObjectIdentifier(controller)]?.close(animated: false)
                    }
                }
            }
    }

    private static func collapseAllSidebarsIfActive() {
        guard isLayoutActive else { return }
        for controller in SpaceSessionControllersManager.shared.forkAllControllers
        where !controller.mainSplitViewController.isSidebarCollapsed {
            controller.mainSplitViewController.setSidebarCollapsed(true, animated: false)
        }
    }

    private static var mainObserver: NSObjectProtocol?

    /// A window that opens (or is restored) while the layout is on shuts
    /// its sidebar as it comes forward.
    private static func observeWindows() {
        guard mainObserver == nil else { return }
        mainObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard isLayoutActive, let window = note.object as? NSWindow,
                      let controller = controller(for: window),
                      !controller.mainSplitViewController.isSidebarCollapsed else { return }
                controller.mainSplitViewController.setSidebarCollapsed(true, animated: false)
            }
        }
    }

    private static func manager(for controller: SpaceSessionController) -> ForkTabManager {
        let key = ObjectIdentifier(controller)
        if let existing = managers[key] { return existing }
        let manager = ForkTabManager(controller: controller)
        managers[key] = manager
        return manager
    }

    private static func controller(for window: NSWindow?) -> SpaceSessionController? {
        guard let window else { return nil }
        return SpaceSessionControllersManager.shared.findControllerWith(window: window)
    }

    /// ⌘S in the Floating Tabs layout.
    static func toggle(in window: NSWindow?) {
        guard let controller = controller(for: window) else { return }
        let manager = manager(for: controller)
        // ⌘S while holding ⌘ opened the panel: it stays, now as if ⌘S had
        // opened it, rather than shutting under the user.
        if manager.openedByCommand {
            manager.openedByCommand = false
            manager.search.focus()
            return
        }
        manager.isOpen ? manager.close(animated: true) : manager.open()
    }

    /// ⌘ held for the tab numbers: the panel opens to show them, and shuts
    /// again on letting go if ⌘ opened it.
    static func setCommandReveal(_ held: Bool, in window: NSWindow?) {
        guard let controller = controller(for: window) else { return }
        let manager = manager(for: controller)
        if held {
            guard !manager.isOpen else { return }
            // Opened for a look while ⌘ is held: the page keeps the keyboard.
            manager.open(focusesSearch: false)
            manager.openedByCommand = true
        } else if manager.openedByCommand {
            manager.openedByCommand = false
            manager.close(animated: true)
        }
    }

    /// The address bar is about to open: an open panel shuts, and an anchor
    /// inside it (its address field) is dropped so the address bar opens
    /// centred.
    static func omniboxWillOpen(in window: NSWindow?, anchor: NSView?) -> NSView? {
        guard let controller = controller(for: window),
              let manager = managers[ObjectIdentifier(controller)], manager.isOpen else { return anchor }
        let insidePanel = anchor.map { $0.isDescendant(of: manager.panel) } ?? false
        manager.close(animated: false)
        return insidePanel ? nil : anchor
    }

    /// The pointer reached the window's sidebar edge: the panel opens, or,
    /// already open, shuts.
    static func openFromEdge(in window: NSWindow?) {
        guard ForkSettings.tabManagerOpensFromEdge, let controller = controller(for: window) else { return }
        let manager = manager(for: controller)
        manager.isOpen ? manager.close(animated: true) : manager.open()
    }

    /// The top row's right-click menu: which buttons it shows, and how the
    /// panel opens and shuts.
    static func appendContextMenuItems(to menu: NSMenu) {
        menu.addItem(.separator())
        func toggle(_ title: String, _ key: String, _ isOn: Bool) {
            let item = NSMenuItem(title: title, action: #selector(MenuTarget.toggle(_:)), keyEquivalent: "")
            item.target = MenuTarget.shared
            item.representedObject = key
            item.state = isOn ? .on : .off
            menu.addItem(item)
        }
        toggle(NSLocalizedString("tabManager.menu.showTidy", value: "Show Tidy Tabs Button",
                   comment: "Floating Tabs panel - right-click menu item that shows or hides the Tidy Tabs button"),
               ForkSettings.Key.tabManagerShowsTidy, ForkSettings.tabManagerShowsTidy)
        toggle(NSLocalizedString("tabManager.menu.showClearAll", value: "Show Clear All Tabs Button",
                   comment: "Floating Tabs panel - right-click menu item that shows or hides the Clear All Tabs button"),
               ForkSettings.Key.tabManagerShowsClearAll, ForkSettings.tabManagerShowsClearAll)
        menu.addItem(.separator())
        toggle(NSLocalizedString("tabManager.menu.opensFromEdge", value: "Open from the Window's Edge",
                   comment: "Floating Tabs panel - right-click menu item: moving the pointer to the window's edge opens the panel"),
               ForkSettings.Key.tabManagerOpensFromEdge, ForkSettings.tabManagerOpensFromEdge)
        toggle(NSLocalizedString("tabManager.menu.transparent", value: "See-Through Panel",
                   comment: "Floating Tabs panel - right-click menu item: the tab panel is see-through by the Space theme's transparency"),
               ForkSettings.Key.tabManagerTransparent, ForkSettings.tabManagerTransparent)
        toggle(NSLocalizedString("tabManager.menu.closesOnChoice", value: "Close After Choosing a Tab",
                   comment: "Floating Tabs panel - right-click menu item: choosing a tab closes the panel"),
               ForkSettings.Key.tabManagerClosesOnChoice, ForkSettings.tabManagerClosesOnChoice)
    }

    private final class MenuTarget: NSObject {
        static let shared = MenuTarget()
        @objc func toggle(_ sender: NSMenuItem) {
            guard let key = sender.representedObject as? String else { return }
            let current = UserDefaults.standard.object(forKey: key) as? Bool ?? true
            UserDefaults.standard.set(!current, forKey: key)
        }
    }

    // MARK: - Panel

    private weak var controller: SpaceSessionController?
    private let overlay = EventBlockBgView()
    private let panel = ForkTabManagerPanelView()
    private let search = ForkTabManagerSearchView()
    private let tidyButton = SidebarCleanupButton(kind: .organize)
    private let clearButton = SidebarCleanupButton(kind: .clear)
    private let accessory = NSStackView()
    private var topBar: TopBarController?
    private var columns: ForkTabManagerColumnsView?
    private var miniPlayer: ForkTabManagerMiniPlayer?
    private var cancellables = Set<AnyCancellable>()
    private var openCancellables = Set<AnyCancellable>()
    private var keyMonitor: Any?
    private(set) var isOpen = false
    private var openedByCommand = false
    private var expandedFolders: Set<String> = []
    private var highlightedId: String?
    private var rebuildScheduled = false

    private var state: BrowserState? { controller?.browserState }

    private init(controller: SpaceSessionController) {
        self.controller = controller
        super.init()
        overlay.clickThroughOutside = { [weak self] in self?.panel }
        overlay.clickedThroughOutside = { [weak self] in
            DispatchQueue.main.async { self?.close(animated: true) }
        }
        search.onChange = { [weak self] _, _ in
            self?.highlightedId = nil
            self?.rebuild()
        }
        search.onSubmit = { [weak self] in self?.chooseHighlighted() }
        search.onCancel = { [weak self] in self?.close(animated: true) }
        search.onMove = { [weak self] step in self?.moveHighlight(by: step) }
        search.scopes = { [weak self] in self?.availableScopes() ?? [] }

        tidyButton.target = self
        tidyButton.action = #selector(tidyClicked)
        tidyButton.toolTip = NSLocalizedString("tabManager.tidy", value: "Tidy tabs",
            comment: "Floating Tabs panel - tooltip of the button that organizes the Space's tabs with AI")
        clearButton.target = self
        clearButton.action = #selector(clearClicked)
        clearButton.toolTip = NSLocalizedString("sidebar.separator.clearTabsTooltip", value: "Clear unselected tabs",
            comment: "Sidebar separator - Close background ordinary tabs, keeping the currently displayed tab or split")
        accessory.orientation = .horizontal
        accessory.alignment = .centerY
        accessory.spacing = 4
        accessory.addArrangedSubview(search)
        accessory.addArrangedSubview(tidyButton)
        accessory.addArrangedSubview(clearButton)
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        search.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for button in [tidyButton, clearButton] {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: SidebarCleanupButton.buttonSize),
                button.heightAnchor.constraint(equalToConstant: SidebarCleanupButton.buttonSize),
            ])
        }
    }

    // MARK: Open and close

    func open(focusesSearch: Bool = true) {
        guard let controller, !isOpen else { return }
        guard let host = controller.isHosted ? controller.shellSplit?.view : controller.contentViewController?.view else { return }
        isOpen = true
        buildIfNeeded()
        search.reset()
        highlightedId = nil
        overlay.frame = host.bounds
        overlay.autoresizingMask = [.width, .height]
        host.addSubview(overlay)
        if panel.superview !== overlay { overlay.addSubview(panel) }
        // The pinned tiles and Space picker fill in while the row is live,
        // and the panel's player takes the media.
        topBar?.setActive(true)
        miniPlayer?.setActive(true)
        observeWhileOpen()
        rebuild()
        updateButtons()
        positionPanel(in: host.bounds)
        panel.layoutSubtreeIfNeeded()
        animateIn()
        // The top row measures its zones once it has laid out: fit to it.
        DispatchQueue.main.async { [weak self] in self?.resizeToFit(animated: false) }
        if focusesSearch { search.focus() }
        installKeyMonitor()
    }

    func close(animated: Bool) {
        guard isOpen else { return }
        isOpen = false
        openedByCommand = false
        if let state { ForkPinnedLivePreview.controller(for: state).dismissForInteraction() }
        topBar?.setActive(false)
        miniPlayer?.setActive(false)
        openCancellables.removeAll()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        let finish = { [weak self] in
            guard let self, !self.isOpen else { return }
            self.overlay.removeFromSuperview()
            self.panel.alphaValue = 1
            self.panel.layer?.removeAnimation(forKey: "close")
            self.panel.layer?.transform = CATransform3DIdentity
        }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finish()
            return
        }
        animateOut(completion: finish)
    }

    /// A scale about the panel's centre.
    private func centredScale(_ scale: CGFloat) -> CATransform3D {
        let bounds = panel.bounds
        var transform = CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -bounds.midX, -bounds.midY, 0)
    }

    /// Opens with a springy grow from 90% and a quick fade, as a sheet of
    /// glass settling into place.
    private func animateIn() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = panel.layer else {
            panel.alphaValue = 1
            return
        }
        layer.removeAnimation(forKey: "close")
        panel.alphaValue = 0
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = centredScale(0.9)
        spring.toValue = CATransform3DIdentity
        spring.mass = 1
        spring.stiffness = 280
        spring.damping = 22
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "open")
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    /// Closes by shrinking a little as it fades.
    private func animateOut(completion: @escaping () -> Void) {
        guard let layer = panel.layer else {
            completion()
            return
        }
        layer.removeAnimation(forKey: "open")
        let shrink = CABasicAnimation(keyPath: "transform")
        shrink.fromValue = CATransform3DIdentity
        shrink.toValue = centredScale(0.94)
        shrink.duration = 0.18
        shrink.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.8, 0.6)
        shrink.fillMode = .forwards
        shrink.isRemovedOnCompletion = false
        layer.add(shrink, forKey: "close")
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: completion)
    }

    private func buildIfNeeded() {
        guard topBar == nil, let state else { return }
        let bar = TopBarController(browserState: state, tabManagerAccessory: accessory)
        topBar = bar
        let columns = ForkTabManagerColumnsView(state: state)
        columns.onChoose = { [weak self] item in self?.choose(item) }
        columns.onPreferredSizeChange = { [weak self] in self?.resizeToFit(animated: true) }
        columns.onExpandFolder = { [weak self] guid in
            self?.expandedFolders.insert(guid)
            self?.scheduleRebuild()
        }
        self.columns = columns
        panel.install(topRow: bar.view, columns: columns, themeSource: state.themeContext)
        if let media = controller?.mainSplitViewController.forkMediaController {
            let player = ForkTabManagerMiniPlayer(state: state, controller: media)
            player.onHeightChange = { [weak self, weak player] in
                guard let self, let player else { return }
                self.columns?.setBottomInset(player.reservedHeight)
                self.panel.needsLayout = true
                self.resizeToFit(animated: true)
            }
            miniPlayer = player
            panel.install(miniPlayer: player)
        }
        panel.applyTransparency(ForkSettings.tabManagerTransparent)

        // Buttons and transparency follow their settings while the panel lives.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in [ForkSettings.tabManagerShowsTidy, ForkSettings.tabManagerShowsClearAll] }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateButtons() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in ForkSettings.tabManagerTransparent }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] transparent in self?.panel.applyTransparency(transparent) }
            .store(in: &cancellables)
    }

    /// Rebuilds the columns when the Space's tabs, groups or folders change
    /// while the panel is up.
    private func observeWhileOpen() {
        guard let state else { return }
        openCancellables.removeAll()
        // A pinned tab chosen in the top row closes the panel, as a tab
        // chosen in the columns does.
        state.$focusingTab
            .dropFirst()
            .removeDuplicates { $0 === $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, ForkSettings.tabManagerClosesOnChoice,
                      let press = self.lastTopRowPress, Date().timeIntervalSince(press) < 1.5 else { return }
                self.lastTopRowPress = nil
                self.close(animated: true)
            }
            .store(in: &openCancellables)
        let changes: [AnyPublisher<Void, Never>] = [
            state.$normalTabs.map { _ in () }.eraseToAnyPublisher(),
            state.$groups.map { _ in () }.eraseToAnyPublisher(),
            state.$focusingTab.map { _ in () }.eraseToAnyPublisher(),
            state.bookmarkManager.$rootFolder.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes)
            .dropFirst(changes.count)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.scheduleRebuild() }
            .store(in: &openCancellables)
        // Tabs joining or leaving a group: each tab's own token.
        state.$normalTabs
            .map { tabs in Publishers.MergeMany(tabs.map { $0.$groupToken.dropFirst().map { _ in () } }) }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.scheduleRebuild() }
            .store(in: &openCancellables)
    }

    private func scheduleRebuild() {
        guard !rebuildScheduled else { return }
        rebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rebuildScheduled = false
            guard self.isOpen else { return }
            self.rebuild()
            self.updateButtons()
        }
    }

    /// When a press last landed in the top row: a pinned tab chosen there
    /// switches the focused tab right after.
    private var lastTopRowPress: Date?

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self, self.isOpen, event.window === self.panel.window else { return event }
            if event.type == .leftMouseDown {
                if let row = self.topBar?.view,
                   row.bounds.contains(row.convert(event.locationInWindow, from: nil)) {
                    self.lastTopRowPress = Date()
                }
                return event
            }
            // Esc from anywhere in the panel (a group's name field included).
            if event.keyCode == 53, self.search.textField.currentEditor() == nil {
                self.close(animated: true)
                return nil
            }
            return event
        }
    }

    // MARK: Placement

    /// Centred where the floating address bar opens, as wide as its columns
    /// (at least the address bar's 520pt) and as tall as its longest one,
    /// within the window.
    private func positionPanel(in bounds: NSRect) {
        let size = preferredPanelSize(in: bounds)
        let addressBoxHeight = OmniBoxContainerViewController.maxOmniBoxHeight
        // The floating address bar's top edge, raised only as much as a
        // taller panel needs to fit.
        let addressTop = (bounds.height + addressBoxHeight) / 2
        // A little above the address bar's own top edge.
        let top = min(bounds.height - 40, max(addressTop + 70, size.height + 40))
        let x = (bounds.width - size.width) / 2
        panel.frame = NSRect(x: x.rounded(), y: (top - size.height).rounded(), width: size.width, height: size.height)
    }

    private static let minimumHeight: CGFloat = 420

    private func preferredPanelSize(in bounds: NSRect) -> NSSize {
        let columnsWidth = columns?.preferredWidth ?? 0
        // The floating address bar's width, wider when the columns ask.
        let addressWidth = CGFloat(OmniBoxViewController.boxWidth)
        // Wide enough for the top row too, its tab search at a usable width.
        topBar?.view.layoutSubtreeIfNeeded()
        let rowWidth = topBar?.tabManagerRowWidth ?? 0
        let width = min(max(addressWidth, columnsWidth, rowWidth), max(min(addressWidth, bounds.width - 40), bounds.width - 80))
        let height = min(max(Self.minimumHeight,
                             ForkTabManagerPanelView.topRowHeight + (columns?.preferredHeight ?? 0)
                                + (miniPlayer?.reservedHeight ?? 0)),
                         max(OmniBoxContainerViewController.maxOmniBoxHeight, bounds.height - 120))
        return NSSize(width: width.rounded(), height: height.rounded())
    }

    private func resizeToFit(animated: Bool) {
        guard isOpen, let bounds = overlay.superview?.bounds else { return }
        let before = panel.frame
        positionPanel(in: bounds)
        let after = panel.frame
        guard animated, before != after, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        panel.frame = before
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            context.allowsImplicitAnimation = true
            panel.animator().frame = after
        }
    }

    // MARK: Content

    private func rebuild() {
        guard let state, let columns else { return }
        let query = search.query.trimmingCharacters(in: .whitespaces).lowercased()
        let scope = search.scope
        let searching = !query.isEmpty || scope != nil
        func matches(_ text: String?) -> Bool {
            query.isEmpty || (text?.lowercased().contains(query) ?? false)
        }
        func tabMatches(_ tab: Tab) -> Bool { matches(tab.title) || matches(tab.url) }

        var models: [ForkTabManagerColumnsView.ColumnModel] = []

        // Folders: the Space's bookmarks, folders first in their own order.
        let root = state.bookmarkManager.rootFolder
        var folderRoots: [Bookmark] = root.children
        var inFolderScope = false
        if case .folder(let guid)? = scope?.kind, let folder = Self.findFolder(guid, in: root) {
            folderRoots = [folder]
            inFolderScope = true
        }
        if scope == nil || inFolderScope {
            var rows: [ForkTabManagerItem] = []
            func walk(_ bookmarks: [Bookmark], depth: Int) {
                for bookmark in bookmarks {
                    if bookmark.isFolder {
                        let hasMatch = searching && !query.isEmpty && Self.folderContainsMatch(bookmark, matches)
                        if searching && !query.isEmpty && !hasMatch && !matches(bookmark.title) { continue }
                        let expanded = expandedFolders.contains(bookmark.guid) || hasMatch
                            || (inFolderScope && depth == 0)
                        rows.append(.folder(bookmark, depth: depth, expanded: expanded))
                        if expanded { walk(bookmark.children, depth: depth + 1) }
                    } else if !searching || query.isEmpty || matches(bookmark.title) || matches(bookmark.url) {
                        rows.append(.bookmark(bookmark, depth: depth))
                    }
                }
            }
            walk(folderRoots, depth: 0)
            if !rows.isEmpty || (!searching && !root.children.isEmpty) {
                models.append(.init(kind: .folders, items: rows))
            }
        }

        // Ungrouped tabs, then one column per group, in strip order.
        if scope == nil {
            let ungrouped = state.normalTabs.filter { $0.groupToken == nil && tabMatches($0) }
            if !ungrouped.isEmpty || !searching { models.append(.init(kind: .tabs, items: ungrouped.map { .tab($0) })) }
        }
        var seenGroups: [String] = []
        for tab in state.normalTabs {
            if let token = tab.groupToken, !seenGroups.contains(token) { seenGroups.append(token) }
        }
        for token in seenGroups {
            guard let group = state.groups[token] else { continue }
            if case .group(let scoped)? = scope?.kind, scoped != token { continue }
            if case .folder? = scope?.kind { continue }
            let members = state.normalTabs.filter { $0.groupToken == token && tabMatches($0) }
            if members.isEmpty && searching { continue }
            models.append(.init(kind: .group(token), items: members.map { .tab($0) }, group: group))
        }

        if highlightedId == nil, searching {
            highlightedId = models.lazy.flatMap(\.items).first(where: \.isChoosable)?.id
        }
        columns.apply(models, highlighted: searching ? highlightedId : nil)
        resizeToFit(animated: true)
    }

    private static func findFolder(_ guid: String, in folder: Bookmark) -> Bookmark? {
        for child in folder.children where child.isFolder {
            if child.guid == guid { return child }
            if let found = findFolder(guid, in: child) { return found }
        }
        return nil
    }

    private static func folderContainsMatch(_ folder: Bookmark, _ matches: (String?) -> Bool) -> Bool {
        folder.children.contains { child in
            child.isFolder
                ? (matches(child.title) || folderContainsMatch(child, matches))
                : (matches(child.title) || matches(child.url))
        }
    }

    /// Folders (nested ones too) and tab groups the search can narrow to.
    private func availableScopes() -> [ForkTabManagerSearchView.Scope] {
        guard let state else { return [] }
        var scopes: [ForkTabManagerSearchView.Scope] = []
        let folderColor = NSColor.systemBrown
        func walk(_ bookmarks: [Bookmark]) {
            for bookmark in bookmarks where bookmark.isFolder {
                scopes.append(.init(kind: .folder(bookmark.guid), name: bookmark.title, color: folderColor))
                walk(bookmark.children)
            }
        }
        walk(state.bookmarkManager.rootFolder.children)
        var seen = Set<String>()
        for tab in state.normalTabs {
            guard let token = tab.groupToken, seen.insert(token).inserted, let group = state.groups[token] else { continue }
            let members = state.normalTabs.filter { $0.groupToken == token }.count
            let name = group.title.isEmpty ? group.displayTitle(memberCount: members) : group.title
            scopes.append(.init(kind: .group(token), name: name, color: group.color.nsColor))
        }
        return scopes
    }

    // MARK: Choosing

    private func choose(_ item: ForkTabManagerItem) {
        guard let state else { return }
        switch item {
        case .folder(let folder, _, let expanded):
            if expanded { expandedFolders.remove(folder.guid) } else { expandedFolders.insert(folder.guid) }
            rebuild()
            return
        case .tab(let tab):
            state.clearGroupOverview()
            tab.webContentWrapper?.setAsActiveTab()
        case .bookmark(let bookmark, _):
            state.openBookmark(bookmark)
        }
        if ForkSettings.tabManagerClosesOnChoice { close(animated: true) }
    }

    private func chooseHighlighted() {
        guard let columns else { return }
        let items = columns.choosableItems
        let item = items.first { $0.id == highlightedId } ?? items.first
        if let item { choose(item) }
    }

    private func moveHighlight(by step: Int) {
        guard let columns else { return }
        let items = columns.choosableItems
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == highlightedId } ?? (step > 0 ? -1 : items.count)
        let next = min(max(current + step, 0), items.count - 1)
        highlightedId = items[next].id
        rebuild()
        columns.scrollToItem(id: items[next].id)
    }

    // MARK: Tidy and Clear All

    private func updateButtons() {
        guard let state else { return }
        // Shown whenever it is turned on; it only tidies once the Space has
        // enough tabs and Phi AI is on, and is dimmed until then.
        tidyButton.isHidden = !ForkSettings.tabManagerShowsTidy
        let canTidy = FarringdonOrganizer.canOrganizeTabs(in: state)
        tidyButton.isEnabled = canTidy
        tidyButton.alphaValue = canTidy ? 1 : 0.45
        clearButton.isHidden = !(ForkSettings.tabManagerShowsClearAll && state.canClearAllTabs)
    }

    @objc private func tidyClicked() {
        guard !tidyButton.isOrganizing else { return }
        FarringdonOrganizer.organizeFocusedWindow()
    }

    @objc private func clearClicked() {
        clearButton.playClearAnimation { [weak self] in
            self?.state?.clearAllTabs()
        }
    }
}

/// The panel: the floating address bar's glass and Space colour, the top
/// row along its top edge, and the columns below.
final class ForkTabManagerPanelView: NSView {
    static let topRowHeight: CGFloat = 46
    static let cornerRadius: CGFloat = 14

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
    private let rule = NSView()
    private weak var miniPlayer: ForkTabManagerMiniPlayer?
    private var themeObservation: AnyObject?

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
        rule.wantsLayer = true
        addSubview(rule)
        themeObservation = subscribe { [weak self] theme, appearance in
            guard let self else { return }
            self.currentTheme = (theme, appearance)
            self.rule.layer?.backgroundColor = ThemedColor.border.resolve(theme: theme, appearance: appearance).cgColor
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

    func install(miniPlayer: ForkTabManagerMiniPlayer) {
        miniPlayer.translatesAutoresizingMaskIntoConstraints = true
        addSubview(miniPlayer)
        self.miniPlayer = miniPlayer
        needsLayout = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private weak var topRow: NSView?
    private weak var columns: NSView?

    func install(topRow: NSView, columns: NSView, themeSource: BrowserThemeContext) {
        fill.subtreeThemeSource = themeSource
        subtreeThemeSource = themeSource
        topRow.translatesAutoresizingMaskIntoConstraints = true
        columns.translatesAutoresizingMaskIntoConstraints = true
        addSubview(topRow)
        addSubview(columns)
        self.topRow = topRow
        self.columns = columns
        needsLayout = true
    }

    override func layout() {
        super.layout()
        (glass ?? fill).frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        palette.frame = tint.bounds
        CATransaction.commit()
        topRow?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.topRowHeight - 2)
        rule.frame = NSRect(x: 12, y: Self.topRowHeight - 1, width: max(0, bounds.width - 24), height: 1)
        columns?.frame = NSRect(x: 0, y: Self.topRowHeight, width: bounds.width,
                                height: max(0, bounds.height - Self.topRowHeight))
        if let miniPlayer {
            // Its own little window: clear of the panel's corner, over the
            // columns, which keep room below for it.
            let width = ForkTabManagerMiniPlayer.width
            let height = miniPlayer.cardHeight
            // The stacked card's room sits past the card's right edge, so the
            // card itself keeps the same gap to the right as below.
            miniPlayer.frame = NSRect(x: bounds.width - ForkTabManagerMiniPlayer.margin - width
                                        + SidebarMediaPlayerView.panelStackPeek,
                                      y: bounds.height - ForkTabManagerMiniPlayer.margin - height,
                                      width: width, height: height)
        }
    }


    /// Clicks on the panel's own surface stay in it.
    override func mouseDown(with event: NSEvent) {}
    override var mouseDownCanMoveWindow: Bool { false }
}
