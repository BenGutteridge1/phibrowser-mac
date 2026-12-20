// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import Combine
import SwiftUI

/// Fork: the Floating Tabs card view (Settings › Floating Tabs › Card View).
/// Two panes float at the window's left, side by side: a narrow rail (the
/// top bar's row stood on end: back, forward and reload, the Spaces, pinned
/// tiles, folders, then the address bar's buttons, with search, Tidy and
/// Clear All at its foot) and the Space's tabs as two columns of cards
/// (`ForkTabCardsGridView`). A folder opens in a popup beside its button;
/// search opens a pane of its own beside the cards.
///
/// The pointer at the window's edge reveals the panes and they slip away
/// once it leaves them; ⌘S pins them open. Holding ⌘ and Ctrl-Tab show them
/// too, the latter lighting the card it would switch to.
@MainActor
final class ForkTabCardsPresenter: NSObject {
    enum Reason { case hover, pinned, command, tabSwitch }

    static let railWidth: CGFloat = 50
    static let searchWidth: CGFloat = 290
    static let gap: CGFloat = 6
    /// As far from the window's edge as the sidebar revealed on hover.
    static let edgeInset: CGFloat = FloatingSidebarHostViewController.floatingSidebarInset
    /// Clear of the traffic lights.
    static let topInset: CGFloat = 40
    static let bottomInset: CGFloat = FloatingSidebarHostViewController.floatingSidebarInset

    private static var style: ForkTabCardsGridView.Style { ForkSettings.tabManagerUsesCards ? .cards : .list }
    private static var tabsWidth: CGFloat { style == .cards ? 300 : 256 }

    private weak var controller: SpaceSessionController?
    private var state: BrowserState? { controller?.browserState }

    private let overlay = EventBlockBgView()
    private let host = ForkTabCardsHostView()
    private let railPane = ForkTabManagerPanelView()
    private let cardsPane = ForkTabManagerPanelView()
    private let searchPane = ForkTabManagerPanelView()
    private let folderPane = ForkTabManagerPanelView()
    private let search = ForkTabManagerSearchView()
    private var rail: ForkTabCardsRailView?
    private var grid: ForkTabCardsGridView?
    private var folderColumn: ForkTabManagerColumnView?
    private weak var openFolder: Bookmark?
    private weak var openFolderButton: NSView?
    private var expandedFolders: Set<String> = []

    private(set) var isOpen = false
    private(set) var reason: Reason = .hover
    private var isSearching = false
    private var searchHighlight: Int?
    private var cancellables = Set<AnyCancellable>()
    private var openCancellables = Set<AnyCancellable>()
    private var keyMonitor: Any?
    private var hoverTimer: Timer?
    private var pointerOutsideSince: Date?
    private var openedAt: Date?
    private var rebuildScheduled = false

    init(controller: SpaceSessionController) {
        self.controller = controller
        super.init()
        overlay.clickThroughOutside = { [weak self] in self?.host }
        overlay.clickedThroughOutside = { [weak self] in
            DispatchQueue.main.async { self?.close(animated: true) }
        }
        host.onPressInPanes = { [weak self] point in self?.pressInPanes(at: point) }
        search.onChange = { [weak self] _, _ in
            self?.searchHighlight = nil
            self?.rebuild()
        }
        search.onSubmit = { [weak self] in self?.chooseSearchHighlight() }
        search.onCancel = { [weak self] in self?.setSearching(false) }
        search.onMove = { [weak self] step in self?.moveSearchHighlight(by: step) }
        search.scopes = { [weak self] in self?.groupScopes() ?? [] }
    }

    // MARK: Entry points

    /// ⌘S: pins the panes open, or shuts pinned ones.
    func toggle() {
        if isOpen {
            if reason == .pinned {
                close(animated: true)
            } else {
                reason = .pinned
                stopHoverTracking()
            }
        } else {
            open(reason: .pinned)
        }
    }

    /// The pointer reached the window's edge.
    func edgeEntered() {
        guard !isOpen else { return }
        open(reason: .hover)
    }

    func setCommandReveal(_ held: Bool) {
        if held {
            guard !isOpen else { return }
            open(reason: .command)
        } else if isOpen, reason == .command {
            close(animated: true)
        }
    }

    /// Ctrl-Tab: the panes come up with `guid`'s card lit.
    func showTabSwitch(selected guid: Int) {
        if !isOpen { open(reason: .tabSwitch) }
        grid?.highlight(guid)
    }

    func highlightTabSwitch(_ guid: Int) {
        grid?.highlight(guid)
    }

    func endTabSwitch() {
        grid?.highlight(nil)
        if isOpen, reason == .tabSwitch { close(animated: true) }
    }

    func contains(_ view: NSView?) -> Bool {
        view.map { $0.isDescendant(of: host) } ?? false
    }

    // MARK: Open and close

    func open(reason: Reason) {
        guard let controller, !isOpen,
              let hostView = controller.isHosted ? controller.shellSplit?.view : controller.contentViewController?.view
        else { return }
        isOpen = true
        openedAt = Date()
        self.reason = reason
        buildIfNeeded()
        overlay.frame = hostView.bounds
        overlay.autoresizingMask = [.width, .height]
        host.frame = overlay.bounds
        host.autoresizingMask = [.width, .height]
        if host.superview !== overlay { overlay.addSubview(host) }
        hostView.addSubview(overlay)
        setSearching(false, animated: false)
        closeFolder(animated: false)
        rail?.setActive(true)
        installPlayer()
        observeWhileOpen()
        rebuild()
        layoutPanes()
        host.layoutSubtreeIfNeeded()
        animateIn()
        installKeyMonitor()
        if reason == .hover { startHoverTracking() }
    }

    func close(animated: Bool) {
        guard isOpen else { return }
        isOpen = false
        stopHoverTracking()
        if let state { ForkPinnedLivePreview.controller(for: state).dismissForInteraction() }
        rail?.setActive(false)
        openCancellables.removeAll()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if search.textField.currentEditor() != nil { host.window?.makeFirstResponder(nil) }
        let finish = { [weak self] in
            guard let self, !self.isOpen else { return }
            self.overlay.removeFromSuperview()
            for pane in self.panes { pane.layer?.removeAllAnimations(); pane.alphaValue = 1 }
            self.closeFolder(animated: false)
            self.setSearching(false, animated: false)
        }
        guard animated, !ForkTabCardsAnimation.isOff else {
            finish()
            return
        }
        animateOut(completion: finish)
    }

    private var panes: [ForkTabManagerPanelView] { [railPane, cardsPane, searchPane, folderPane] }

    /// Cards or list, from Settings.
    func styleChanged() {
        grid?.setStyle(Self.style)
        if isOpen {
            rebuild()
            layoutPanes()
        }
    }

    // MARK: Mini player

    /// While the layout is on, the window's mini player floats in its
    /// bottom-right corner (`ForkMiniPlayerWindow`).
    func installPlayer() {
        guard let controller else { return }
        ForkMiniPlayerWindow.attach(to: controller)
    }

    // MARK: Build

    /// Kept for the menu's life: its items target it.
    private lazy var menuHelper: TabAreaContextMenuHelper? = state.map { TabAreaContextMenuHelper(browserState: $0) }

    /// Right-click on the rail or between the tabs: the sidebar's tab area
    /// menu, with the rail's and the panes' own choices.
    private func areaMenu() -> NSMenu? {
        guard let menuHelper, let state else { return nil }
        let menu = NSMenu()
        menuHelper.populate(menu)
        if AgentSpaceManager.shared.isAgentOwned(state.spaceId) {
            menu.autoenablesItems = false
            menu.items.forEach { $0.isEnabled = false }
        }
        return menu
    }

