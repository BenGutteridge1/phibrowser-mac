// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import SwiftUI

/// Settings rows for the fork's own preferences (see `ForkSettings`). Each
/// group is one view so upstream panes gain only a single line per group.

/// Settings → Spaces: how the sidebar's Space switcher looks and where it sits.
struct ForkSpaceSwitcherSettingsRows: View {
    @AppStorage(ForkSettings.Key.spaceSwitcherUsesDots) private var usesDots = false
    @AppStorage(ForkSettings.Key.spaceSwitcherPlacement) private var placement: SpaceSwitcherPlacement = .top

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("settings.spaces.fork.spaceSwitcherDots.title", value: "Show Spaces as dots",
                        comment: "Spaces settings - toggle that draws each Space in the sidebar switcher as a small dot"))
                        .font(.system(size: 13))
                        .themedForeground(.textPrimary)
                    Text(NSLocalizedString("settings.spaces.fork.spaceSwitcherDots.description", value: "Draws each Space as a small dot instead of its icon. Hover a dot to see the Space's name.",
                        comment: "Spaces settings - description under the Space switcher dots toggle"))
                        .font(.system(size: 11))
                        .themedForeground(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("", isOn: $usesDots)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .themedTint(.themeColor)
                    .labelsHidden()
            }
            .padding(.vertical, 12)

            Divider()

            HStack(alignment: .center, spacing: 12) {
                Text(NSLocalizedString("settings.spaces.fork.spaceSwitcherPlacement.title", value: "Space switcher position",
                    comment: "Spaces settings - picker for where the sidebar shows the Space switcher"))
                    .font(.system(size: 13))
                    .themedForeground(.textPrimary)
                Spacer(minLength: 12)
                Picker("", selection: $placement) {
                    ForEach(SpaceSwitcherPlacement.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Settings → General → Browsing: what closing the last tab leaves behind.
struct ForkLastTabEmptyStateRow: View {
    @AppStorage(ForkSettings.Key.lastTabShowsEmptyState) private var showsEmptyState = true

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(NSLocalizedString("settings.general.fork.lastTabEmptyState.title", value: "Keep the window empty after closing the last tab",
                    comment: "General settings - toggle: closing the last tab shows an empty page instead of opening a new tab"))
                    .font(.system(size: 13))
                    .themedForeground(.textPrimary)
                Text(NSLocalizedString("settings.general.fork.lastTabEmptyState.description", value: "Shows the Phi mark on your Space's color instead of opening a new tab.",
                    comment: "General settings - description under the empty-after-last-tab toggle"))
                    .font(.system(size: 11))
                    .themedForeground(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: $showsEmptyState)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .themedTint(.themeColor)
                .labelsHidden()
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Settings → General → Video: Chromium's Esc hint when a page goes fullscreen.
struct ForkFullscreenHintRow: View {
    @AppStorage(ForkSettings.Key.hidesFullscreenExitHint) private var hidesHint = true

    var body: some View {
        ForkToggleRow(
            title: NSLocalizedString("settings.general.fork.fullscreenExitHint.title", value: "Hide “Press Esc to exit full screen”",
                comment: "General settings - toggle that hides the message shown when a page or video goes full screen"),
            description: NSLocalizedString("settings.general.fork.fullscreenExitHint.description", value: "Videos and pages go full screen without the message. Esc still leaves full screen.",
                comment: "General settings - description under the toggle that hides the full-screen exit message"),
            isOn: $hidesHint)
    }
}

/// Settings → General → Video: the picture-in-picture button over videos.
struct ForkVideoPiPButtonRow: View {
    @AppStorage(ForkSettings.Key.videoPiPButtonEnabled) private var isEnabled = true

    var body: some View {
        ForkToggleRow(
            title: NSLocalizedString("settings.general.fork.videoPiPButton.title", value: "Picture-in-picture button on videos",
                comment: "General settings - toggle for the picture-in-picture button shown when hovering a video"),
            description: NSLocalizedString("settings.general.fork.videoPiPButton.description", value: "Hover a video to show the picture-in-picture icon in its corner. Applies to pages loaded after the change.",
                comment: "General settings - description under the toggle for the picture-in-picture button on videos"),
            isOn: $isEnabled)
    }
}

/// Settings → General → Top Bar: the Comfortable top bar slides away while
/// a video plays in the focused tab.
struct ForkTopBarVideoRow: View {
    @AppStorage(ForkSettings.Key.hidesTopBarDuringVideo) private var isEnabled = false

    var body: some View {
        ForkToggleRow(
            title: NSLocalizedString("settings.general.fork.hideTopBarDuringVideo.title", value: "Hide the top bar during videos",
                comment: "General settings - toggle that hides the Comfortable layout's top bar while a video plays in the current tab"),
            description: NSLocalizedString("settings.general.fork.hideTopBarDuringVideo.description", value: "The top bar slides away while a video with sound plays in the current tab, including videos embedded from other sites, and comes back when it stops or you switch tabs. ⌘S brings it back at any time.",
                comment: "General settings - description under the toggle that hides the top bar while a video plays"),
            isOn: $isEnabled)
    }
}

/// Settings → General → Top Bar: the Comfortable top bar's tabs keep their
/// titles and scroll sideways instead of shrinking.
struct ForkTopBarScrollingTabsRow: View {
    @AppStorage(ForkSettings.Key.topBarTabsScroll) private var isEnabled = false
    @AppStorage(ForkSettings.Key.topBarTabsScrollWidth) private var width = 100.0

    var body: some View {
        VStack(spacing: 0) {
            ForkToggleRow(
                title: NSLocalizedString("settings.general.fork.topBarTabsScroll.title", value: "Scroll top bar tabs instead of shrinking them",
                    comment: "General settings - toggle that makes the Comfortable top bar's tabs keep their titles and scroll sideways when they don't fit"),
                description: NSLocalizedString("settings.general.fork.topBarTabsScroll.descriptionWidth", value: "Once tabs shrink to the width below, swipe sideways or turn the mouse wheel on the top bar to scroll them. They widen to their full width while you scroll and shrink back when you stop. A fade at an edge shows there are tabs past it.",
                    comment: "General settings - description under the toggle that makes top bar tabs scroll instead of shrinking"),
                isOn: $isEnabled)
            if isEnabled {
                Divider()
                HStack(spacing: 12) {
                    Text(NSLocalizedString("settings.general.fork.topBarTabsScrollWidth.title", value: "Start scrolling at",
                        comment: "General settings - slider for how narrow top bar tabs get before the strip scrolls"))
                        .font(.system(size: 13))
                        .themedForeground(.textPrimary)
                    Slider(value: $width, in: ForkSettings.topBarTabsScrollWidthRange, step: 10)
                        .controlSize(.mini)
                        .frame(maxWidth: 220)
                    Text(String(format: NSLocalizedString("settings.general.fork.topBarTabsScrollWidth.value", value: "%d pt",
                        comment: "General settings - the tab width, in points, at which top bar tabs start scrolling; %d is the number"), Int(width)))
                        .font(.system(size: 12).monospacedDigit())
                        .themedForeground(.textSecondary)
                        .frame(width: 48, alignment: .trailing)
                }
                .padding(.vertical, 12)
            }
        }
    }
}

/// Settings → General → Floating Tabs: how the panes look, open and shut.
struct ForkFloatingTabsRows: View {
    @AppStorage(ForkSettings.Key.tabManagerClosesOnChoice) private var closesOnChoice = true
    @AppStorage(ForkSettings.Key.tabManagerTransparent) private var transparent = true
    @AppStorage(ForkSettings.Key.tabManagerUsesCards) private var usesCards = true
    @AppStorage(ForkSettings.Key.tabCardPicture) private var cardPicture = ForkTabCardImage.Picture.pageImage.rawValue
    @AppStorage(ForkSettings.Key.tabPanesAnimation) private var animation = "spring"
    @AppStorage(ForkSettings.Key.tabPanesAnimationSpeed) private var speed = 1.0

    var body: some View {
        VStack(spacing: 0) {
            ForkToggleRow(
                title: NSLocalizedString("settings.general.fork.tabManagerCards.title", value: "Card view",
                    comment: "General settings - toggle: the Floating Tabs layout shows tabs as cards with previews; off, as a list like the sidebar's"),
                description: NSLocalizedString("settings.general.fork.tabManagerCards.description", value: "Tabs show as two columns of cards with previews. Off, they show as a list like the sidebar's. The window's left edge reveals the tabs on hover; ⌘S keeps them open.",
                    comment: "General settings - description under the Floating Tabs card view toggle"),
                isOn: $usesCards)
            if usesCards {
                Divider()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(NSLocalizedString("settings.general.fork.tabCardPicture.title", value: "Card picture",
                            comment: "General settings - picker for what a Floating Tabs card shows above its title"))
                            .font(.system(size: 13))
                            .themedForeground(.textPrimary)
                        Text(NSLocalizedString("settings.general.fork.tabCardPicture.description", value: "Page image shows what the tab is about: a video's thumbnail, an article's picture. It follows the tab to a new link and falls back to a screenshot or the site's icon.",
                            comment: "General settings - description under the Floating Tabs card picture picker"))
                            .font(.system(size: 11))
                            .themedForeground(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Picker("", selection: $cardPicture) {
                        Text(NSLocalizedString("settings.general.fork.tabCardPicture.pageImage", value: "Page image",
                            comment: "Card picture option - the page's own picture, such as a video's thumbnail"))
                            .tag(ForkTabCardImage.Picture.pageImage.rawValue)
                        Text(NSLocalizedString("settings.general.fork.tabCardPicture.screenshot", value: "Screenshot",
                            comment: "Card picture option - a screenshot of the page"))
                            .tag(ForkTabCardImage.Picture.screenshot.rawValue)
                        Text(NSLocalizedString("settings.general.fork.tabCardPicture.icon", value: "Icon",
                            comment: "Card picture option - the site's icon on its colour, with nothing downloaded"))
                            .tag(ForkTabCardImage.Picture.icon.rawValue)
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }
                .padding(.vertical, 12)
            }
            Divider()
            ForkToggleRow(
                title: NSLocalizedString("settings.general.fork.tabManagerClosesOnChoice.title", value: "Close after choosing a tab",
                    comment: "General settings - toggle: in the Floating Tabs layout, choosing a tab closes the tab panel"),
                description: nil,
                isOn: $closesOnChoice)
            Divider()
            ForkToggleRow(
                title: NSLocalizedString("settings.general.fork.tabManagerTransparent.title", value: "See-through panes",
                    comment: "General settings - toggle: the Floating Tabs panel is see-through by the Space theme's transparency"),
                description: NSLocalizedString("settings.general.fork.tabManagerTransparent.description", value: "The tab panes take the Space theme's transparency, as the sidebar revealed on hover does. Off, they are opaque.",
                    comment: "General settings - description under the Floating Tabs see-through toggle"),
                isOn: $transparent)
            Divider()
            ForkRailButtonsRow()
            Divider()
            HStack(spacing: 12) {
                Text(NSLocalizedString("settings.general.fork.tabPanesAnimation.title", value: "Animation",
                    comment: "General settings - picker for how the Floating Tabs panes come and go"))
                    .font(.system(size: 13))
                    .themedForeground(.textPrimary)
                Spacer()
                Picker("", selection: $animation) {
                    Text(NSLocalizedString("settings.general.fork.tabPanesAnimation.spring", value: "Spring",
                        comment: "Floating Tabs animation option - the panes slide in on a spring")).tag("spring")
                    Text(NSLocalizedString("settings.general.fork.tabPanesAnimation.slide", value: "Slide",
                        comment: "Floating Tabs animation option - the panes slide in smoothly, without a spring")).tag("slide")
                    Text(NSLocalizedString("settings.general.fork.tabPanesAnimation.fade", value: "Fade",
                        comment: "Floating Tabs animation option - the panes fade in with a slight drift")).tag("fade")
                    Text(NSLocalizedString("settings.general.fork.tabPanesAnimation.none", value: "None",
                        comment: "Floating Tabs animation option - the panes appear and disappear at once")).tag("none")
                }
                .labelsHidden()
                .frame(width: 120)
            }
            .padding(.vertical, 12)
            if animation != "none" {
                Divider()
                HStack(spacing: 12) {
                    Text(NSLocalizedString("settings.general.fork.tabPanesAnimationSpeed.title", value: "Animation speed",
                        comment: "General settings - slider for how fast the Floating Tabs panes animate"))
                        .font(.system(size: 13))
                        .themedForeground(.textPrimary)
                    Spacer()
                    Text(NSLocalizedString("settings.general.fork.tabPanesAnimationSpeed.slower", value: "Slower",
                        comment: "Floating Tabs animation speed slider - label at the slow end"))
                        .font(.system(size: 11))
                        .themedForeground(.textSecondary)
                    // Leftwards is slower: the slider runs on the inverse of the pace.
                    Slider(value: Binding(get: { 1 / speed }, set: { speed = 1 / $0 }), in: 0.5...2)
                        .controlSize(.mini)
                        .frame(width: 160)
                    Text(NSLocalizedString("settings.general.fork.tabPanesAnimationSpeed.faster", value: "Faster",
                        comment: "Floating Tabs animation speed slider - label at the fast end"))
                        .font(.system(size: 11))
                        .themedForeground(.textSecondary)
                }
                .padding(.vertical, 12)
            }
        }
    }
}

/// Settings → General → Appearance: the handle that drops from the window's
/// top edge to move it, when the page runs edge to edge.
struct ForkWindowDragNotchRow: View {
    @AppStorage(ForkSettings.Key.windowDragNotch) private var isEnabled = true

    var body: some View {
        ForkToggleRow(
            title: NSLocalizedString("settings.general.fork.windowDragNotch.title", value: "Window drag handle",
                comment: "General settings - toggle for the handle that drops from the window's top edge to move the window when the page runs edge to edge"),
            description: NSLocalizedString("settings.general.fork.windowDragNotch.description", value: "When the page runs edge to edge, a handle drops from the window's top edge as the pointer nears it, to drag the window by.",
                comment: "General settings - description under the window drag handle toggle"),
            isOn: $isEnabled)
    }
}

/// Settings → General: the Comfortable layout's top bar.
struct ForkTopBarSettingsSection: View {
    var body: some View {
        GeneralSectionView(title: NSLocalizedString("settings.general.fork.topBar.sectionTitle", value: "Top Bar (Comfortable layout)",
            comment: "General settings - title of the section for the Comfortable layout's top bar")) {
            GeneralContainerView {
                ForkTopBarScrollingTabsRow()
                Divider()
                ForkTopBarVideoRow()
            }
        }
    }
}

/// Settings → General: the Floating Tabs layout's panes.
struct ForkFloatingTabsSettingsSection: View {
    @AppStorage(ForkSettings.Key.floatingTabsLayout) private var floatingTabs = false

    var body: some View {
        GeneralSectionView(title: ForkTabManager.displayName) {
            GeneralContainerView {
                if !floatingTabs {
                    Text(NSLocalizedString("settings.general.fork.floatingTabs.inactiveHint", value: "Choose Floating Tabs under Layout mode to use these.",
                        comment: "General settings - hint at the top of the Floating Tabs section while another layout is chosen"))
                        .font(.system(size: 11))
                        .themedForeground(.textTertiary)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                }
                ForkFloatingTabsRows()
            }
        }
    }
}

/// Settings → General: sending tabs to and from Psi on a phone
/// (`ForkTabBridge`).
struct ForkSendToPhoneSettingsSection: View {
    @AppStorage(ForkSettings.Key.showsSendToPhoneButton) private var showsButton = true
    @ObservedObject private var bridge = ForkTabBridge.shared

    var body: some View {
        GeneralSectionView(title: NSLocalizedString("settings.general.fork.tabBridge.sectionTitle", value: "Send to Phone",
            comment: "General settings - title of the section for sending tabs to and from Psi on a phone")) {
            GeneralContainerView {
                ForkToggleRow(
                    title: NSLocalizedString("settings.general.fork.tabBridge.button.title", value: "Show the Send to Phone button",
                        comment: "General settings - toggle: show the button that sends tabs to Psi on a phone"),
                    description: NSLocalizedString("settings.general.fork.tabBridge.button.description", value: "In the address bar, the top bar and the Floating Tabs rail. File › Send to Phone works either way. Tabs travel over your Wi-Fi only, never through a server.",
                        comment: "General settings - description under the Send to Phone button toggle"),
                    isOn: $showsButton)
                Divider()
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(bridge.pairedPhone.map { String(format: NSLocalizedString("settings.general.fork.tabBridge.paired", value: "Paired with %@",
                            comment: "General settings - the phone Phi+ is paired with; %@ is its name"), $0) }
                             ?? NSLocalizedString("settings.general.fork.tabBridge.notPaired", value: "No phone paired",
                                comment: "General settings - no phone is paired for Send to Phone"))
                            .font(.system(size: 13))
                            .themedForeground(.textPrimary)
                        Text(bridge.pairedPhone == nil
                             ? NSLocalizedString("settings.general.fork.tabBridge.pairHint", value: "Click the Send to Phone button, or choose File › Send to Phone, to show a code for Psi.",
                                comment: "General settings - how to pair a phone")
                             : NSLocalizedString("settings.general.fork.tabBridge.receiveHint", value: "Tabs Psi sends open here in a new tab while Phi+ is open.",
                                comment: "General settings - what happens to tabs the paired phone sends"))
                            .font(.system(size: 11))
                            .themedForeground(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if bridge.pairedPhone != nil {
                        Button(NSLocalizedString("settings.general.fork.tabBridge.unpair", value: "Unpair",
                            comment: "General settings - button that forgets the paired phone")) { bridge.unpair() }
                            .controlSize(.small)
                    }
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Settings → General: video playback in pages.
struct ForkVideoSettingsSection: View {
    var body: some View {
        GeneralSectionView(title: NSLocalizedString("settings.general.fork.video.sectionTitle", value: "Video",
            comment: "General settings - title of the section for video playback options")) {
            GeneralContainerView {
                ForkVideoPiPButtonRow()
                Divider()
                ForkFullscreenHintRow()
            }
        }
    }
}

/// Settings → General → Floating Tabs: which buttons the rail shows. The
/// rail's right-click menu sets the same switches.
struct ForkRailButtonsRow: View {
    @AppStorage(ForkSettings.Key.tabCardsShowsBack) private var back = true
    @AppStorage(ForkSettings.Key.tabCardsShowsForward) private var forward = true
    @AppStorage(ForkSettings.Key.tabCardsShowsReload) private var reload = true
    @AppStorage(ForkSettings.Key.tabCardsShowsReader) private var reader = true
    @AppStorage(ForkSettings.Key.tabCardsShowsCopyLink) private var copyLink = true
    @AppStorage(ForkSettings.Key.tabCardsShowsAutoplay) private var autoplay = true
    @AppStorage(ForkSettings.Key.tabCardsShowsExtensions) private var extensions = true
    @AppStorage(ForkSettings.Key.tabCardsShowsSearch) private var search = true
    @AppStorage(ForkSettings.Key.tabCardsShowsDownloads) private var downloads = true
    @AppStorage(ForkSettings.Key.showsSendToPhoneButton) private var sendToPhone = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(NSLocalizedString("settings.general.fork.railButtons.title", value: "Rail buttons",
                    comment: "General settings - which buttons the Floating Tabs rail shows"))
                    .font(.system(size: 13))
                    .themedForeground(.textPrimary)
                Text(NSLocalizedString("settings.general.fork.railButtons.description", value: "Right-click the rail to change these there too.",
                    comment: "General settings - description under the Floating Tabs rail buttons"))
                    .font(.system(size: 11))
                    .themedForeground(.textSecondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), alignment: .leading, spacing: 8) {
                check(NSLocalizedString("settings.general.fork.railButtons.back", value: "Back", comment: "Floating Tabs rail button"), $back)
                check(NSLocalizedString("settings.general.fork.railButtons.forward", value: "Forward", comment: "Floating Tabs rail button"), $forward)
                check(NSLocalizedString("settings.general.fork.railButtons.reload", value: "Reload", comment: "Floating Tabs rail button"), $reload)
                check(NSLocalizedString("settings.general.fork.railButtons.search", value: "Search", comment: "Floating Tabs rail button"), $search)
                check(NSLocalizedString("settings.general.fork.railButtons.reader", value: "Reader", comment: "Floating Tabs rail button"), $reader)
                check(NSLocalizedString("settings.general.fork.railButtons.copyLink", value: "Copy Link", comment: "Floating Tabs rail button"), $copyLink)
                check(NSLocalizedString("settings.general.fork.railButtons.autoplay", value: "Autoplay", comment: "Floating Tabs rail button"), $autoplay)
                check(NSLocalizedString("settings.general.fork.railButtons.extensions", value: "Extensions", comment: "Floating Tabs rail button"), $extensions)
                check(NSLocalizedString("settings.general.fork.railButtons.downloads", value: "Downloads", comment: "Floating Tabs rail button"), $downloads)
                check(NSLocalizedString("settings.general.fork.railButtons.sendToPhone", value: "Send to Phone", comment: "Floating Tabs rail button"), $sendToPhone)
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func check(_ title: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.system(size: 12))
                .themedForeground(.textPrimary)
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
    }
}

/// One labelled switch, in the style of the settings panes' toggle rows.
struct ForkToggleRow: View {
    let title: String
    let description: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13))
                    .themedForeground(.textPrimary)
                if let description {
                    Text(description)
                        .font(.system(size: 11))
                        .themedForeground(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .themedTint(.themeColor)
                .labelsHidden()
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Settings → Spaces: which tabs the tab switcher and ⌘1–⌘8 skip.
struct ForkTabExclusionSettingsRows: View {
    @AppStorage(ForkSettings.Key.tabSwitcherExcludesPinnedTabs) private var switcherSkipsPinned = true
    @AppStorage(ForkSettings.Key.tabSwitcherIncludesUnloaded) private var switcherIncludesUnloaded = true
    @AppStorage(ForkSettings.Key.numberShortcutsExcludePinnedTabs) private var numbersSkipPinned = true
    @AppStorage(ForkSettings.Key.tabSelectionExcludesClosedFolders) private var skipsClosedFolders = true
    @AppStorage(ForkSettings.Key.tabNumbersOnCommand) private var numbersOnCommand = true
    @AppStorage(ForkSettings.Key.commandReveals) private var commandReveals = true
    @AppStorage(ForkSettings.Key.tabNumbersCommandKey) private var numbersCommandKey = ForkTabNumbers.CommandKey.either.rawValue

    var body: some View {
        VStack(spacing: 0) {
            ForkToggleRow(
                title: NSLocalizedString("settings.spaces.fork.switcherSkipsPinned.title", value: "Tab Switcher skips pinned tabs",
                    comment: "Spaces settings - toggle that leaves pinned tabs out of the Ctrl-Tab tab switcher"),
                description: nil, isOn: $switcherSkipsPinned)
            Divider()
            ForkToggleRow(
                title: NSLocalizedString("settings.spaces.fork.switcherIncludesUnloaded.title", value: "Tab Switcher includes unloaded tabs",
                    comment: "Spaces settings - toggle: the Ctrl-Tab tab switcher also lists the Space's other tabs, unloaded ones included, after the recent ones"),
                description: NSLocalizedString("settings.spaces.fork.switcherIncludesUnloaded.description", value: "After your recent tabs, Ctrl-Tab lists the Space's other tabs too, including ones that haven't loaded yet.",
                    comment: "Spaces settings - description under the toggle that includes unloaded tabs in the tab switcher"),
                isOn: $switcherIncludesUnloaded)
            Divider()
            ForkToggleRow(
                title: NSLocalizedString("settings.spaces.fork.numbersSkipPinned.title", value: "⌘1–⌘8 skip pinned tabs",
                    comment: "Spaces settings - toggle that makes the Command-number tab shortcuts count from the first tab that is not pinned"),
                description: NSLocalizedString("settings.spaces.fork.numbersSkipPinned.description", value: "⌘1 selects the first tab after your pinned tabs.",
                    comment: "Spaces settings - description under the toggle that makes Command-number shortcuts skip pinned tabs"),
                isOn: $numbersSkipPinned)
            Divider()
            ForkToggleRow(
                title: NSLocalizedString("settings.spaces.fork.skipClosedFolders.title", value: "Skip tabs in closed folders",
                    comment: "Spaces settings - toggle that leaves tabs inside collapsed folders and tab groups out of the tab switcher and Command-number shortcuts"),
                description: NSLocalizedString("settings.spaces.fork.skipClosedFolders.description", value: "The Tab Switcher and ⌘1–⌘8 leave out tabs inside collapsed folders and tab groups.",
                    comment: "Spaces settings - description under the toggle that skips tabs in closed folders"),
                isOn: $skipsClosedFolders)
            Divider()
            ForkToggleRow(
                title: NSLocalizedString("settings.spaces.fork.numbersOnCommand.title", value: "Show tab numbers while holding ⌘",
                    comment: "Spaces settings - toggle that shows each tab's Command-number shortcut in place of its icon while Command is held"),
                description: NSLocalizedString("settings.spaces.fork.numbersOnCommand.description", value: "Numbers replace tab icons in the sidebar, top bar and tab panel, open folders included.",
                    comment: "Spaces settings - description under the toggle that shows tab numbers while Command is held"),
                isOn: $numbersOnCommand)
            Divider()
            ForkToggleRow(
                title: NSLocalizedString("settings.spaces.fork.commandReveals.title", value: "Holding ⌘ reveals the hidden top bar",
                    comment: "Spaces settings - toggle: holding Command slides in a hidden top bar, or opens the Floating Tabs panel"),
                description: NSLocalizedString("settings.spaces.fork.commandReveals.description", value: "A hidden top bar slides in, or in Floating Tabs the tab panel opens, for as long as ⌘ is held. ⌘S keeps it open.",
                    comment: "Spaces settings - description under the toggle that makes holding Command reveal the hidden top bar or tab panel"),
                isOn: $commandReveals)
            if numbersOnCommand || commandReveals {
                Divider()
                HStack(spacing: 12) {
                    Text(NSLocalizedString("settings.spaces.fork.numbersCommandKey.title", value: "⌘ key that shows them",
                        comment: "Spaces settings - picker for which Command key, held, shows the tab numbers"))
                        .font(.system(size: 13))
                        .themedForeground(.textPrimary)
                    Spacer(minLength: 12)
                    Picker("", selection: $numbersCommandKey) {
                        Text(NSLocalizedString("settings.spaces.fork.numbersCommandKey.either", value: "Either",
                            comment: "Spaces settings - option: either Command key shows the tab numbers"))
                            .tag(ForkTabNumbers.CommandKey.either.rawValue)
                        Text(NSLocalizedString("settings.spaces.fork.numbersCommandKey.left", value: "Left ⌘",
                            comment: "Spaces settings - option: only the left Command key shows the tab numbers"))
                            .tag(ForkTabNumbers.CommandKey.left.rawValue)
                        Text(NSLocalizedString("settings.spaces.fork.numbersCommandKey.right", value: "Right ⌘",
                            comment: "Spaces settings - option: only the right Command key shows the tab numbers"))
                            .tag(ForkTabNumbers.CommandKey.right.rawValue)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                .padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Settings → Navigations: the system-wide "Open Address Bar from Any App".
struct ForkAddressBarShortcutSection: View {
    @AppStorage(ForkSettings.Key.addressBarGlobalShortcutEnabled) private var isEnabled = true
    @State private var status = AppController.shared?.forkAddressBarShortcutRegistrar.status ?? .disabled
    @State private var shortcut = Shortcuts.key(for: .FORK_OPEN_ADDRESS_BAR_ANYWHERE)?.displayString ?? "—"

    private var statusDescription: String? {
        switch status {
        case .disabled: return nil
        case .registered:
            return NSLocalizedString("settings.navigations.fork.addressBarShortcut.registered", value: "Works while any app is active. Change the key in Shortcuts.",
                comment: "Navigations settings - status when the system-wide open-address-bar shortcut is registered")
        case .unassigned:
            return NSLocalizedString("settings.navigations.fork.addressBarShortcut.unassigned", value: "Assign an Open Address Bar from Any App shortcut in Shortcuts.",
                comment: "Navigations settings - status when the system-wide open-address-bar shortcut has no key assigned")
        case .unsupported, .failed:
            return NSLocalizedString("settings.navigations.fork.addressBarShortcut.unavailable", value: "This shortcut can't be used system-wide, often because another app owns it. Choose another in Shortcuts.",
                comment: "Navigations settings - status when the system-wide open-address-bar shortcut could not be registered")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(NSLocalizedString("settings.navigations.fork.addressBarShortcut.sectionTitle", value: "Address Bar",
                comment: "Navigations settings - title of the section for the system-wide open-address-bar shortcut"))
                .font(.system(size: 12))
                .themedForeground(.textSecondary)
            SettingsDetailCard {
                ForkToggleRow(
                    title: String(format: NSLocalizedString("settings.navigations.fork.addressBarShortcut.title", value: "Open the address bar when pressing %@ in any app",
                        comment: "Navigations settings - toggle for the system-wide open-address-bar shortcut; %@ is the shortcut, such as ⌥Space"), shortcut),
                    description: statusDescription,
                    isOn: $isEnabled)
            }
        }
        .onChange(of: isEnabled) { _, enabled in
            AppController.shared?.forkAddressBarShortcutRegistrar.setEnabled(enabled)
        }
        .onReceive(NotificationCenter.default.publisher(for: KioskGlobalShortcutRegistrar.statusDidChangeNotification)) { _ in
            status = AppController.shared?.forkAddressBarShortcutRegistrar.status ?? .disabled
        }
        .onReceive(NotificationCenter.default.publisher(for: .shortcutsDidChange)) { _ in
            shortcut = Shortcuts.key(for: .FORK_OPEN_ADDRESS_BAR_ANYWHERE)?.displayString ?? "—"
        }
    }
}

/// Settings → Spaces: live hover cards for Gmail and TickTick pinned tabs.
struct ForkPinnedPreviewSettingsRow: View {
    @AppStorage(ForkSettings.Key.pinnedTabLivePreviewsEnabled) private var isEnabled = true
    @AppStorage(ForkSettings.Key.gmailCardSource) private var gmailSource: GmailCardSource = .website
    @AppStorage(ForkSettings.Key.mailCardActionsApp) private var mailActionsApp: MailCardActionsApp = .thunderbird
    @AppStorage(ForkSettings.Key.tickTickCardSource) private var tickTickSource: TickTickCardSource = .native

    var body: some View {
        VStack(spacing: 0) {
            ForkToggleRow(
                title: NSLocalizedString("settings.spaces.fork.pinnedLivePreviews.title", value: "Live previews for Gmail and TickTick pinned tabs",
                    comment: "Spaces settings - toggle for interactive hover cards on Gmail and TickTick pinned tabs"),
                description: NSLocalizedString("settings.spaces.fork.pinnedLivePreviews.description", value: "Hover the pinned tab to see and use the site in a small card.",
                    comment: "Spaces settings - description under the live pinned-tab preview toggle"),
                isOn: $isEnabled)
            if isEnabled {
                Divider()
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(NSLocalizedString("settings.spaces.fork.gmailCardSource.title", value: "Gmail card shows",
                            comment: "Spaces settings - picker for what the Gmail pinned tab's hover card shows"))
                            .font(.system(size: 13))
                            .themedForeground(.textPrimary)
                        Text(NSLocalizedString("settings.spaces.fork.gmailCardSource.description", value: "Thunderbird shows your latest mail from the Thunderbird app, through a small add-on the card helps you install.",
                            comment: "Spaces settings - description under the Gmail card source picker"))
                            .font(.system(size: 11))
                            .themedForeground(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Picker("", selection: $gmailSource) {
                        ForEach(GmailCardSource.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                .padding(.vertical, 12)
                if gmailSource == .thunderbird {
                    Divider()
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(NSLocalizedString("settings.spaces.fork.mailCardActionsApp.title", value: "Mail card buttons open",
                                comment: "Spaces settings - picker for the app the Thunderbird mail card's New Message, Reply and Open buttons use"))
                                .font(.system(size: 13))
                                .themedForeground(.textPrimary)
                            Text(NSLocalizedString("settings.spaces.fork.mailCardActionsApp.description", value: "New Message, Reply, Reply All and Open go to this app. The list still comes from Thunderbird, and Archive and Mark as Read work in the card.",
                                comment: "Spaces settings - description under the mail card buttons picker"))
                                .font(.system(size: 11))
                                .themedForeground(.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 12)
                        Picker("", selection: $mailActionsApp) {
                            ForEach(MailCardActionsApp.allCases) { option in
                                Text(option.displayName).tag(option)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                    }
                    .padding(.vertical, 12)
                }
                Divider()
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(NSLocalizedString("settings.spaces.fork.tickTickCardSource.title", value: "TickTick card shows",
                            comment: "Spaces settings - picker for what the TickTick pinned tab's hover card shows"))
                            .font(.system(size: 13))
                            .themedForeground(.textPrimary)
                        Text(NSLocalizedString("settings.spaces.fork.tickTickCardSource.description", value: "Task list shows your tasks natively, from TickTick's API with your API token. The TickTick app doesn't need to be open.",
                            comment: "Spaces settings - description under the TickTick card source picker"))
                            .font(.system(size: 11))
                            .themedForeground(.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Picker("", selection: $tickTickSource) {
                        ForEach(TickTickCardSource.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                .padding(.vertical, 12)
            }
        }
        .onChange(of: gmailSource) { _, source in
            if source == .thunderbird { ForkThunderbirdMail.shared.start() }
        }
    }
}
