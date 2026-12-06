// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit

final class TabAreaContextMenuHelper: NSObject {

    private weak var browserState: BrowserState?
    private let isHorizontalLayout: Bool
    /// Holds the button-visibility preferences the submenus toggle.
    private let defaults: UserDefaults

    init(browserState: BrowserState, isHorizontalLayout: Bool = false, defaults: UserDefaults = .standard) {
        self.browserState = browserState
        self.isHorizontalLayout = isHorizontalLayout
        self.defaults = defaults
    }

    func populate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(makeNewTabItem())

        menu.addItem(NSMenuItem(
            title: NSLocalizedString("common.tabAreaContextMenu.reopenClosedTabAction", value: "Reopen Closed Tab", comment: "Tab area context menu - Reopen the last closed tab"),
            action: #selector(reopenClosedTab),
            keyEquivalent: "t"
        ).configured { $0.keyEquivalentModifierMask = [.command, .shift]; $0.target = self })

        // Bookmark writes are unavailable off-the-record, so incognito
        // windows skip the folder/bookmark block entirely.
        if browserState?.isIncognito != true {
            menu.addItem(.separator())

            menu.addItem(makeNewFolderItem())

            let hasBookmarkableTabs = browserState?.normalTabs.contains { !$0.isLocalPage } ?? false
            menu.addItem(NSMenuItem(
                title: NSLocalizedString("common.tabAreaContextMenu.bookmarkAllTabsAction", value: "Bookmark All Tabs", comment: "Tab area context menu - Bookmark all open tabs"),
                action: hasBookmarkableTabs ? #selector(bookmarkAllTabs) : nil,
                keyEquivalent: "d"
            ).configured { $0.keyEquivalentModifierMask = [.command, .shift]; $0.target = self })
        }

        menu.addItem(.separator())

        let layoutItem = NSMenuItem(
            title: NSLocalizedString("common.tabAreaContextMenu.layoutModeSubmenu", value: "Layout Mode", comment: "Tab area context menu - Switch layout mode"),
            action: nil,
            keyEquivalent: ""
        )
        layoutItem.submenu = buildLayoutSubmenu()
        menu.addItem(layoutItem)
        #if DEBUG || NIGHTLY_BUILD
        if !PhiPreferences.GeneralSettings.loadLayoutMode().isTraditional {
            menu.addItem(NSMenuItem(
                title: SidebarPosition.isOnRight
                    ? NSLocalizedString("sidebar.contextMenu.moveLeft", value: "Move Sidebar to Left", comment: "Sidebar context menu - Move vertical tabs to the left window edge")
                    : NSLocalizedString("sidebar.contextMenu.moveRight", value: "Move Sidebar to Right", comment: "Sidebar context menu - Move vertical tabs to the right window edge"),
                action: #selector(moveSidebar), keyEquivalent: ""
            ).configured { $0.target = self })
        }
        #endif

        appendActiveSpaceItems(to: menu, includesEditTheme: true)

