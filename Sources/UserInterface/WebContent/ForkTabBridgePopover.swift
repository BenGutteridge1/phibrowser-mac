// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import SwiftUI

/// Fork: the Send to Phone button's popover (`ForkTabBridge`). Paired, it
/// sends the tabs ticked in a list of the Space's tabs (the one in front to
/// start with) to Psi; not yet, it shows the code Psi asks for. Themed from the window's Space, as the Downloads
/// popover is.
@MainActor
enum ForkSendToPhone {
    static let symbol = "iphone"

    static var title: String {
        NSLocalizedString("tabBridge.button", value: "Send to Phone",
            comment: "Send to Phone - tooltip and title of the button that sends tabs to Psi on a paired phone")
    }

    private static var popover: NSPopover?

    /// Opens the popover under `anchor`, or shuts it if it is already open
    /// there.
    static func toggle(from anchor: NSView, state: BrowserState?) {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let state, anchor.window != nil else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = anchor.themeStateProvider.currentAppearance.nsAppearance
        let host = ThemedHostingController(
            rootView: ForkSendToPhoneView(state: state) { [weak popover] in popover?.performClose(nil) },
            themeSource: anchor.themeStateProvider)
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        self.popover = popover
        // A code shows only while the popover is up. (SwiftUI's disappear
        // isn't reliable in a popover, so its close is watched here.)
        let bridge = ForkTabBridge.shared
        if bridge.pairedPhone == nil { bridge.beginPairing() }
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: popover, queue: .main) { _ in
            MainActor.assumeIsolated {
                if bridge.pairingCode != nil { bridge.endPairing() }
                if let token { NotificationCenter.default.removeObserver(token) }
            }
        }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    /// File › Send to Phone: from the window's own button if one is showing,
    /// otherwise from the top of the page.
    static func toggleFromMenu(in controller: SpaceSessionController?) {
        guard let controller, let window = controller.window else { return }
        let buttons = (window.contentView.map(Self.buttons(in:)) ?? []).filter { !$0.isHiddenOrHasHiddenAncestor && $0.window != nil }
        if let button = buttons.first {
            toggle(from: button, state: controller.browserState)
            return
        }
        guard let content = window.contentView else { return }
        let anchor = ForkSendToPhoneAnchor(frame: NSRect(x: content.bounds.midX - 1, y: content.bounds.maxY - 48, width: 2, height: 2))
        anchor.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        content.addSubview(anchor)
        toggle(from: anchor, state: controller.browserState)
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: popover, queue: .main) { _ in
            MainActor.assumeIsolated {
                anchor.removeFromSuperview()
                if let token { NotificationCenter.default.removeObserver(token) }
            }
        }
    }

    private static func buttons(in view: NSView) -> [NSView] {
        if view.identifier == ForkSendToPhoneAnchor.buttonIdentifier { return [view] }
        return view.subviews.flatMap(buttons(in:))
    }
}

/// Marks a Send to Phone button so the menu can open from it; also stands
/// in for one when none is showing.
final class ForkSendToPhoneAnchor: NSView {
    static let buttonIdentifier = NSUserInterfaceItemIdentifier("fork.sendToPhoneButton")
}

private struct ForkSendToPhoneView: View {
    let state: BrowserState
    let close: () -> Void

    @ObservedObject private var bridge = ForkTabBridge.shared
    @State private var sending = false
    @State private var result: Result?
    /// Ticked tabs, by guid; the tab in front to start with.
    @State private var selected: Set<Int> = []
    @State private var seeded = false

    private enum Result: Equatable {
        case sent(String), queued(String), failed
        var isFailure: Bool { self == .failed }
    }

