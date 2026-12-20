// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import Foundation

/// Where the sidebar shows the Spaces switcher.
enum SpaceSwitcherPlacement: String, CaseIterable, Identifiable {
    /// Below the navigation row, above the address bar (upstream default).
    case top
    /// Centered in the sidebar's bottom bar, between the leading buttons and Chat.
    case bottomCenter

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .top:
            return NSLocalizedString("settings.general.spaceSwitcherPlacement.topOption", value: "Top of sidebar", comment: "Space switcher placement option - below the navigation buttons")
        case .bottomCenter:
            return NSLocalizedString("settings.general.spaceSwitcherPlacement.bottomCenterOption", value: "Bottom center", comment: "Space switcher placement option - centered in the sidebar bottom bar")
        }
    }
}

/// What the Gmail pinned tab's hover card shows.
enum GmailCardSource: String, CaseIterable, Identifiable {
    /// Gmail's mobile site, live in the card.
    case website
    /// A native list of the latest mail, from Thunderbird through its add-on.
    case thunderbird

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .website:
            return NSLocalizedString("settings.spaces.fork.gmailCardSource.website", value: "Gmail website", comment: "Gmail card source option - the card shows Gmail's mobile site")
        case .thunderbird:
            return NSLocalizedString("settings.spaces.fork.gmailCardSource.thunderbird", value: "Thunderbird", comment: "Gmail card source option - the card shows the latest mail from the Thunderbird app")
        }
    }
}

/// Where the Thunderbird card's New Message, Reply, Reply All and Open
/// buttons go. The list itself always comes from Thunderbird.
enum MailCardActionsApp: String, CaseIterable, Identifiable {
    case thunderbird
    case appleMail

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .thunderbird:
            return NSLocalizedString("settings.spaces.fork.mailCardActionsApp.thunderbird", value: "Thunderbird", comment: "Mail card buttons option - the card's buttons open Thunderbird")
        case .appleMail:
            return NSLocalizedString("settings.spaces.fork.mailCardActionsApp.appleMail", value: "Apple Mail", comment: "Mail card buttons option - the card's buttons open Apple Mail")
        }
    }
}

/// What the TickTick pinned tab's hover card shows.
enum TickTickCardSource: String, CaseIterable, Identifiable {
    /// TickTick's mobile site, live in the card.
    case website
    /// A native task list, from TickTick's Open API (`ForkTickTickTasks`).
    case native

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .website:
            return NSLocalizedString("settings.spaces.fork.tickTickCardSource.website", value: "TickTick website", comment: "TickTick card source option - the card shows TickTick's mobile site")
        case .native:
            return NSLocalizedString("settings.spaces.fork.tickTickCardSource.native", value: "Task list", comment: "TickTick card source option - the card shows a native list of tasks from TickTick")
        }
    }
}

/// A site's own autoplay rule, overriding the tab rules.
enum AutoplaySiteRule: String, CaseIterable, Identifiable {
    /// Never paused: excluded from the autoplay rules.
    case allow
    /// Always starts paused, wherever it opens.
    case pause

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .allow:
            return NSLocalizedString("settings.autoplay.siteRule.allow", value: "Always allow", comment: "Autoplay site rule - the site may always play media on its own")
        case .pause:
            return NSLocalizedString("settings.autoplay.siteRule.pause", value: "Always pause", comment: "Autoplay site rule - the site's media always starts paused")
        }
    }
}