    private func buildIfNeeded() {
        guard rail == nil, let state else { return }
        let rail = ForkTabCardsRailView(state: state)
        rail.onSearch = { [weak self] in self?.setSearching(!(self?.isSearching ?? true)) }
        rail.onFolder = { [weak self] folder, button in self?.toggleFolder(folder, from: button) }
        rail.onSpringFolder = { [weak self] folder, button in
            guard self?.openFolder !== folder else { return }
            self?.toggleFolder(folder, from: button)
        }
        rail.onChooseBookmark = { [weak self] bookmark in
            self?.state?.openBookmark(bookmark)
            self?.closeAfterChoosing()
        }
        rail.onLayoutChange = { [weak self] in self?.layoutPanes() }
        rail.onMenu = { [weak self] in self?.areaMenu() }
        self.rail = rail
        railPane.install(content: rail, themeSource: state.themeContext)

        let grid = ForkTabCardsGridView(state: state, style: Self.style)
        grid.onChoose = { [weak self] tab in self?.choose(tab) }
        grid.onContentHeightChange = { [weak self] in self?.layoutPanes() }
        grid.onBlankMenu = { [weak self] in self?.areaMenu() }
        self.grid = grid
        cardsPane.install(content: grid, themeSource: state.themeContext)

        searchPane.install(content: search, themeSource: state.themeContext, inset: NSEdgeInsets(top: 7, left: 8, bottom: 7, right: 8))

        let column = ForkTabManagerColumnView(kind: .folders, state: state)
        column.onChoose = { [weak self] item in self?.chooseInFolder(item) }
        column.onExpandFolder = { [weak self] guid in
            self?.expandedFolders.insert(guid)
            self?.scheduleRebuild()
        }
        folderColumn = column
        folderPane.install(content: column, themeSource: state.themeContext)

        for pane in panes {
            pane.applyTransparency(ForkSettings.tabManagerTransparent)
            host.addSubview(pane)
        }
        searchPane.isHidden = true
        folderPane.isHidden = true

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in ForkSettings.tabManagerTransparent }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] transparent in
                self?.panes.forEach { $0.applyTransparency(transparent) }
            }
            .store(in: &cancellables)
    }

    private func observeWhileOpen() {
        guard let state else { return }
        openCancellables.removeAll()
        let changes: [AnyPublisher<Void, Never>] = [
            state.$normalTabs.map { _ in () }.eraseToAnyPublisher(),
            // Folder tabs open and close outside the normal tabs.
            state.$tabs.map { _ in () }.eraseToAnyPublisher(),
            state.$groups.map { _ in () }.eraseToAnyPublisher(),
            state.$focusingTab.map { _ in () }.eraseToAnyPublisher(),
            state.bookmarkManager.$rootFolder.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes)
            .dropFirst(changes.count)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.scheduleRebuild() }
            .store(in: &openCancellables)
        state.$normalTabs
            .map { tabs in Publishers.MergeMany(tabs.map { $0.$groupToken.dropFirst().map { _ in () } }) }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.scheduleRebuild() }
            .store(in: &openCancellables)
        // A pinned tile or a Space chosen in the rail.
        state.$focusingTab
            .dropFirst()
            .removeDuplicates { $0 === $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, let press = self.lastRailPress, Date().timeIntervalSince(press) < 1.5 else { return }
                self.lastRailPress = nil
                self.closeAfterChoosing()
            }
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
        }
    }

    // MARK: Content

    private func rebuild() {
        guard let state, let grid else { return }
        rail?.reload()
        let query = isSearching ? search.query.trimmingCharacters(in: .whitespaces).lowercased() : ""
        // Tabs opened from the rail's folders lead, as the folders sit above
        // the tabs in the sidebar, each naming its folder.
        let folderTabs = ForkFolderTabs.all(in: state)
        var tabs = folderTabs.map(\.tab) + state.normalTabs
        if isSearching, case .group(let token)? = search.scope?.kind {
            tabs = tabs.filter { $0.groupToken == token }
        }
        if !query.isEmpty {
            tabs = tabs.filter {
                ($0.title.lowercased().contains(query)) || ($0.url?.lowercased().contains(query) ?? false)
            }
        }
        let filtering = isSearching && (!query.isEmpty || search.scope != nil)
        if filtering, searchHighlight == nil || !tabs.contains(where: { $0.guid == searchHighlight }) {
            searchHighlight = tabs.first?.guid
        }
        grid.folderNames = Dictionary(folderTabs.map { ($0.tab.guid, $0.folder.title) },
                                      uniquingKeysWith: { first, _ in first })
        grid.apply(tabs, highlighted: filtering ? searchHighlight : nil)
        if let folder = openFolder {
            if state.bookmarkManager.bookmark(withGuid: folder.guid) == nil {
                closeFolder(animated: true)
            } else {
                updateFolderColumn(folder)
            }
        }
    }

    private func groupScopes() -> [ForkTabManagerSearchView.Scope] {
        guard let state else { return [] }
        var seen = Set<String>()
        var scopes: [ForkTabManagerSearchView.Scope] = []
        for tab in state.normalTabs {
            guard let token = tab.groupToken, seen.insert(token).inserted, let group = state.groups[token] else { continue }
            let members = state.normalTabs.filter { $0.groupToken == token }.count
            let name = group.title.isEmpty ? group.displayTitle(memberCount: members) : group.title
            scopes.append(.init(kind: .group(token), name: name, color: group.color.nsColor))
        }
        return scopes
    }

    private func choose(_ tab: Tab) {
        state?.clearGroupOverview()
        tab.webContentWrapper?.setAsActiveTab()
        closeAfterChoosing()
    }

    /// Choosing shuts the panes when set, and always after Ctrl-Tab. Off,
    /// panes the pointer brought stay while it is over them and slip away
    /// once it leaves; ⌘-revealed ones go when ⌘ is let go.
    private func closeAfterChoosing() {
        guard isOpen else { return }
        if reason == .tabSwitch || ForkSettings.tabManagerClosesOnChoice { close(animated: true) }
    }

    // MARK: Search

    private func setSearching(_ searching: Bool, animated: Bool = true) {
        guard searching != isSearching || !animated else {
            if searching { search.focus() }
            return
        }
        isSearching = searching
        searchHighlight = nil
        if searching {
            search.reset()
            closeFolder(animated: true)
            searchPane.isHidden = false
            layoutPanes()
            if animated { slideIn(searchPane, delay: 0) }
            search.focus()
        } else {
            search.reset()
            if search.textField.currentEditor() != nil { host.window?.makeFirstResponder(nil) }
            if animated, !searchPane.isHidden {
                fadeOut(searchPane)
            } else {
                searchPane.isHidden = true
            }
        }
        rail?.setSearchActive(searching)
        if isOpen { rebuild() }
    }

    private func chooseSearchHighlight() {
        guard let grid else { return }
        let tab = grid.tabs.first { $0.guid == searchHighlight } ?? grid.tabs.first
        if let tab { choose(tab) }
    }

    private func moveSearchHighlight(by step: Int) {
        guard let grid, !grid.tabs.isEmpty else { return }
        let current = grid.tabs.firstIndex { $0.guid == searchHighlight } ?? (step > 0 ? -1 : grid.tabs.count)
        let next = min(max(current + step, 0), grid.tabs.count - 1)
        searchHighlight = grid.tabs[next].guid
        grid.highlight(searchHighlight)
    }

    // MARK: Folders

    private func toggleFolder(_ folder: Bookmark, from button: NSView) {
        if openFolder === folder {
            closeFolder(animated: true)
            return
        }
        if isSearching { setSearching(false) }
        let wasOpen = openFolder != nil
        openFolder = folder
        openFolderButton = button
        rail?.setOpenFolder(folder.guid)
        updateFolderColumn(folder)
        folderPane.isHidden = false
        layoutPanes()
        if !wasOpen { slideIn(folderPane, delay: 0) }
    }

    private func closeFolder(animated: Bool) {
        guard openFolder != nil || !folderPane.isHidden else { return }
        openFolder = nil
        openFolderButton = nil
        rail?.setOpenFolder(nil)
        if animated, !folderPane.isHidden {
            fadeOut(folderPane)
        } else {
            folderPane.isHidden = true
        }
    }

    /// The folder's own subtree, nested folders opening in place.
    private func updateFolderColumn(_ folder: Bookmark) {
        guard let folderColumn else { return }
        var rows: [ForkTabManagerItem] = []
        func walk(_ bookmarks: [Bookmark], depth: Int) {
            for bookmark in bookmarks {
                if bookmark.isFolder {
                    let expanded = expandedFolders.contains(bookmark.guid)
                    rows.append(.folder(bookmark, depth: depth, expanded: expanded))
                    if expanded { walk(bookmark.children, depth: depth + 1) }
                } else {
                    rows.append(.bookmark(bookmark, depth: depth))
                }
            }
        }
        walk(folder.children, depth: 0)
        folderColumn.update(items: rows, group: nil, highlighted: nil)
        folderRowCount = rows.count
        layoutPanes()
    }

    private var folderRowCount = 0

    private func chooseInFolder(_ item: ForkTabManagerItem) {
        switch item {
        case .folder(let folder, _, let expanded):
            if expanded { expandedFolders.remove(folder.guid) } else { expandedFolders.insert(folder.guid) }
            if let open = openFolder { updateFolderColumn(open) }
        case .bookmark(let bookmark, _):
            state?.openBookmark(bookmark)
            closeAfterChoosing()
        case .tab(let tab):
            choose(tab)
        }
    }

    // MARK: Placement

    /// The rail and the tabs side by side at the window's left, each as tall
    /// as it needs (within the window), top-aligned.
    private func layoutPanes() {
        let bounds = host.bounds
        guard bounds.height > 0 else { return }
        let top = Self.topInset
        let available = max(160, bounds.height - top - Self.bottomInset)
        // Each pane sits centred on the window's middle, kept clear of the
        // top bar and the bottom edge when it grows tall.
        func centredY(_ height: CGFloat) -> CGFloat {
            let y = ((bounds.height - height) / 2).rounded()
            return min(max(top, y), top + available - height)
        }
        let railHeight = min(available, max(120, rail?.preferredHeight ?? available))
        railPane.frame = NSRect(x: Self.edgeInset, y: centredY(railHeight), width: Self.railWidth, height: railHeight)
        let tabsX = railPane.frame.maxX + Self.gap
        let tabsWidth = min(Self.tabsWidth, max(180, bounds.width - tabsX - Self.gap - 20))
        let tabsHeight = railHeight
        cardsPane.frame = NSRect(x: tabsX, y: centredY(tabsHeight), width: tabsWidth, height: tabsHeight)
        // Search: its own pane beside the tabs, level with their top.
        searchPane.frame = NSRect(x: cardsPane.frame.maxX + Self.gap, y: cardsPane.frame.minY, width: Self.searchWidth, height: 40)
        // A folder: beside its button, over the tabs.
        if let button = openFolderButton, button.window != nil {
            let anchor = host.convert(button.bounds, from: button)
            // The rows, with as much space under them as over them.
            let rowHeight = (folderColumn?.rowHeight ?? 30) + 2
            let padding = ForkTabManagerColumnView.topPadding
            let wanted = padding * 2 + CGFloat(max(1, folderRowCount)) * rowHeight - 2
            let popupHeight = min(wanted, available - 10)
            var y = anchor.minY - 6
            y = min(max(top, y), top + available - popupHeight)
            folderPane.frame = NSRect(x: tabsX, y: y, width: 230, height: popupHeight)
        }
    }

    // MARK: Animation

    /// The panes come in from the window's edge (Settings › Floating Tabs ›
    /// Animation) as the sidebar revealed on hover does: on its spring, a
    /// plain slide, a fade, or at once.
    private func animateIn() {
        for pane in [railPane, cardsPane] {
            pane.layer?.removeAllAnimations()
            pane.alphaValue = 1
            appear(pane, delay: 0)
        }
    }

    /// The whole way from past the window's edge, as the hover sidebar.
    private static func offscreen(_ pane: NSView) -> CGFloat {
        -(pane.frame.maxX + 16)
    }

    private func appear(_ pane: NSView, delay: CFTimeInterval) {
        let style = ForkTabCardsAnimation.style
        guard let layer = pane.layer, style != .none else { return }
        let pace = ForkTabCardsAnimation.pace
        let begin = CACurrentMediaTime() + delay * pace
        switch style {
        case .spring:
            // The hover sidebar's own spring (FloatingSidebarHostViewController).
            let spring = CASpringAnimation(keyPath: "transform.translation.x")
            spring.stiffness = FloatingSidebarHostViewController.floatingSidebarSpringStiffness / (pace * pace)
            spring.damping = FloatingSidebarHostViewController.floatingSidebarSpringDamping / pace
            spring.mass = FloatingSidebarHostViewController.floatingSidebarSpringMass
            spring.fromValue = Self.offscreen(pane)
            spring.toValue = CGFloat(0)
            spring.duration = spring.settlingDuration
            spring.beginTime = begin
            spring.fillMode = .backwards
            layer.add(spring, forKey: "slideIn")
        case .slide:
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = Self.offscreen(pane)
            slide.toValue = CGFloat(0)
            slide.duration = ForkTabCardsAnimation.duration * pace
            slide.timingFunction = SidebarToggleAnimation.timingFunction
            slide.beginTime = begin
            slide.fillMode = .backwards
            layer.add(slide, forKey: "slideIn")
        case .fade:
            pane.alphaValue = 0
            let drift = CABasicAnimation(keyPath: "transform.translation.x")
            drift.fromValue = CGFloat(-10)
            drift.toValue = CGFloat(0)
            drift.duration = ForkTabCardsAnimation.duration * pace
            drift.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(drift, forKey: "slideIn")
            NSAnimationContext.runAnimationGroup { context in
                context.duration = ForkTabCardsAnimation.duration * pace
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                pane.animator().alphaValue = 1
            }
        case .none:
            return
        }
    }

    /// A pane shown while the others are up (search, a folder).
    /// They fade in with a short drift, as they fade out.
    private func slideIn(_ pane: NSView, delay: CFTimeInterval) {
        guard let layer = pane.layer, !ForkTabCardsAnimation.isOff else { return }
        let pace = ForkTabCardsAnimation.pace
        layer.removeAllAnimations()
        let drift = CABasicAnimation(keyPath: "transform.translation.x")
        drift.fromValue = CGFloat(-8)
        drift.toValue = CGFloat(0)
        drift.duration = 0.16 * pace
        drift.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(drift, forKey: "slideIn")
        pane.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16 * pace
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pane.animator().alphaValue = 1
        }
    }

    private func fade(from: CGFloat, to: CGFloat, duration: CFTimeInterval) -> CABasicAnimation {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = to
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return fade
    }

    private func fadeOut(_ pane: NSView) {
        let finish = { [weak self, weak pane] in
            guard let pane else { return }
            // Shown again while fading: keep it.
            if pane === self?.searchPane, self?.isSearching == true { pane.alphaValue = 1; return }
            if pane === self?.folderPane, self?.openFolder != nil { pane.alphaValue = 1; return }
            pane.isHidden = true
            pane.alphaValue = 1
        }
        guard !ForkTabCardsAnimation.isOff else { return finish() }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14 * ForkTabCardsAnimation.pace
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            pane.animator().alphaValue = 0
        }, completionHandler: finish)
    }

    /// Back out past the window's edge the way they came, as the hover
    /// sidebar leaves: an ease-in slide (or the fade reversed).
    private func animateOut(completion: @escaping () -> Void) {
        let style = ForkTabCardsAnimation.style
        guard style != .none else { return completion() }
        let pace = ForkTabCardsAnimation.pace
        let duration = (style == .fade ? ForkTabCardsAnimation.duration
            : FloatingSidebarHostViewController.floatingSidebarHideDuration) * pace
        let visible = panes.filter { !$0.isHidden }
        for view in visible {
            guard let layer = view.layer else { continue }
            layer.removeAllAnimations()
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = CGFloat(0)
            slide.toValue = style == .fade ? CGFloat(-10) : Self.offscreen(view)
            slide.duration = duration
            slide.timingFunction = CAMediaTimingFunction(name: .easeIn)
            slide.fillMode = .forwards
            slide.isRemovedOnCompletion = false
            layer.add(slide, forKey: "slideOut")
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            if style == .fade {
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                for view in visible { view.animator().alphaValue = 0 }
            }
        }, completionHandler: completion)
    }

    // MARK: Reveal on hover

    /// While the pointer's visit holds the panes up: they slip away a moment
    /// after it leaves them (and the window's edge), unless a drag, a menu
    /// or typing is under way.
    private func startHoverTracking() {
        stopHoverTracking()
        pointerOutsideSince = nil
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHover() }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func stopHoverTracking() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        pointerOutsideSince = nil
    }

    private func checkHover() {
        guard isOpen, reason == .hover, let window = host.window else { return stopHoverTracking() }
        let point = host.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let inside = point.x <= Self.edgeInset + 4
            || panes.contains { !$0.isHidden && $0.frame.insetBy(dx: -14, dy: -14).contains(point) }
            // A pinned tab's card, floating beside the panes, is in use while
            // the pointer is over it.
            || NSWindow.pointerIsOverChildWindow(of: window)
        // An extension popup keeps the keyboard until the browser window is
        // activated, so it would outlive the pointer leaving it. It holds
        // the panes only while the pointer is on it (above); left behind,
        // it closes with them, as the hover sidebar's does. Other attached
        // windows with the keyboard (the address bar's suggestions) hold.
        let popupOpen = NSWindow.attachedKeyWebPopup(of: window) == nil
            && NSWindow.keyWindowIsAttached(to: window)
        // A search in use (something typed, or a group picked) keeps the
        // panes up; an empty one doesn't, so hover-opened panes still slip away.
        let searchInUse = isSearching
            && (!search.query.trimmingCharacters(in: .whitespaces).isEmpty || search.scope != nil)
        let busy = NSEvent.pressedMouseButtons != 0 || isMenuTracking || searchInUse
        if inside || popupOpen || busy {
            pointerOutsideSince = nil
            return
        }
        let since = pointerOutsideSince ?? Date()
        pointerOutsideSince = since
        // As the hover sidebar: gone a moment after the pointer leaves, once
        // it has been up long enough to be seen.
        let shownFor = Date().timeIntervalSince(openedAt ?? .distantPast)
        if Date().timeIntervalSince(since) >= FloatingSidebarHostViewController.floatingSidebarHideDelay,
           shownFor >= FloatingSidebarHostViewController.floatingSidebarMinimumVisibleDuration {
            NSWindow.dismissAttachedWebPopup(of: window)
            close(animated: true)
        }
    }

    private var isMenuTracking: Bool {
        RunLoop.current.currentMode == .eventTracking
    }

    // MARK: Keys and presses

    private var lastRailPress: Date?

    private func pressInPanes(at point: NSPoint) {
        if railPane.frame.contains(point) { lastRailPress = Date() }
        // A press elsewhere in the panes shuts an open folder.
        if openFolder != nil, !folderPane.frame.contains(point),
           !(openFolderButton.map { host.convert($0.bounds, from: $0).contains(point) } ?? false) {
            closeFolder(animated: true)
        }
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.isOpen, event.window === self.host.window else { return event }
            guard event.keyCode == 53 else { return event }
            if self.isSearching {
                self.setSearching(false)
            } else if self.openFolder != nil {
                self.closeFolder(animated: true)
            } else {
                self.close(animated: true)
            }
            return nil
        }
    }
}