    private static let rowHeight: CGFloat = 30
    private static let listMaxHeight: CGFloat = 214

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.6)
            Group {
                if bridge.pairedPhone == nil {
                    pairing
                } else {
                    sendingControls
                }
            }
            .padding(14)
        }
        .frame(width: 310)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().themedFill(.themeColor).opacity(0.16)
                Image(systemName: ForkSendToPhone.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .themedForeground(.themeColor)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(bridge.pairedPhone == nil
                     ? NSLocalizedString("tabBridge.pair.title", value: "Pair with Psi", comment: "Send to Phone popover - title while no phone is paired")
                     : ForkSendToPhone.title)
                    .font(.system(size: 13, weight: .semibold))
                    .themedForeground(.textPrimary)
                Text(NSLocalizedString("tabBridge.subtitle", value: "Over your Wi-Fi. No account, nothing leaves your network.",
                    comment: "Send to Phone popover - subtitle under the title"))
                    .font(.system(size: 11))
                    .themedForeground(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: Pairing

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 10) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, Int((bridge.pairingExpiry ?? .distantPast).timeIntervalSince(context.date)))
                VStack(spacing: 6) {
                    Text(formatted(bridge.pairingCode ?? "------"))
                        .font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
                        .tracking(2)
                        .themedForeground(remaining > 0 ? .textPrimary : .textTertiary)
                        .textSelection(.enabled)
                    if remaining > 0 {
                        Text(String(format: NSLocalizedString("tabBridge.pair.expires", value: "Expires in %d:%02d",
                            comment: "Send to Phone popover - how long the pairing code still works, as minutes:seconds"), remaining / 60, remaining % 60))
                            .font(.system(size: 11).monospacedDigit())
                            .themedForeground(.textSecondary)
                    } else {
                        ForkBridgeButton(title: NSLocalizedString("tabBridge.pair.newCode", value: "New Code",
                            comment: "Send to Phone popover - button that shows a fresh pairing code after the last one expired"),
                                         prominent: false) { bridge.beginPairing() }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).themedFill(.hover))
            }
            Text(NSLocalizedString("tabBridge.pair.steps", value: "On your phone, open Psi › Settings › Phi+ on your Mac, turn it on, tap Pair with Phi+ and type this code. You only pair once.",
                comment: "Send to Phone popover - how to pair from the phone"))
                .font(.system(size: 11))
                .themedForeground(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func formatted(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }

    // MARK: Sending

    private var currentTab: Tab? { state.focusingTab }

    /// The Space's web tabs, and the one in front if it is pinned.
    private var spaceTabs: [Tab] {
        var tabs = state.normalTabs.filter { Self.sendable($0.url) }
        if let current = currentTab, Self.sendable(current.url), !tabs.contains(where: { $0 === current }) {
            tabs.insert(current, at: 0)
        }
        return tabs
    }

    private static func sendable(_ url: String?) -> Bool {
        guard let url else { return false }
        return url.hasPrefix("https://") || url.hasPrefix("http://")
    }

    private var sendingControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            phoneRow
            if state.isIncognito {
                Text(NSLocalizedString("tabBridge.send.incognito", value: "Tabs in private windows stay on this Mac.",
                    comment: "Send to Phone popover - why sending is off in a private window"))
                    .font(.system(size: 11))
                    .themedForeground(.textSecondary)
            } else {
                tabPicker
                let chosen = spaceTabs.filter { selected.contains($0.guid) }
                ForkBridgeButton(title: chosen.count == 1
                                 ? NSLocalizedString("tabBridge.send.one", value: "Send 1 Tab",
                                     comment: "Send to Phone popover - button that sends the one ticked tab to the phone")
                                 : String(format: NSLocalizedString("tabBridge.send.many", value: "Send %d Tabs",
                                     comment: "Send to Phone popover - button that sends the ticked tabs to the phone; %d is how many"), chosen.count),
                                 prominent: true, enabled: !sending && !chosen.isEmpty) {
                    send(chosen.compactMap { tab in tab.url.map { ($0, tab.title) } })
                }
            }
            if let result {
                Label(resultText(result), systemImage: result.isFailure ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.system(size: 11))
                    .themedForeground(result.isFailure ? .textSecondary : .themeColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            HStack {
                Text(NSLocalizedString("tabBridge.footer", value: "Tabs your phone sends open here in a new tab.",
                    comment: "Send to Phone popover - footer about tabs arriving from the phone"))
                    .font(.system(size: 11))
                    .themedForeground(.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                ForkBridgeTextButton(title: NSLocalizedString("tabBridge.unpair", value: "Unpair",
                    comment: "Send to Phone popover - button that forgets the paired phone")) {
                    bridge.unpair()
                    bridge.beginPairing()
                }
            }
        }
        .animation(.easeInOut(duration: 0.15), value: result)
        .onAppear {
            guard !seeded else { return }
            seeded = true
            if let current = currentTab, Self.sendable(current.url) { selected = [current.guid] }
        }
    }

    /// The Space's tabs, ticked to send. Scrolls past a handful.
    private var tabPicker: some View {
        let tabs = spaceTabs
        let allTicked = !tabs.isEmpty && tabs.allSatisfy { selected.contains($0.guid) }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(NSLocalizedString("tabBridge.send.listTitle", value: "Tabs in This Space",
                    comment: "Send to Phone popover - heading over the list of tabs to choose from"))
                    .font(.system(size: 11, weight: .medium))
                    .themedForeground(.textSecondary)
                Spacer(minLength: 8)
                if tabs.count > 1 {
                    ForkBridgeTextButton(title: allTicked
                        ? NSLocalizedString("tabBridge.send.selectNone", value: "Select None", comment: "Send to Phone popover - unticks every tab")
                        : NSLocalizedString("tabBridge.send.selectAll", value: "Select All", comment: "Send to Phone popover - ticks every tab")) {
                        selected = allTicked ? [] : Set(tabs.map(\.guid))
                    }
                }
            }
            if tabs.isEmpty {
                Text(NSLocalizedString("tabBridge.send.noTabs", value: "No web pages open in this Space.",
                    comment: "Send to Phone popover - the Space has no tabs that can be sent"))
                    .font(.system(size: 11))
                    .themedForeground(.textTertiary)
                    .padding(.vertical, 6)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(tabs, id: \.guid) { tab in
                            ForkBridgeTabRow(tab: tab, isCurrent: tab === currentTab,
                                             ticked: selected.contains(tab.guid), height: Self.rowHeight) {
                                if selected.contains(tab.guid) { selected.remove(tab.guid) } else { selected.insert(tab.guid) }
                            }
                        }
                    }
                }
                .scrollIndicators(.automatic)
                .frame(height: min(CGFloat(tabs.count) * Self.rowHeight, Self.listMaxHeight))
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).themedFill(.hover).opacity(0.45))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var phoneRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(bridge.phoneReachable ? Color.green : Color.clear)
                .overlay(Circle().themedStroke(.textTertiary, lineWidth: bridge.phoneReachable ? 0 : 1))
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(bridge.pairedPhone ?? "")
                    .font(.system(size: 12, weight: .medium))
                    .themedForeground(.textPrimary)
                Text(phoneStatus)
                    .font(.system(size: 11))
                    .themedForeground(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private var phoneStatus: String {
        if bridge.phoneReachable {
            return NSLocalizedString("tabBridge.phone.ready", value: "Psi is open on this Wi-Fi", comment: "Send to Phone popover - the paired phone can take tabs now")
        }
        if bridge.queuedCount > 0 {
            return String(format: NSLocalizedString("tabBridge.phone.waiting", value: "%d waiting until Psi is opened on your phone",
                comment: "Send to Phone popover - how many sent tabs are waiting for the phone; %d is how many"), bridge.queuedCount)
        }
        return NSLocalizedString("tabBridge.phone.closed", value: "Psi isn't open. Tabs you send open when it is.",
            comment: "Send to Phone popover - the paired phone isn't connected; sent tabs wait for it")
    }

    private func resultText(_ result: Result) -> String {
        switch result {
        case .sent(let text), .queued(let text): return text
        case .failed: return NSLocalizedString("tabBridge.send.failed", value: "Phi+ isn't paired with a phone.",
            comment: "Send to Phone popover - sending failed because nothing is paired")
        }
    }

    private func send(_ tabs: [(url: String, title: String)]) {
        sending = true
        result = nil
        bridge.send(tabs) { outcome in
            sending = false
            switch outcome {
            case .sent:
                result = .sent(tabs.count == 1
                    ? NSLocalizedString("tabBridge.send.sentOne", value: "Sent to your phone", comment: "Send to Phone popover - one tab was sent")
                    : String(format: NSLocalizedString("tabBridge.send.sentMany", value: "Sent %d tabs to your phone", comment: "Send to Phone popover - several tabs were sent; %d is how many"), tabs.count))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { close() }
            case .queued:
                result = .queued(NSLocalizedString("tabBridge.send.queued", value: "They'll open on your phone next time Psi is open, while Phi+ stays open.",
                    comment: "Send to Phone popover - the phone isn't connected, so sent tabs wait for it"))
            case .notPaired:
                result = .failed
            }
        }
    }
}