/// Preferences added by this fork. Kept in one place, separate from
/// `PhiPreferences`, so upstream merges stay conflict-free. Every key is
/// prefixed with `fork.` and read through `UserDefaults.standard`, which is
/// also what the `@AppStorage` bindings in the views observe.
enum ForkSettings {
    enum Key {
        static let spaceSwitcherPlacement = "fork.spaceSwitcherPlacement"
        static let spaceSwitcherUsesDots = "fork.spaceSwitcherUsesDots"
        /// Comfortable: whether new windows open with the top bar hidden (⌘S).
        static let topBarHidden = "fork.topBarHidden"
        static let spaceOverlayOpacities = "fork.spaceOverlayOpacities"
        static let lastTabShowsEmptyState = "fork.lastTabShowsEmptyState"
        static let tabSwitcherExcludesPinnedTabs = "fork.tabSwitcherExcludesPinnedTabs"
        static let numberShortcutsExcludePinnedTabs = "fork.numberShortcutsExcludePinnedTabs"
        static let tabSelectionExcludesClosedFolders = "fork.tabSelectionExcludesClosedFolders"
        static let addressBarGlobalShortcutEnabled = "fork.addressBarGlobalShortcutEnabled"
        static let pinnedTabLivePreviewsEnabled = "fork.pinnedTabLivePreviewsEnabled"
        /// Comfortable: hide the top bar while a video plays in the focused tab.
        static let hidesTopBarDuringVideo = "fork.hidesTopBarDuringVideo"
        static let gmailCardSource = "fork.gmailCardSource"
        static let thunderbirdAddonSeen = "fork.thunderbirdAddonSeen"
        /// The Thunderbird card shows messages darkened in dark mode.
        static let mailMessagesDark = "fork.mailMessagesDark"
        /// The app the Thunderbird card's compose, reply and open buttons use.
        static let mailCardActionsApp = "fork.mailCardActionsApp"
        static let hidesFullscreenExitHint = "fork.hidesFullscreenExitHint"
        static let videoPiPButtonEnabled = "fork.videoPiPButtonEnabled"
        static let autoplayControlEnabled = "fork.autoplay.enabled"
        static let autoplayPausesLinkTabs = "fork.autoplay.pausesLinkTabs"
        static let autoplayPausesRestoredTabs = "fork.autoplay.pausesRestoredTabs"
        static let autoplayPausesBackgroundLoads = "fork.autoplay.pausesBackgroundLoads"
        static let autoplayAllowsMuted = "fork.autoplay.allowsMuted"
        static let autoplayUnlocksOnInteraction = "fork.autoplay.unlocksOnInteraction"
        /// Sites with their own autoplay rule: host → `AutoplaySiteRule` raw value.
        static let autoplaySiteRules = "fork.autoplay.siteRules"
        static let showsCopyLinkButton = "fork.addressBar.showsCopyLink"
        /// The Send to Phone button (`ForkTabBridge`), in every layout.
        static let showsSendToPhoneButton = "fork.tabBridge.showsButton"
        static let selectionTranslateEnabled = "fork.translate.enabled"
        /// DeepL's target: "EN-GB" or "EN-US".
        static let translateEnglishVariant = "fork.translate.englishVariant"
        static let showsAutoplayButton = "fork.addressBar.showsAutoplay"
        static let showsReaderButton = "fork.addressBar.showsReader"
        static let tabNumbersOnCommand = "fork.tabs.numbersOnCommand"
        static let topBarTabsScroll = "fork.topBar.tabsScroll"
        static let topBarTabsScrollWidth = "fork.topBar.tabsScrollWidth"
        static let tabNumbersCommandKey = "fork.tabs.numbersCommandKey"
        static let commandReveals = "fork.tabs.commandReveals"
        static let windowDragNotch = "fork.window.dragNotch"
        static let tabSwitcherIncludesUnloaded = "fork.tabSwitcher.includesUnloaded"
        /// The Floating Tabs layout: Performance with no sidebar, tabs in a
        /// panel over the page (`ForkTabManager`).
        static let floatingTabsLayout = "fork.layout.floatingTabs"
        static let tabManagerClosesOnChoice = "fork.tabManager.closesOnChoice"
        static let tabManagerShowsTidy = "fork.tabManager.showsTidy"
        static let tabManagerShowsClearAll = "fork.tabManager.showsClearAll"
        static let tabManagerTransparent = "fork.tabManager.transparent"
        static let tabManagerUsesCards = "fork.tabManager.cards"
        /// Floating Tabs cards: the page's own picture, a screenshot, or a
        /// tile (`ForkTabCardImage.Picture`).
        static let tabCardPicture = "fork.tabCards.picture"
        /// ⌘T and ⌘L open the omnibox as a bar docked at the bottom of the
        /// window rather than centred.
        static let omniboxDocked = "fork.omnibox.docked"
        static let omniboxDockPosition = "fork.omnibox.dockPosition"
        static let omniboxDockShape = "fork.omnibox.dockShape"
        /// Suggestion rows show single-colour line icons instead of the
        /// full-colour favicons.
        static let omniboxLineIcons = "fork.omnibox.lineIcons"
        static let tabCardsShowsReader = "fork.tabCards.showsReader"
        static let tabCardsShowsCopyLink = "fork.tabCards.showsCopyLink"
        static let tabCardsShowsAutoplay = "fork.tabCards.showsAutoplay"
        static let tabCardsShowsExtensions = "fork.tabCards.showsExtensions"
        static let tabCardsShowsBack = "fork.tabCards.showsBack"
        static let tabCardsShowsForward = "fork.tabCards.showsForward"
        static let tabCardsShowsReload = "fork.tabCards.showsReload"
        static let tabCardsShowsSearch = "fork.tabCards.showsSearch"
        static let tabCardsShowsDownloads = "fork.tabCards.showsDownloads"
        static let tabPanesAnimation = "fork.tabPanes.animation"
        static let tabPanesAnimationSpeed = "fork.tabPanes.animationSpeed"
        /// Column widths, per Space: `fork.tabManager.widths.<spaceId>`.
        static let tabManagerWidthsPrefix = "fork.tabManager.widths."
        static let tickTickCardSource = "fork.tickTickCardSource"
        /// The list the TickTick card last showed ("today", "next7", "inbox", "project:<id>").
        static let tickTickCardView = "fork.tickTickCardView"
    }