/// Holds the panes over the page: a hit outside them falls through to the
/// page (`EventBlockBgView.clickThroughOutside`), and it notes presses in
/// them.
final class ForkTabCardsHostView: NSView {
    var onPressInPanes: ((NSPoint) -> Void)?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit !== self else { return nil }
        if let hit, let type = NSApp.currentEvent?.type,
           type == .leftMouseDown || type == .rightMouseDown {
            onPressInPanes?(convert(point, from: superview))
        }
        return hit
    }
}

// MARK: - Rail

/// The top bar's row stood on end, top to bottom: back, forward and reload;
/// the Spaces; pinned tiles; the Space's folders and bookmarks; the address
/// bar's Reader, Copy Link, Send to Phone, Autoplay and Extensions buttons (each can be
/// turned off from the right-click menu). Search, Tidy, Clear All and Downloads sit at
/// its foot.
@MainActor
final class ForkTabCardsRailView: NSView {
    private weak var state: BrowserState?
    var onSearch: (() -> Void)?
    var onFolder: ((Bookmark, NSView) -> Void)?
    var onSpringFolder: ((Bookmark, NSView) -> Void)?
    var onChooseBookmark: ((Bookmark) -> Void)?
    var onLayoutChange: (() -> Void)?

    private let scrollView = NSScrollView()
    private let content = ForkFlippedView()
    private lazy var backButton = Self.button("chevron.left", size: 14) { [weak self] in self?.goBack() }
    private lazy var forwardButton = Self.button("chevron.right", size: 14) { [weak self] in self?.goForward() }
    private lazy var reloadButton = Self.button("arrow.clockwise", size: 14) { [weak self] in
        self?.state?.focusingTab?.reload()
    }
    private var spacesHost: NSHostingView<ForkRailSpacesView>?
    private weak var spacesSlot: SpaceWindowSlot?
    private let pinned: PinnedTabViewController
    private var pinnedHeight: CGFloat = 0
    private var folderButtons: [ForkRailFolderButton] = []
    private lazy var readerButton = Self.button("doc.plaintext", size: 14) { [weak self] in
        guard let self, let state = self.state, let tab = state.focusingTab else { return }
        state.toggleReaderView(for: tab, from: .addressBar)
    }
    private lazy var copyButton: HoverableButtonNSView = {
        let config = HoverableButtonConfig(
            imageSize: .init(width: 15, height: 15),
            systemName: "link",
            triggeredSystemName: "checkmark",
            symbolWeight: .medium,
            triggeredImageTintColor: .textPrimary,
            imageContentTransition: .symbolEffect(.replace, options: .speed(3)),
            triggeredRevertDelay: 1,
            hoverBackgroundColor: .hover,
            cornerRadius: 6
        )
        let button = HoverableButtonNSView(config: config) { [weak self] in self?.copyLink() }
        button.toolTip = NSLocalizedString("sidebar.addressBar.copyLinkButtonTooltip", value: "Copy Link", comment: "Sidebar address bar - Copy current page URL button tooltip")
        return button
    }()
    private lazy var sendToPhoneButton: HoverableButtonNSView = {
        let button = Self.button(ForkSendToPhone.symbol, size: 15) { [weak self] in
            guard let self else { return }
            ForkSendToPhone.toggle(from: self.sendToPhoneButton, state: self.state)
        }
        button.identifier = ForkSendToPhoneAnchor.buttonIdentifier
        button.toolTip = ForkSendToPhone.title
        button.setAccessibilityLabel(ForkSendToPhone.title)
        return button
    }()
    private lazy var autoplayAllowedButton = makeAutoplayButton("play")
    private lazy var autoplayRulesButton = makeAutoplayButton("play.slash")
    private let extensionsHost: ForkRailExtensionsHostingView
    private let downloadModel = DownloadButtonViewModel()
    private let downloadsHost: ThemedHostingView
    private lazy var searchButton = Self.button("magnifyingglass", size: 15) { [weak self] in self?.onSearch?() }
    private let tidyButton = SidebarCleanupButton(kind: .organize, iconSize: 26, tint: .textPrimary)
    private let clearButton = SidebarCleanupButton(kind: .clear, iconSize: 30, tint: .textPrimary)
    private var separators: [NSView] = []
    private var cancellables = Set<AnyCancellable>()
    private var tabCancellables = Set<AnyCancellable>()
    private var themeObservation: AnyObject?
    private var separatorColor: NSColor = .separatorColor