        // Fork: Floating Tabs has no sidebar, so its rail and panes take the
        // sidebar's button submenus' place.
        if ForkTabManager.isLayoutActive {
            MainActor.assumeIsolated { ForkTabManager.appendContextMenuItems(to: menu) }
            return
        }
        menu.addItem(.separator())
        // Comfortable's top bar has the sidebar header's buttons and the
        // sidebar's own address bar, so it takes both submenus too.
        do {
            let topButtonsItem = NSMenuItem(
                title: NSLocalizedString("common.tabAreaContextMenu.topButtonsSubmenu", value: "Top Buttons", comment: "Tab area context menu - Submenu to choose which buttons the sidebar header shows"),
                action: nil,
                keyEquivalent: ""
            )
            topButtonsItem.submenu = buildTopButtonsSubmenu()
            menu.addItem(topButtonsItem)
            // Fork: the sidebar address bar's Copy Link, Autoplay and Reader View buttons.
            let addressBarItem = NSMenuItem(
                title: NSLocalizedString("common.tabAreaContextMenu.addressBarButtonsSubmenu", value: "Address Bar Buttons", comment: "Tab area context menu - Submenu to choose which buttons the sidebar address bar shows"),
                action: nil,
                keyEquivalent: ""
            )
            addressBarItem.submenu = buildForkAddressBarButtonsSubmenu()
            menu.addItem(addressBarItem)
        }
        let buttonsItem = NSMenuItem(
            title: isHorizontalLayout
                ? NSLocalizedString("common.tabAreaContextMenu.toolbarButtonsSubmenu", value: "Toolbar Buttons", comment: "Tab strip context menu - Submenu to choose which buttons the top bar shows in the Comfortable layout")
                : NSLocalizedString("common.tabAreaContextMenu.bottomButtonsSubmenu", value: "Bottom Buttons", comment: "Tab area context menu - Submenu to choose which buttons the sidebar bottom bar shows"),
            action: nil,
            keyEquivalent: ""
        )
        buttonsItem.submenu = buildButtonsSubmenu()
        menu.addItem(buttonsItem)
    }

    /// The Space root row's "…" menu: the tab area menu without its reopen,
    /// bulk-bookmark, layout, theme and button entries.
    func populateSpaceRootMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(makeNewTabItem())
        if browserState?.isIncognito != true {
            menu.addItem(makeNewFolderItem())
        }
        appendActiveSpaceItems(to: menu, includesEditTheme: false)
    }

    private func makeNewTabItem() -> NSMenuItem {
        // Disable New Tab while the agent controls this Space: the user must not
        // add tabs to the agent's workspace until they take control. Nil action
        // greys it out via AppKit's automatic menu enabling.
        let agentLocked = MainActor.assumeIsolated {
            AgentSpaceManager.shared.isAgentOwned(browserState?.spaceId ?? "")
        }
        return NSMenuItem(
            title: NSLocalizedString("common.tabAreaContextMenu.newTabAction", value: "New Tab", comment: "Tab area context menu - Open a new browser tab"),
            action: agentLocked ? nil : #selector(newTab),
            keyEquivalent: "t"
        ).configured { $0.keyEquivalentModifierMask = .command; $0.target = agentLocked ? nil : self }
    }

    private func makeNewFolderItem() -> NSMenuItem {
        NSMenuItem(
            title: NSLocalizedString("common.tabAreaContextMenu.newBookmarkFolderAction", value: "New Folder", comment: "Tab area context menu - Create a new bookmark folder"),
            action: #selector(newFolder),
            keyEquivalent: ""
        ).configured { $0.target = self }
    }

    /// Active-Space controls, mirroring the Spaces menu / Space right-click.
    /// Only surface them while the Spaces feature is enabled and the window
    /// participates in Spaces — standalone incognito windows expose none;
    /// the Incognito Space's window does.
    private func appendActiveSpaceItems(to menu: NSMenu, includesEditTheme: Bool) {
        guard PhiPreferences.GeneralSettings.spacesFeatureEnabled.loadValue(),
              let browserState,
              browserState.participatesInSpaces == true else { return }
        menu.addItem(.separator())
        AppController.shared?.appendActiveSpaceMenuItems(
            to: menu,
            browserState: browserState,
            triggerScreenPoint: NSEvent.mouseLocation,
            includesEditTheme: includesEditTheme
        )
    }

    @objc private func moveSidebar() {
        PhiPreferences.GeneralSettings.saveSidebarPosition(SidebarPosition.isOnRight ? .left : .right)
    }

    @objc private func newTab() {
        browserState?.windowController?.newBrowserTab(nil)
    }

    @objc private func reopenClosedTab() {
        guard let state = browserState else { return }
        ChromiumLauncher.sharedInstance().bridge?.executeCommand(
            Int32(CommandWrapper.IDC_RESTORE_TAB.rawValue),
            windowId: Int64(state.windowId)
        )
    }

    @MainActor @objc private func newFolder() {
        guard let state = browserState else { return }
        // Fork: Floating Tabs has no sidebar row to name the folder in.
        if isHorizontalLayout || ForkTabManager.isLayoutActive {
            EditPinnedTabPresenter.presentModal(
                mode: .newFolder,
                from: state.windowController?.window
            ) { result in
                guard let folderName = result.title, !folderName.isEmpty else { return }
                state.bookmarkManager.addFolder(title: folderName)
            }
        } else {
            let untitledName = NSLocalizedString("common.bookmarkFolder.defaultName", value: "Untitled", comment: "Default name for new bookmark folder in root")
            state.bookmarkManager.addFolderWithEditing(title: untitledName, to: nil)
        }
    }

    @objc private func bookmarkAllTabs() {
        guard let state = browserState else { return }
        let tabs = state.normalTabs
        guard !tabs.isEmpty else { return }
        for tab in tabs {
            if tab.isLocalPage { continue }
            let title = tab.title.isEmpty ? (tab.url ?? "") : tab.title
            let url = tab.url ?? ""
            guard !url.isEmpty else { continue }
            state.bookmarkManager.addBookmark(title: title,
                                              url: url,
                                              faviconData: tab.liveFaviconData ?? tab.cachedFaviconData)
        }
    }

    @objc private func switchLayoutMode(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let mode = LayoutMode(rawValue: rawValue) else { return }
        ForkTabManager.selectLayout(floatingTabs: false, otherwise: mode)
    }

    @objc private func switchToFloatingTabs() {
        ForkTabManager.selectLayout(floatingTabs: true)
    }

    @objc private func toggleButtonVisibility(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let setting = PhiPreferences.GeneralSettings(rawValue: rawValue) else { return }
        defaults.set(!setting.loadValue(from: defaults), forKey: setting.rawValue)
    }

    // MARK: - Private

    /// The sidebar header's buttons, which Comfortable's top bar shares. Search
    /// Tabs is listed only in the layout whose header shows it, and Back,
    /// Forward and Reload only in the ones whose header or bar holds them.
    private func buildTopButtonsSubmenu() -> NSMenu {
        typealias Setting = PhiPreferences.GeneralSettings
        var entries: [(Setting, String)] = []
        if browserState?.layoutMode == .performance || browserState?.layoutMode == .comfortable {
            entries.append((.sidebarHeaderShowsBack,
                            NSLocalizedString("common.tabAreaContextMenu.topButtons.back", value: "Back", comment: "Tab area context menu - Top Buttons submenu item that shows or hides the sidebar header's Back button")))
            entries.append((.sidebarHeaderShowsForward,
                            NSLocalizedString("common.tabAreaContextMenu.topButtons.forward", value: "Forward", comment: "Tab area context menu - Top Buttons submenu item that shows or hides the sidebar header's Forward button")))
            entries.append((.sidebarHeaderShowsReload,
                            NSLocalizedString("common.tabAreaContextMenu.topButtons.reload", value: "Reload", comment: "Tab area context menu - Top Buttons submenu item that shows or hides the sidebar header's Reload button")))
        }
        if browserState?.layoutMode == .balanced {
            entries.append((.sidebarHeaderShowsSearchTabs,
                            NSLocalizedString("common.tabAreaContextMenu.topButtons.searchTabs", value: "Search Tabs", comment: "Tab area context menu - Top Buttons submenu item that shows or hides the sidebar header's Search Tabs button")))
        }
        entries.append((.sidebarHeaderShowsSidebarToggle, browserState?.layoutMode == .comfortable
            ? NSLocalizedString("common.tabAreaContextMenu.topButtons.hideTopBar", value: "Hide Top Bar", comment: "Tab area context menu - Top Buttons submenu item, in the Comfortable layout, that shows or hides the top bar's button that hides the top bar")
            : NSLocalizedString("common.tabAreaContextMenu.topButtons.sidebarToggle", value: "Toggle Sidebar", comment: "Tab area context menu - Top Buttons submenu item that shows or hides the sidebar header's button that shows or hides the sidebar")))
        let submenu = buildToggleSubmenu(entries)
        if browserState?.layoutMode == .comfortable {
            // Fork: the top bar hides itself while a video plays (off by default).
            submenu.addItem(.separator())
            let item = NSMenuItem(
                title: NSLocalizedString("common.tabAreaContextMenu.topButtons.hideDuringVideo", value: "Hide Top Bar During Videos", comment: "Tab area context menu - Top Buttons submenu item, in the Comfortable layout, that turns on hiding the top bar while a video plays in the current tab"),
                action: #selector(toggleTopBarHidingDuringVideo),
                keyEquivalent: ""
            )
            item.target = self
            item.state = ForkSettings.hidesTopBarDuringVideo ? .on : .off
            submenu.addItem(item)
            // Fork: tabs keep their titles and the strip scrolls (off by default).
            let scrollItem = NSMenuItem(
                title: NSLocalizedString("common.tabAreaContextMenu.topButtons.scrollTabs", value: "Scroll Tabs Instead of Shrinking", comment: "Tab area context menu - Top Buttons submenu item, in the Comfortable layout, that makes tabs keep their titles and scroll sideways when they don't fit"),
                action: #selector(toggleTopBarTabsScroll),
                keyEquivalent: ""
            )
            scrollItem.target = self
            scrollItem.state = ForkSettings.topBarTabsScroll ? .on : .off
            submenu.addItem(scrollItem)
        }
        return submenu
    }

    @objc private func toggleTopBarTabsScroll() {
        UserDefaults.standard.set(!ForkSettings.topBarTabsScroll, forKey: ForkSettings.Key.topBarTabsScroll)
    }

    @objc private func toggleTopBarHidingDuringVideo() {
        ForkSettings.hidesTopBarDuringVideo.toggle()
    }

    private func buildButtonsSubmenu() -> NSMenu {
        typealias Setting = PhiPreferences.GeneralSettings
        var entries: [(Setting, String)] = [
            (isHorizontalLayout ? Setting.topBarShowsProfile : .sidebarBottomBarShowsProfile,
             NSLocalizedString("common.tabAreaContextMenu.bottomButtons.profile", value: "Profile", comment: "Tab area context menu - Bottom Buttons submenu item that shows or hides the profile button")),
            (isHorizontalLayout ? Setting.topBarShowsDownloads : .sidebarBottomBarShowsDownloads,
             NSLocalizedString("common.tabAreaContextMenu.bottomButtons.downloads", value: "Downloads", comment: "Tab area context menu - Bottom Buttons submenu item that shows or hides the downloads button")),
        ]
        let phiAIEnabled = UserDefaults.standard.bool(forKey: PhiPreferences.AISettings.phiAIEnabled.rawValue)
        if phiAIEnabled, browserState?.isIncognito != true {
            entries.append((isHorizontalLayout ? Setting.topBarShowsMemory : .sidebarBottomBarShowsMemory,
                            NSLocalizedString("common.tabAreaContextMenu.bottomButtons.memory", value: "Memory", comment: "Tab area context menu - Bottom Buttons submenu item that shows or hides the AI memory button")))
        }
        if !ApplicationState.shared.isGuest {
            entries.append((isHorizontalLayout ? Setting.topBarShowsFeedback : .sidebarBottomBarShowsFeedback,
                            NSLocalizedString("common.tabAreaContextMenu.bottomButtons.feedback", value: "Feedback", comment: "Tab area context menu - Bottom Buttons submenu item that shows or hides the feedback button")))
        }

        return buildToggleSubmenu(entries)
    }

    /// Fork: the address bar buttons, stored as `ForkSettings` keys (on by default).
    private func buildForkAddressBarButtonsSubmenu() -> NSMenu {
        let submenu = NSMenu()
        let entries = [
            (ForkSettings.Key.showsCopyLinkButton,
             NSLocalizedString("common.tabAreaContextMenu.addressBarButtons.copyLink", value: "Copy Link", comment: "Tab area context menu - Address Bar Buttons submenu item that shows or hides the Copy Link button")),
            (ForkSettings.Key.showsAutoplayButton,
             NSLocalizedString("common.tabAreaContextMenu.addressBarButtons.autoplay", value: "Autoplay", comment: "Tab area context menu - Address Bar Buttons submenu item that shows or hides the Autoplay button")),
            (ForkSettings.Key.showsReaderButton,
             NSLocalizedString("common.tabAreaContextMenu.addressBarButtons.readerView", value: "Reader View", comment: "Tab area context menu - Address Bar Buttons submenu item that shows or hides the Reader View button")),
            (ForkSettings.Key.showsSendToPhoneButton,
             NSLocalizedString("common.tabAreaContextMenu.addressBarButtons.sendToPhone", value: "Send to Phone", comment: "Tab area context menu - Address Bar Buttons submenu item that shows or hides the Send to Phone button"))
        ]
        for (key, title) in entries {
            let item = NSMenuItem(title: title, action: #selector(toggleForkButtonVisibility(_:)), keyEquivalent: "")
            item.representedObject = key
            item.target = self
            item.state = (defaults.object(forKey: key) as? Bool ?? true) ? .on : .off
            submenu.addItem(item)
        }
        return submenu
    }

    @objc private func toggleForkButtonVisibility(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        defaults.set(!(defaults.object(forKey: key) as? Bool ?? true), forKey: key)
    }

    private func buildToggleSubmenu(_ entries: [(PhiPreferences.GeneralSettings, String)]) -> NSMenu {
        let submenu = NSMenu()
        for (setting, title) in entries {
            let item = NSMenuItem(
                title: title,
                action: #selector(toggleButtonVisibility(_:)),
                keyEquivalent: ""
            )
            item.representedObject = setting.rawValue
            item.target = self
            item.state = setting.loadValue(from: defaults) ? .on : .off
            submenu.addItem(item)
        }
        return submenu
    }

    private func buildLayoutSubmenu() -> NSMenu {
        let submenu = NSMenu()
        let currentMode = browserState?.layoutMode
        let floatingTabs = ForkTabManager.isLayoutActive
        for mode in LayoutMode.allCases {
            let item = NSMenuItem(
                title: mode.displayName,
                action: #selector(switchLayoutMode(_:)),
                keyEquivalent: ""
            )
            item.representedObject = mode.rawValue
            item.target = self
            item.state = (mode == currentMode && !floatingTabs) ? .on : .off
            submenu.addItem(item)
        }
        // Fork: Floating Tabs, Performance with the tabs in a panel.
        let floatingItem = NSMenuItem(title: ForkTabManager.displayName,
                                      action: #selector(switchToFloatingTabs), keyEquivalent: "")
        floatingItem.target = self
        floatingItem.state = floatingTabs ? .on : .off
        submenu.addItem(floatingItem)
        return submenu
    }
}

private extension NSMenuItem {
    func configured(_ block: (NSMenuItem) -> Void) -> NSMenuItem {
        block(self)
        return self
    }
}

extension Tab {
    var isLocalPage: Bool {
        guard let url = url else { return false }
        return url.hasPrefix("chrome://") ||
        url.hasPrefix("phi://") ||
        url.hasPrefix("chrome-extension")
    }
}