    /// What the Gmail pinned tab's card shows. The website by default.
    static var gmailCardSource: GmailCardSource {
        UserDefaults.standard.string(forKey: Key.gmailCardSource).flatMap(GmailCardSource.init(rawValue:)) ?? .website
    }

    /// The app the Thunderbird card's compose, reply and open buttons use.
    /// Thunderbird by default.
    static var mailCardActionsApp: MailCardActionsApp {
        UserDefaults.standard.string(forKey: Key.mailCardActionsApp).flatMap(MailCardActionsApp.init(rawValue:)) ?? .thunderbird
    }

    /// What the TickTick pinned tab's card shows. The native task list by default.
    static var tickTickCardSource: TickTickCardSource {
        UserDefaults.standard.string(forKey: Key.tickTickCardSource).flatMap(TickTickCardSource.init(rawValue:)) ?? .native
    }

    /// Set once the Phi+ add-on in Thunderbird has connected, so the card
    /// stops offering to install it.
    static var thunderbirdAddonSeen: Bool {
        get { UserDefaults.standard.bool(forKey: Key.thunderbirdAddonSeen) }
        set { UserDefaults.standard.set(newValue, forKey: Key.thunderbirdAddonSeen) }
    }

    /// Selecting text that isn't English offers to translate it with DeepL
    /// (`ForkSelectionTranslate`). On by default.
    static var selectionTranslateEnabled: Bool { bool(Key.selectionTranslateEnabled, default: true) }

    /// The English DeepL translates into. British by default.
    static var translateEnglishVariant: String {
        UserDefaults.standard.string(forKey: Key.translateEnglishVariant) == "EN-US" ? "EN-US" : "EN-GB"
    }

    /// Videos show a picture-in-picture button on hover (`ForkVideoPiPButton`). On by default.
    static var videoPiPButtonEnabled: Bool { bool(Key.videoPiPButtonEnabled, default: true) }

    // MARK: Autoplay control (`ForkAutoplay`)