    override var isFlipped: Bool { true }

    init(state: BrowserState) {
        self.state = state
        pinned = PinnedTabViewController(state: state, hostVC: nil, style: .column)
        extensionsHost = ForkRailExtensionsHostingView(rootView: ExtensionPopoverButton(
            extensionManager: state.extensionManager, browserState: state))
        downloadModel.bindTo(state.downloadsManager)
        downloadsHost = ThemedHostingView(rootView: ForkRailDownloadButton(viewModel: downloadModel, state: state),
                                          themeSource: state.themeContext)
        super.init(frame: .zero)
        downloadsHost.sizingOptions = []

        scrollView.documentView = content
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.verticalScrollElasticity = .allowed
        scrollView.automaticallyAdjustsContentInsets = false
        addSubview(scrollView)

        pinned.enableContextMenuClickRouting()
        pinned.view.translatesAutoresizingMaskIntoConstraints = true
        pinned.$rowContentWidth
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] length in
                self?.pinnedHeight = length
                self?.needsLayout = true
            }
            .store(in: &cancellables)

        if state.participatesInSpaces, let slot = state.windowController?.slot {
            spacesSlot = slot
            let host = NSHostingView(rootView: ForkRailSpacesView(manager: SpaceManager.shared, slot: slot, usesDots: SpacesStripView.usesDots, onOpen: { _ in }))
            host.sizingOptions = []
            host.subtreeThemeSource = state.themeContext
            spacesHost = host
            host.rootView = makeSpacesView()
            slot.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.needsLayout = true }
                .store(in: &cancellables)
        }

        backButton.toolTip = NSLocalizedString("tabCards.back", value: "Back", comment: "Floating Tabs card view - rail button that goes back a page")
        forwardButton.toolTip = NSLocalizedString("tabCards.forward", value: "Forward", comment: "Floating Tabs card view - rail button that goes forward a page")
        reloadButton.toolTip = NSLocalizedString("tabCards.reload", value: "Reload", comment: "Floating Tabs card view - rail button that reloads the page")
        readerButton.toolTip = NSLocalizedString("sidebar.addressBar.readerViewButtonTooltip", value: "Reader View", comment: "Sidebar address bar - Reader View button tooltip")
        searchButton.toolTip = NSLocalizedString("tabCards.search", value: "Search tabs", comment: "Floating Tabs card view - rail button that opens the tab search")
        tidyButton.target = self
        tidyButton.action = #selector(tidyClicked)
        tidyButton.toolTip = NSLocalizedString("tabManager.tidy", value: "Tidy tabs",
            comment: "Floating Tabs panel - tooltip of the button that organizes the Space's tabs with AI")
        clearButton.target = self
        clearButton.action = #selector(clearClicked)
        clearButton.toolTip = NSLocalizedString("sidebar.separator.clearTabsTooltip", value: "Clear unselected tabs",
            comment: "Sidebar separator - Close background ordinary tabs, keeping the currently displayed tab or split")

        var views: [NSView] = [backButton, forwardButton, reloadButton, pinned.view,
                               readerButton, copyButton, sendToPhoneButton, autoplayAllowedButton, autoplayRulesButton, extensionsHost]
        if let spacesHost { views.append(spacesHost) }
        for view in views { content.addSubview(view) }
        for _ in 0..<6 {
            let line = NSView()
            line.wantsLayer = true
            content.addSubview(line)
            separators.append(line)
        }
        for view in [searchButton, tidyButton, clearButton, downloadsHost] { addSubview(view) }

        themeObservation = subscribe { [weak self] theme, appearance in
            guard let self else { return }
            self.separatorColor = ThemedColor.border.resolve(theme: theme, appearance: appearance)
            self.separators.forEach { $0.layer?.backgroundColor = self.separatorColor.cgColor }
        }

        state.$focusingTab
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tab in self?.bind(tab) }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateButtons() }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setActive(_ active: Bool) {
        pinned.setActive(active)
        if active { reload() }
    }

    // MARK: Buttons

    private static func button(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> HoverableButtonNSView {
        let config = HoverableButtonConfig(
            imageSize: .init(width: size, height: size),
            systemName: symbol,
            symbolWeight: .medium,
            hoverBackgroundColor: .hover,
            cornerRadius: 6
        )
        return HoverableButtonNSView(config: config, action: action)
    }

    private func makeAutoplayButton(_ symbol: String) -> HoverableButtonNSView {
        let button = Self.button(symbol, size: 15) { [weak self] in self?.toggleSiteAutoplay() }
        button.secondaryAction = { [weak self] in self?.showAutoplayMenu() }
        return button
    }

    private func bind(_ tab: Tab?) {
        tabCancellables.removeAll()
        guard let tab else {
            updateButtons()
            return
        }
        tab.$isReaderOfferable.combineLatest(tab.$url, tab.$canGoBack, tab.$canGoForward)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateButtons() }
            .store(in: &tabCancellables)
    }

    private func updateButtons() {
        let tab = state?.focusingTab
        backButton.isHidden = !ForkSettings.tabCardsShowsBack
        forwardButton.isHidden = !ForkSettings.tabCardsShowsForward
        reloadButton.isHidden = !ForkSettings.tabCardsShowsReload
        searchButton.isHidden = !ForkSettings.tabCardsShowsSearch
        // Icons or dots, as Settings › Spaces says.
        if spacesSlot != nil, spacesHost?.rootView.usesDots != SpacesStripView.usesDots {
            spacesHost?.rootView = makeSpacesView()
        }
        backButton.alphaValue = (tab?.canGoBack ?? false) ? 1 : 0.4
        forwardButton.alphaValue = (tab?.canGoForward ?? false) ? 1 : 0.4
        readerButton.isHidden = !(ForkSettings.tabCardsShowsReader && (tab?.isReaderOfferable ?? false))
        copyButton.isHidden = !ForkSettings.tabCardsShowsCopyLink || tab?.url == nil
        sendToPhoneButton.isHidden = !ForkSettings.showsSendToPhoneButton
        let site = ForkAutoplay.site(of: tab?.url)
        let showsAutoplay = ForkSettings.tabCardsShowsAutoplay && ForkSettings.autoplayControlEnabled && site != nil
        let allowed = site.map { ForkAutoplay.rule(for: $0) == .allow } ?? false
        autoplayAllowedButton.isHidden = !showsAutoplay || !allowed
        autoplayRulesButton.isHidden = !showsAutoplay || allowed
        let tooltip = allowed
            ? NSLocalizedString("sidebar.addressBar.autoplayAllowedTooltip", value: "Autoplay allowed on this site", comment: "Sidebar address bar - Autoplay button tooltip when the site may always autoplay; a click returns it to the autoplay rules")
            : NSLocalizedString("sidebar.addressBar.autoplayRulesTooltip", value: "Allow autoplay on this site", comment: "Sidebar address bar - Autoplay button tooltip when the site follows the autoplay rules; a click allows it")
        autoplayAllowedButton.toolTip = tooltip
        autoplayRulesButton.toolTip = tooltip
        extensionsHost.isHidden = !ForkSettings.tabCardsShowsExtensions
        downloadsHost.isHidden = !ForkSettings.tabCardsShowsDownloads
        tidyButton.isHidden = !ForkSettings.tabManagerShowsTidy
        if let state {
            let canTidy = FarringdonOrganizer.canOrganizeTabs(in: state)
            tidyButton.isEnabled = canTidy
            tidyButton.alphaValue = canTidy ? 1 : 0.45
            clearButton.isHidden = !(ForkSettings.tabManagerShowsClearAll && state.canClearAllTabs)
        }
        needsLayout = true
    }

    private func goBack() {
        guard let state else { return }
        if state.closePeekForBackForwardNavigation() { return }
        if state.closeReaderOverlayForBackForwardNavigation() { return }
        state.focusingTab?.goBack()
    }

    private func goForward() {
        guard let state else { return }
        if state.closePeekForBackForwardNavigation() { return }
        if state.closeReaderOverlayForBackForwardNavigation() { return }
        state.focusingTab?.goForward()
    }

    private func copyLink() {
        let tab = state?.focusingTab
        let urlString = state?.addressBarCopyURLString(for: tab) ?? BrowserState.copyURLString(forAddressBarShowing: tab)
        guard let urlString else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urlString, forType: .string)
    }

    private func toggleSiteAutoplay() {
        guard let tab = state?.focusingTab, let site = ForkAutoplay.site(of: tab.url) else { return }
        ForkAutoplay.setRule(ForkAutoplay.rule(for: site) == .allow ? nil : .allow, for: site, applyingTo: tab)
        updateButtons()
    }

    private func showAutoplayMenu() {
        let tab = state?.focusingTab
        let anchor = autoplayAllowedButton.isHidden ? autoplayRulesButton : autoplayAllowedButton
        Task { @MainActor in
            let status = tab == nil ? nil : await ForkAutoplay.status(of: tab!)
            ForkAutoplay.menu(for: tab, status: status)
                .popUp(positioning: nil, at: NSPoint(x: anchor.bounds.maxX + 4, y: 0), in: anchor)
        }
    }

    func setSearchActive(_ active: Bool) {
        searchButton.layer?.backgroundColor = active ? separatorColor.withAlphaComponent(0.5).cgColor : nil
        searchButton.layer?.cornerRadius = 6
    }

    func setOpenFolder(_ guid: String?) {
        for button in folderButtons { button.isOpen = button.folder?.guid == guid }
    }

    @objc private func tidyClicked() {
        guard !tidyButton.isOrganizing else { return }
        FarringdonOrganizer.organizeFocusedWindow()
    }

    @objc private func clearClicked() {
        clearButton.playClearAnimation { [weak self] in self?.state?.clearAllTabs() }
    }

    // MARK: Folders

    /// The Space's top-level folders and bookmarks, as the top bar shows them.
    func reload() {
        guard let state else { return }
        let items = state.bookmarkManager.rootFolder.children
        let ids = items.map(\.guid)
        if ids != folderButtons.compactMap({ $0.folder?.guid }) {
            folderButtons.forEach { $0.removeFromSuperview() }
            folderButtons = items.map { bookmark in
                let button = ForkRailFolderButton(bookmark: bookmark, state: state)
                button.onClick = { [weak self, weak button] in
                    guard let self, let button, let bookmark = button.folder else { return }
                    if bookmark.isFolder { self.onFolder?(bookmark, button) } else { self.onChooseBookmark?(bookmark) }
                }
                button.onSpring = { [weak self, weak button] in
                    guard let self, let button, let bookmark = button.folder, bookmark.isFolder else { return }
                    self.onSpringFolder?(bookmark, button)
                }
                content.addSubview(button)
                return button
            }
        } else {
            folderButtons.forEach { $0.refresh() }
        }
        updateButtons()
        needsLayout = true
    }

    // MARK: Layout

    /// The rail's whole height at its last layout: the pane fits to it.
    private(set) var preferredHeight: CGFloat = 0
    /// How far the "+" is out, 0 to 1: the rows below the Spaces sit that
    /// share of its room lower. Stepped each frame while it changes.
    private var plusProgress: CGFloat = 0
    private var plusTarget: CGFloat = 0
    private var plusTimer: ForkFrameTicker?
    private var plusFrom: CGFloat = 0
    private var plusStart: CFTimeInterval = 0
    private var plusDuration: CFTimeInterval = 0

    private func makeSpacesView() -> ForkRailSpacesView {
        ForkRailSpacesView(manager: SpaceManager.shared, slot: spacesSlot!, usesDots: SpacesStripView.usesDots) { [weak self] open in
            self?.setSpacesOpen(open)
        }
    }

    /// The "+" opens beneath the Spaces and what follows slides down to make
    /// room, within the rail's height (which keeps room for it), then back.
    /// Eased in and out over the same time as the "+" fades.
    private func setSpacesOpen(_ open: Bool) {
        let target: CGFloat = open ? 1 : 0
        guard target != plusTarget else { return }
        plusTarget = target
        plusTimer?.invalidate()
        plusTimer = nil
        guard !ForkTabCardsAnimation.isOff else {
            plusProgress = target
            needsLayout = true
            return
        }
        plusFrom = plusProgress
        plusStart = CACurrentMediaTime()
        plusDuration = ForkRailSpacesView.revealDuration * ForkTabCardsAnimation.pace * Double(abs(target - plusFrom))
        plusTimer = ForkFrameTicker.start(for: self) { [weak self] ticker in
            MainActor.assumeIsolated { self?.stepPlus(at: ticker.timestamp) }
        }
        stepPlus(at: plusStart)
    }

    private func stepPlus(at time: CFTimeInterval) {
        let t = plusDuration > 0 ? min(1, max(0, (time - plusStart) / plusDuration)) : 1
        // Ease in and out, as SwiftUI's easeInOut fades the "+".
        let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        plusProgress = plusFrom + (plusTarget - plusFrom) * CGFloat(eased)
        needsLayout = true
        layoutSubtreeIfNeeded()
        if t >= 1 {
            plusTimer?.invalidate()
            plusTimer = nil
        }
    }

    private func place(_ view: NSView, _ frame: NSRect) {
        if view.frame != frame { view.frame = frame }
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let button: CGFloat = 34
        func centred(_ view: NSView, y: CGFloat, size: NSSize) {
            place(view, NSRect(x: ((width - size.width) / 2).rounded(), y: y, width: size.width, height: size.height))
        }
        // Foot, bottom up: Downloads, Clear All, Tidy, search.
        let footViews = [downloadsHost, clearButton, tidyButton, searchButton].filter { !$0.isHidden }
        var foot = bounds.height - 6
        for view in footViews {
            let size = NSSize(width: button, height: button)
            foot -= size.height
            centred(view, y: foot, size: size)
            foot -= 4
        }
        let footHeight = bounds.height - foot
        scrollView.frame = NSRect(x: 0, y: 0, width: width, height: max(0, foot - 2))

        var y: CGFloat = 6
        var separatorIndex = 0
        var needsSeparator = false
        func separator() {
            guard needsSeparator, separatorIndex < separators.count else { return }
            place(separators[separatorIndex], NSRect(x: 12, y: y + 3, width: width - 24, height: 1))
            separatorIndex += 1
            y += 7
        }
        let navigation = [backButton, forwardButton, reloadButton].filter { !$0.isHidden }
        for view in navigation {
            centred(view, y: y, size: NSSize(width: button, height: button))
            y += button + 2
        }
        needsSeparator = !navigation.isEmpty
        // Room the "+" takes while it's out, kept in the rail's height always.
        var plusRoom: CGFloat = 0
        if let spacesHost {
            let spaces = spacesSlot?.presentedSpaces ?? []
            let count = spaces.count
            let shows = count > 1 && PhiPreferences.GeneralSettings.spacesFeatureEnabled.loadValue()
            spacesHost.isHidden = !shows
            if shows {
                separator()
                plusRoom = ForkRailSpacesView.plusRoom
                let height = ForkRailSpacesView.height(spaces: spaces, usesDots: SpacesStripView.usesDots, isOpen: false)
                    + (plusRoom * plusProgress).rounded()
                centred(spacesHost, y: y, size: NSSize(width: button + 4, height: height))
                y += height + 2
                needsSeparator = true
            }
        }
        if pinnedHeight > 0 {
            separator()
            pinned.view.isHidden = false
            centred(pinned.view, y: y, size: NSSize(width: PinnedTabLayout.RowMetrics.tileWidth, height: pinnedHeight))
            y += pinnedHeight + 4
            needsSeparator = true
        } else {
            pinned.view.isHidden = true
        }
        if !folderButtons.isEmpty {
            separator()
            for folder in folderButtons {
                centred(folder, y: y, size: NSSize(width: button + 2, height: button))
                y += button + 2
            }
            needsSeparator = true
        }
        let address = [readerButton, copyButton, sendToPhoneButton, autoplayAllowedButton, autoplayRulesButton, extensionsHost]
            .filter { !$0.isHidden }
        if !address.isEmpty {
            separator()
            for view in address {
                centred(view, y: y, size: NSSize(width: button, height: button))
                y += button + 2
            }
        }
        for line in separators[separatorIndex...] { line.frame = .zero }
        content.frame = NSRect(x: 0, y: 0, width: width, height: max(y + 4, scrollView.bounds.height))
        let preferred = (y + 4 + footHeight + plusRoom - (plusRoom * plusProgress).rounded()).rounded(.up)
        if abs(preferred - preferredHeight) > 0.5 {
            preferredHeight = preferred
            DispatchQueue.main.async { [weak self] in self?.onLayoutChange?() }
        }
    }

    // MARK: Menu

    /// The sidebar's tab area menu (New Tab, New Folder, Layout Mode, the
    /// Space's options), with the rail's and the panes' own choices.
    var onMenu: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        onMenu?()
    }
}