/// One tab in the popover's list: a tick, its icon and title, and its site.
private struct ForkBridgeTabRow: View {
    let tab: Tab
    let isCurrent: Bool
    let ticked: Bool
    let height: CGFloat
    let toggle: () -> Void

    @State private var hovering = false
    @State private var icon: NSImage?

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .themedForeground(ticked ? .themeColor : .textTertiary)
                Group {
                    if let icon {
                        Image(nsImage: icon).resizable().interpolation(.high)
                    } else {
                        Image(systemName: "globe").resizable().themedForeground(.textTertiary)
                    }
                }
                .frame(width: 14, height: 14)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                Text(tab.title.isEmpty ? (tab.url ?? "") : tab.title)
                    .font(.system(size: 12, weight: isCurrent ? .medium : .regular))
                    .themedForeground(.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let host = tab.url.flatMap(URL.init(string:))?.host {
                    Text(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
                        .font(.system(size: 10))
                        .themedForeground(.textTertiary)
                        .lineLimit(1)
                        .frame(maxWidth: 90, alignment: .trailing)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).themedFill(.hover).opacity(hovering ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .task(id: tab.liveFaviconRevision) {
            icon = (tab.liveFaviconData ?? tab.cachedFaviconData).flatMap(NSImage.init(data:))
        }
    }
}

/// A full-width button in the popover: the Space's colour when prominent,
/// the hover fill otherwise.
private struct ForkBridgeButton: View {
    let title: String
    var subtitle: String?
    let prominent: Bool
    var enabled = true
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .opacity(0.75)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .modifier(ForkBridgeButtonLook(prominent: prominent, hovering: hovering && enabled))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.15), value: hovering)
    }
}

private struct ForkBridgeButtonLook: ViewModifier {
    let prominent: Bool
    let hovering: Bool

    func body(content: Content) -> some View {
        if prominent {
            content
                .foregroundStyle(Color.white)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).themedFill(hovering ? .themeColorOnHover : .themeColor))
        } else {
            content
                .themedForeground(.textPrimary)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).themedFill(.hover).opacity(hovering ? 1 : 0.6))
        }
    }
}

private struct ForkBridgeTextButton: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .themedForeground(hovering ? .textPrimary : .textSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5).themedFill(.hover).opacity(hovering ? 1 : 0))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