    /// Pages may be kept from playing media on their own. On by default.
    static var autoplayControlEnabled: Bool { bool(Key.autoplayControlEnabled, default: true) }
    /// Pages in tabs opened from a link (in the background or not) start paused. On by default.
    static var autoplayPausesLinkTabs: Bool { bool(Key.autoplayPausesLinkTabs, default: true) }
    /// Pages in unloaded (restored, discarded) tabs start paused when they load again. On by default.
    static var autoplayPausesRestoredTabs: Bool { bool(Key.autoplayPausesRestoredTabs, default: true) }
    /// Pages that load in a tab while it isn't the selected one start paused. On by default.
    static var autoplayPausesBackgroundLoads: Bool { bool(Key.autoplayPausesBackgroundLoads, default: true) }
    /// Muted media may still play on its own (previews, animated backgrounds). On by default.
    static var autoplayAllowsMuted: Bool { bool(Key.autoplayAllowsMuted, default: true) }
    /// After a click or key press on the page, it plays as normal. On by default.
    static var autoplayUnlocksOnInteraction: Bool { bool(Key.autoplayUnlocksOnInteraction, default: true) }

    static var autoplaySiteRules: [String: AutoplaySiteRule] {
        get {
            let raw = UserDefaults.standard.dictionary(forKey: Key.autoplaySiteRules) as? [String: String] ?? [:]
            return raw.compactMapValues(AutoplaySiteRule.init(rawValue:))
        }
        set {
            UserDefaults.standard.set(newValue.mapValues(\.rawValue), forKey: Key.autoplaySiteRules)
        }
    }

    /// The sidebar address bar's Copy Link button. On by default.
    static var showsCopyLinkButton: Bool { bool(Key.showsCopyLinkButton, default: true) }
    /// The Send to Phone button: in the address bar, the top bar's address
    /// field and the Floating Tabs rail. On by default.
    static var showsSendToPhoneButton: Bool { bool(Key.showsSendToPhoneButton, default: true) }
    /// The sidebar address bar's Autoplay button. On by default.
    static var showsAutoplayButton: Bool { bool(Key.showsAutoplayButton, default: true) }
    /// The sidebar address bar's Reader View button. On by default.
    static var showsReaderButton: Bool { bool(Key.showsReaderButton, default: true) }
    /// Holding ⌘ shows each tab's ⌘-number in place of its icon. On by default.
    static var tabNumbersOnCommand: Bool { bool(Key.tabNumbersOnCommand, default: true) }
    /// Holding ⌘ brings in a hidden top bar, or the Floating Tabs panel.
    /// On by default.
    static var commandReveals: Bool { bool(Key.commandReveals, default: true) }
    /// The handle that drops from the window's top edge to move it, when the
    /// page runs edge to edge (Phi 2.19). On by default.
    static var windowDragNotch: Bool { bool(Key.windowDragNotch, default: true) }
    /// Ctrl-Tab lists the Space's other tabs too, unloaded ones included,
    /// after the recently used ones. On by default.
    static var tabSwitcherIncludesUnloaded: Bool { bool(Key.tabSwitcherIncludesUnloaded, default: true) }
    /// Comfortable top bar: tabs keep their titles and the strip scrolls
    /// sideways, instead of tabs shrinking to their favicons. Off by default.
    static var topBarTabsScroll: Bool { bool(Key.topBarTabsScroll, default: false) }
    static var floatingTabsLayout: Bool { bool(Key.floatingTabsLayout, default: false) }
    /// Floating Tabs: choosing a tab closes the panel.
    static var tabManagerClosesOnChoice: Bool { bool(Key.tabManagerClosesOnChoice, default: true) }
    static var tabManagerShowsTidy: Bool { bool(Key.tabManagerShowsTidy, default: true) }
    static var tabManagerShowsClearAll: Bool { bool(Key.tabManagerShowsClearAll, default: true) }
    /// Floating Tabs: the panel is see-through by the Space theme's own
    /// transparency, as the sidebar revealed on hover is; off, it is opaque.
    static var tabManagerTransparent: Bool { bool(Key.tabManagerTransparent, default: true) }
    /// Floating Tabs' tabs as two columns of cards with previews; off, a
    /// list like the sidebar's.
    static var tabManagerUsesCards: Bool { bool(Key.tabManagerUsesCards, default: true) }
    static var omniboxDocked: Bool { bool(Key.omniboxDocked, default: false) }
    /// Address bar suggestions show a Tabler line icon picked for each site
    /// (`ForkSiteIconPicker`); off, the sites' own favicons.
    static var omniboxLineIcons: Bool { bool(Key.omniboxLineIcons, default: true) }
    static var omniboxDockPosition: OmniboxDockPosition {
        UserDefaults.standard.string(forKey: Key.omniboxDockPosition).flatMap(OmniboxDockPosition.init) ?? .bottomCenter
    }
    static var omniboxDockShape: OmniboxDockShape {
        UserDefaults.standard.string(forKey: Key.omniboxDockShape).flatMap(OmniboxDockShape.init) ?? .rounded
    }
    static var tabCardsShowsReader: Bool { bool(Key.tabCardsShowsReader, default: true) }
    static var tabCardsShowsCopyLink: Bool { bool(Key.tabCardsShowsCopyLink, default: true) }
    static var tabCardsShowsAutoplay: Bool { bool(Key.tabCardsShowsAutoplay, default: true) }
    static var tabCardsShowsExtensions: Bool { bool(Key.tabCardsShowsExtensions, default: true) }
    static var tabCardsShowsBack: Bool { bool(Key.tabCardsShowsBack, default: true) }
    static var tabCardsShowsForward: Bool { bool(Key.tabCardsShowsForward, default: true) }
    static var tabCardsShowsReload: Bool { bool(Key.tabCardsShowsReload, default: true) }
    static var tabCardsShowsSearch: Bool { bool(Key.tabCardsShowsSearch, default: true) }
    static var tabCardsShowsDownloads: Bool { bool(Key.tabCardsShowsDownloads, default: true) }
    /// How Floating Tabs' panes come and go (`ForkTabCardsAnimation.Style`).
    static var tabPanesAnimation: String {
        UserDefaults.standard.string(forKey: Key.tabPanesAnimation) ?? "spring"
    }
    /// Their animations' pace: 0.5 (twice as fast) to 2 (half as fast).
    static var tabPanesAnimationSpeed: Double {
        let value = UserDefaults.standard.double(forKey: Key.tabPanesAnimationSpeed)
        return value == 0 ? 1 : min(2, max(0.5, value))
    }
    /// The width scrolling top bar tabs shrink to before the strip scrolls.
    static let topBarTabsScrollWidthRange: ClosedRange<Double> = 60...180
    static var topBarTabsScrollWidth: CGFloat {
        let stored = UserDefaults.standard.object(forKey: Key.topBarTabsScrollWidth) as? Double ?? 100
        return CGFloat(min(max(stored, topBarTabsScrollWidthRange.lowerBound), topBarTabsScrollWidthRange.upperBound))
    }
    /// The ⌘ key that shows the tab numbers: either (default), left or right.
    @MainActor
    static var tabNumbersCommandKey: ForkTabNumbers.CommandKey {
        UserDefaults.standard.string(forKey: Key.tabNumbersCommandKey)
            .flatMap(ForkTabNumbers.CommandKey.init(rawValue:)) ?? .either
    }