final class ForkFlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class ForkRailExtensionsHostingView: NSHostingView<ExtensionPopoverButton> {
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }
    override var mouseDownCanMoveWindow: Bool { false }
}

/// The top bar's Downloads button: its progress ring, and the downloads
/// list beside the rail.
struct ForkRailDownloadButton: View {
    @ObservedObject var viewModel: DownloadButtonViewModel
    let state: BrowserState
    @State private var isShown = false

    var body: some View {
        DownloadButtonView(viewModel: viewModel, onTap: { isShown.toggle() })
            .help(NSLocalizedString("browser.headerMoreMenu.downloadsAction", value: "Downloads", comment: "Header more menu - Downloads action"))
            .popover(isPresented: $isShown, arrowEdge: .trailing) {
                if let manager = viewModel.downloadsManager {
                    DownloadsListView(downloadsManager: manager) {
                        isShown = false
                        guard let owner = state.windowController,
                              let source = owner.window?.contentView else { return }
                        owner.showLibrary(from: source, section: .downloads)
                    }
                    .frame(width: 340, height: 317)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The Spaces, one above another, as icons or dots (Settings › Spaces): a
/// click switches to the Space. Under the pointer the column opens to show
/// "+" for a new Space.
struct ForkRailSpacesView: View {
    @ObservedObject var manager: SpaceManager
    @ObservedObject var slot: SpaceWindowSlot
    @ObservedObject private var agents: AgentSpaceManager = .shared
    let usesDots: Bool
    let onOpen: (Bool) -> Void
    @State private var hoveredId: String?
    @State private var isOpen = false

    static func rowHeight(usesDots: Bool) -> CGFloat { usesDots ? 18 : 34 }

    @ViewBuilder
    private func agentIcon(_ badge: AgentDriverBadge, size: CGFloat) -> some View {
        Group {
            if let asset = badge.assetName {
                // Brand assets carry padding around their ink.
                Image(asset).renderingMode(.template).resizable().scaledToFit()
                    .frame(width: size / AgentDriverBadge.assetInkRatio, height: size / AgentDriverBadge.assetInkRatio)
            } else {
                Image(systemName: badge.symbol).resizable().scaledToFit()
                    .frame(width: size, height: size)
            }
        }
        .foregroundStyle(Color.primary)
    }
    static let plusHeight: CGFloat = 28
    /// The "+" and the gap above it.
    static let plusRoom: CGFloat = plusHeight + 2
    static let revealDuration: CFTimeInterval = 0.22

    /// The space the agent-group rule takes: 5pt either side of its 1pt line.
    static let agentGroupDividerHeight: CGFloat = 11

    /// Whether an agent Space follows a user Space, which the rule divides.
    static func agentGroupDividers(in spaces: [Space]) -> Int {
        spaces.indices.dropFirst().filter { spaces[$0].isAnyAgentSpace && !spaces[$0 - 1].isAnyAgentSpace }.count
    }

    static func height(spaces: [Space], usesDots: Bool, isOpen: Bool) -> CGFloat {
        let row = rowHeight(usesDots: usesDots)
        let dividers = agentGroupDividers(in: spaces)
        let items = spaces.count + dividers
        return CGFloat(spaces.count) * row + CGFloat(dividers) * agentGroupDividerHeight
            + CGFloat(max(0, items - 1)) * 2 + (isOpen ? plusRoom : 0)
    }

    private var revealAnimation: Animation? {
        ForkTabCardsAnimation.isOff ? nil
            : .easeInOut(duration: Self.revealDuration * ForkTabCardsAnimation.pace)
    }

    var body: some View {
        let spaces = slot.presentedSpaces
        let closedHeight = Self.height(spaces: spaces, usesDots: usesDots, isOpen: false)
        VStack(spacing: 2) {
            ForEach(Array(spaces.enumerated()), id: \.element.spaceId) { index, space in
                if index > 0, space.isAnyAgentSpace, !spaces[index - 1].isAnyAgentSpace {
                    SpacesAgentGroupRule(isVertical: false)
                        .padding(.vertical, 5)
                }
                let isActive = space.spaceId == slot.activeSpaceId
                Button {
                    slot.activate(spaceId: space.spaceId, userInitiated: true)
                } label: {
                    Group {
                        if let task = agents.tasksBySpaceId[space.spaceId] {
                            // An agent at work: its logo, as the sidebar's Space
                            // strip shows it, over the Space's stored robot.
                            agentIcon(AgentDriverBadge.make(agentName: task.agentName, origin: task.origin),
                                      size: usesDots ? 12 : 16)
                                .opacity(usesDots && !isActive && hoveredId != space.spaceId ? 0.6 : 1)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.primary.opacity(usesDots ? 0 : (isActive ? 0.13 : (hoveredId == space.spaceId ? 0.07 : 0))))
                                        .frame(width: 32, height: 32)
                                )
                        } else if usesDots {
                            Circle()
                                .fill(Color.primary.opacity(isActive ? 0.9 : (hoveredId == space.spaceId ? 0.55 : 0.3)))
                                .frame(width: isActive ? 8 : 7, height: isActive ? 8 : 7)
                        } else {
                            SpaceIconView(storedValue: space.iconName, size: 16, symbolWeight: .semibold, tint: .primary)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.primary.opacity(isActive ? 0.13 : (hoveredId == space.spaceId ? 0.07 : 0)))
                                        .frame(width: 32, height: 32)
                                )
                        }
                    }
                    .frame(width: 34, height: Self.rowHeight(usesDots: usesDots))
                    .contentShape(Rectangle())
                    .animation(.easeOut(duration: 0.12), value: isActive)
                    .animation(.easeOut(duration: 0.12), value: hoveredId)
                }
                .buttonStyle(.plain)
                .onHover { hovering in hoveredId = hovering ? space.spaceId : (hoveredId == space.spaceId ? nil : hoveredId) }
                .help(space.name)
            }
        }
        // The Spaces keep their own height; the "+" sits just below them,
        // in the room the rail opens for it, and takes none of theirs.
        .frame(height: closedHeight, alignment: .top)
        .overlay(alignment: .top) {
            Button {
                CreateSpacePanel.requestCreation(initialProfileId: slot.presentedSpaces.first { $0.spaceId == slot.activeSpaceId }?.profileId)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 28, height: Self.plusHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(hoveredId == "+" ? 0.07 : 0))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in hoveredId = hovering ? "+" : (hoveredId == "+" ? nil : hoveredId) }
            .help(NSLocalizedString("sidebar.spacesStrip.addSpaceButtonTooltip", value: "New Space", comment: "Tooltip for the add-Space button in the sidebar Spaces strip"))
            .opacity(isOpen ? 1 : 0)
            .scaleEffect(isOpen ? 1 : 0.7)
            .allowsHitTesting(isOpen)
            .offset(y: closedHeight + 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(revealAnimation) { isOpen = hovering }
            onOpen(hovering)
        }
    }
}