    /// Chromium's "Press Esc to exit full screen" bubble stays hidden. On by default.
    static var hidesFullscreenExitHint: Bool { bool(Key.hidesFullscreenExitHint, default: true) }

    /// Gmail and TickTick pinned tabs show a live card on hover. On by default.
    static var pinnedTabLivePreviewsEnabled: Bool { bool(Key.pinnedTabLivePreviewsEnabled, default: true) }

    private static func bool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }

    /// The tab switcher (Ctrl-Tab) skips pinned tabs. On by default.
    static var tabSwitcherExcludesPinnedTabs: Bool { bool(Key.tabSwitcherExcludesPinnedTabs, default: true) }
    /// ⌘1–⌘8 count from the first non-pinned tab. On by default.
    static var numberShortcutsExcludePinnedTabs: Bool { bool(Key.numberShortcutsExcludePinnedTabs, default: true) }
    /// The tab switcher and ⌘1–⌘8 skip tabs inside closed folders (collapsed
    /// tab groups and bookmark folders). On by default.
    static var tabSelectionExcludesClosedFolders: Bool { bool(Key.tabSelectionExcludesClosedFolders, default: true) }
    /// "Open Address Bar from Any App" is registered system-wide. On by default.
    static var addressBarGlobalShortcutEnabled: Bool { bool(Key.addressBarGlobalShortcutEnabled, default: true) }

    /// Closing the last tab leaves the window on the native empty state
    /// (`ForkEmptyStateView`) instead of opening a new tab. On by default.
    static var lastTabShowsEmptyState: Bool {
        get { UserDefaults.standard.object(forKey: Key.lastTabShowsEmptyState) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Key.lastTabShowsEmptyState) }
    }

    /// Range of the theme editor's transparency slider, as overlay opacity.
    /// 2.3's opacity slider went down to 10%; the top is fully opaque.
    static let overlayOpacityRange: ClosedRange<Double> = 0.10...1.0

    /// A Space's sidebar overlay opacity, or nil for upstream's fixed 80%.
    static func overlayOpacity(forSpaceId spaceId: String) -> Double? {
        (UserDefaults.standard.dictionary(forKey: Key.spaceOverlayOpacities) as? [String: Double])?[spaceId]
    }

    static func setOverlayOpacity(_ opacity: Double?, forSpaceId spaceId: String) {
        var map = (UserDefaults.standard.dictionary(forKey: Key.spaceOverlayOpacities) as? [String: Double]) ?? [:]
        map[spaceId] = opacity.map { min(max($0, overlayOpacityRange.lowerBound), overlayOpacityRange.upperBound) }
        UserDefaults.standard.set(map, forKey: Key.spaceOverlayOpacities)
    }

    static var spaceSwitcherPlacement: SpaceSwitcherPlacement {
        get {
            UserDefaults.standard.string(forKey: Key.spaceSwitcherPlacement)
                .flatMap(SpaceSwitcherPlacement.init(rawValue:)) ?? .top
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.spaceSwitcherPlacement) }
    }

    /// Draws each Space as a small dot instead of its icon.
    /// The top bar's hidden state the last window left, which new windows
    /// start with. Each window then keeps its own, as the sidebar does.
    static var topBarHidden: Bool {
        get { UserDefaults.standard.bool(forKey: Key.topBarHidden) }
        set { UserDefaults.standard.set(newValue, forKey: Key.topBarHidden) }
    }

    /// Comfortable: the top bar slides away while a video plays, with sound,
    /// in the focused tab, and back once it stops or another tab is focused.
    /// Off by default.
    static var hidesTopBarDuringVideo: Bool {
        get { UserDefaults.standard.bool(forKey: Key.hidesTopBarDuringVideo) }
        set { UserDefaults.standard.set(newValue, forKey: Key.hidesTopBarDuringVideo) }
    }

    static var spaceSwitcherUsesDots: Bool {
        get { UserDefaults.standard.bool(forKey: Key.spaceSwitcherUsesDots) }
        set { UserDefaults.standard.set(newValue, forKey: Key.spaceSwitcherUsesDots) }
    }
}

/// Fork: the outline of the docked search bar (its history button stays a circle).
enum OmniboxDockShape: String, CaseIterable, Identifiable {
    case rounded, pill

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rounded: return "Rounded rectangle"
        case .pill: return "Pill"
        }
    }

    /// The corner radius for a control `height` tall.
    func cornerRadius(forHeight height: CGFloat) -> CGFloat {
        switch self {
        case .rounded: return min(10, height / 2)
        case .pill: return height / 2
        }
    }
}

/// Fork: where the docked search bar sits in the window.
enum OmniboxDockPosition: String, CaseIterable, Identifiable {
    case bottomLeft, bottomCenter, bottomRight, topLeft, topCenter, topRight

    var id: String { rawValue }
    var isTop: Bool { self == .topLeft || self == .topCenter || self == .topRight }

    enum Alignment { case left, center, right }
    var alignment: Alignment {
        switch self {
        case .bottomLeft, .topLeft: return .left
        case .bottomCenter, .topCenter: return .center
        case .bottomRight, .topRight: return .right
        }
    }

    var title: String {
        switch self {
        case .bottomLeft: return "Bottom left"
        case .bottomCenter: return "Bottom centre"
        case .bottomRight: return "Bottom right"
        case .topLeft: return "Top left"
        case .topCenter: return "Top centre"
        case .topRight: return "Top right"
        }
    }
}