/// One of the Space's top-level folders (Phi's folder icon) or bookmarks
/// (its icon). A folder opens its popup; a tab or bookmark dropped on it
/// joins it, and a drag resting on it opens it.
final class ForkRailFolderButton: NSView {
    private(set) weak var folder: Bookmark?
    private weak var state: BrowserState?
    private let folderIcon = BookmarkFolderIconView()
    private let icon = NSImageView()
    private var theme: (theme: Theme, appearance: Appearance)?
    private var themeObservation: AnyObject?
    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { updateFill() } }
    private var isDropTarget = false { didSet { updateFill() } }
    private var springWork: DispatchWorkItem?
    var isOpen = false { didSet { updateFill(); renderIcon() } }
    var onClick: (() -> Void)?
    var onSpring: (() -> Void)?
    /// One dot under the folder for each of its open tabs.
    private let openDots = ForkRailOpenDots()

    init(bookmark: Bookmark, state: BrowserState) {
        folder = bookmark
        self.state = state
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(folderIcon)
        addSubview(icon)
        toolTip = bookmark.title
        themeObservation = subscribe { [weak self] theme, appearance in
            self?.theme = (theme, appearance)
            self?.renderIcon()
            self?.updateFill()
        }
        registerForDraggedTypes([ForkTabManager.tabPasteboardType, ForkTabManager.bookmarkPasteboardType])
        addSubview(openDots)
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refresh() {
        guard let folder else { return }
        toolTip = folder.title
        let open = folder.isFolder ? state.map { ForkFolderTabs.openTabs(in: folder, state: $0).count } ?? 0 : 0
        openDots.count = open
        needsLayout = true
        folderIcon.isHidden = !folder.isFolder
        icon.isHidden = folder.isFolder
        if folder.isFolder {
            renderIcon()
        } else {
            icon.setFavicon(for: folder.url, configuration: FaviconConfiguration(cornerRadius: 3))
        }
    }

    private func renderIcon() {
        guard let folder, folder.isFolder, let theme else { return }
        folderIcon.render(iconName: folder.folderIconName, isExpanded: isOpen,
                          usesStaticSnapshotIcon: false, theme: theme.theme, appearance: theme.appearance)
    }

    private func updateFill() {
        let fill: NSColor? = isDropTarget || isOpen
            ? NSColor(resource: .sidebarTabSelected)
            : (isHovered ? NSColor(resource: .sidebarTabHovered) : nil)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill?.cgColor
        }
    }

    override func layout() {
        super.layout()
        // Larger than the sidebar's 20 pt: the animation's padding leaves a
        // smaller folder than the rail's other icons, and its glyph unread.
        let folderSize: CGFloat = 22
        folderIcon.frame = NSRect(x: (bounds.width - folderSize) / 2, y: (bounds.height - folderSize) / 2,
                                  width: folderSize, height: folderSize)
        icon.frame = NSRect(x: (bounds.width - 16) / 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
        // Along the bottom edge, under the folder, like the Dock's.
        let dotsHeight: CGFloat = ForkRailOpenDots.diameter
        openDots.frame = NSRect(x: 0, y: isFlipped ? bounds.height - dotsHeight - 1 : 1,
                                width: bounds.width, height: dotsHeight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    /// Right-click: the folder's or bookmark's own menu (Rename, Delete…).
    override func menu(for event: NSEvent) -> NSMenu? {
        ForkTabManager.bookmarkMenu(for: folder)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Drops

    private func acceptsDrag(_ info: NSDraggingInfo) -> Bool {
        guard let folder, folder.isFolder else { return false }
        if info.draggingPasteboard.string(forType: ForkTabManager.tabPasteboardType) != nil { return true }
        if let guid = info.draggingPasteboard.string(forType: ForkTabManager.bookmarkPasteboardType),
           let bookmark = state?.bookmarkManager.bookmark(withGuid: guid) {
            return bookmark !== folder && bookmark.parent !== folder
        }
        return false
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsDrag(sender) else { return [] }
        isDropTarget = true
        springWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onSpring?() }
        springWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsDrag(sender) ? .move : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTarget = false
        springWork?.cancel()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isDropTarget = false
        springWork?.cancel()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropTarget = false
        springWork?.cancel()
        guard let folder, folder.isFolder, let state else { return false }
        let board = sender.draggingPasteboard
        if let guid = board.string(forType: ForkTabManager.tabPasteboardType).flatMap(Int.init),
           let tab = state.normalTabs.first(where: { $0.guid == guid }) {
            if !state.addSplitBookmarkFromTab(tab, toFolderGuid: folder.guid) {
                _ = state.moveNormalTab(tabId: tab.guid, toBookmark: folder.guid, index: nil)
            }
            return true
        }
        if let guid = board.string(forType: ForkTabManager.bookmarkPasteboardType),
           let bookmark = state.bookmarkManager.bookmark(withGuid: guid) {
            state.bookmarkManager.moveBookmark(bookmark, to: folder)
            return true
        }
        return false
    }
}

/// Fork: how Floating Tabs' panes come and go (Settings › Floating Tabs).
enum ForkTabCardsAnimation {
    enum Style: String, CaseIterable { case spring, slide, fade, none }

    static var style: Style {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return .none }
        return Style(rawValue: ForkSettings.tabPanesAnimation) ?? .spring
    }

    /// Multiplies durations: below 1 is quicker.
    static var pace: Double { ForkSettings.tabPanesAnimationSpeed }

    static var isOff: Bool { style == .none }

    /// The panes' time to come or go at normal speed.
    static let duration: CFTimeInterval = 0.2
}

/// Tabs opened from the bookmarks in the rail's folders. Phi keeps them out
/// of the normal tabs, so Floating Tabs shows them itself: as a count on
/// their folder's rail button, and as cards naming the folder.
@MainActor
enum ForkFolderTabs {
    /// The live tab of an opened bookmark: a split bookmark's first pane,
    /// else the tab bound to it (as the sidebar's bookmark row finds it).
    static func tab(for bookmark: Bookmark, in state: BrowserState) -> Tab? {
        if let splitId = state.splitBookmarkBindings[bookmark.guid],
           let group = state.splits.first(where: { $0.id == splitId }),
           let first = group.tabIds.first {
            return state.tabs.first { $0.guid == first }
        }
        guard bookmark.isOpened else { return nil }
        if bookmark.chromiumTabGuid != -1,
           let tab = state.tabs.first(where: { $0.guid == bookmark.chromiumTabGuid }) {
            return tab
        }
        return state.tabs.first { $0.guidInLocalDB == bookmark.guid && state.splitGroup(forTabId: $0.guid) == nil }
    }

    /// The open tabs from `folder`'s bookmarks, its subfolders' included.
    static func openTabs(in folder: Bookmark, state: BrowserState) -> [Tab] {
        var out: [Tab] = []
        func walk(_ item: Bookmark) {
            for child in item.children {
                if child.isFolder { walk(child) } else if let tab = tab(for: child, in: state) { out.append(tab) }
            }
        }
        walk(folder)
        return out
    }

    /// Every open folder tab with the rail folder it belongs to, in the
    /// rail's order.
    static func all(in state: BrowserState) -> [(tab: Tab, folder: Bookmark)] {
        var seen = Set<Int>()
        var out: [(tab: Tab, folder: Bookmark)] = []
        for folder in state.bookmarkManager.rootFolder.children where folder.isFolder {
            for tab in openTabs(in: folder, state: state) where !seen.contains(tab.guid) {
                seen.insert(tab.guid)
                out.append((tab, folder))
            }
        }
        return out
    }
}

/// A row of white dots, one per open tab, hidden at zero.
final class ForkRailOpenDots: NSView {
    static let diameter: CGFloat = 3.5
    static let spacing: CGFloat = 2.5
    /// More than this and the row would run past the folder.
    static let maxDots = 5

    private var fill = NSColor.white
    private var themeObservation: AnyObject?

    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            isHidden = count == 0
            toolTip = count == 1 ? "1 tab open" : "\(count) tabs open"
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        themeObservation = subscribe { [weak self] theme, appearance in
            // White on a dark rail; a light rail would lose it, so dark there.
            self?.fill = appearance.isDark ? .white : NSColor.black.withAlphaComponent(0.7)
            self?.needsDisplay = true
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let dots = min(count, Self.maxDots)
        guard dots > 0 else { return }
        let d = Self.diameter
        let width = CGFloat(dots) * d + CGFloat(dots - 1) * Self.spacing
        var x = (bounds.width - width) / 2
        let y = (bounds.height - d) / 2
        fill.setFill()
        for _ in 0..<dots {
            NSBezierPath(ovalIn: NSRect(x: x, y: y, width: d, height: d)).fill()
            x += d + Self.spacing
        }
    }
}
