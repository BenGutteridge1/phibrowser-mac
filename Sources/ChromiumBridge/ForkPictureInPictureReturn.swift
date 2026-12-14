// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit

/// Fork: picture-in-picture's buttons, pressed while you are working in
/// another app. Back to tab (top left) brings Phi+ forward on the video's
/// tab. Minimise (top right, beside close) puts the video back in its tab
/// and gives the front back to the app you were in, as closing does.
///
/// Chromium handles minimise as a back to tab, so the two are told apart by
/// where the click landed.
///
/// A click on a picture-in-picture window makes it key and activates Phi+
/// (`PictureInPictureActivationHandOff`). Back to tab then has Chromium ask
/// for the tab's window (`SpaceManager.presentHostedWindow`), which comes
/// forward as usual. A close asks for nothing, so without this Phi+ would be
/// left in front: shortly after the click, if the window has gone and no
/// back to tab came, the previous app is brought back.
@MainActor
enum ForkPictureInPictureReturn {
    /// How soon after a click in a picture-in-picture window Chromium's
    /// request counts as that click's back-to-tab.
    static let clickWindow: TimeInterval = 1.5

    private static var observers: [NSObjectProtocol] = []
    private static var mouseMonitor: Any?
    /// The last other app that was frontmost.
    private static var previousApp: NSRunningApplication?
    /// Phi+ came to the front through a click on a picture-in-picture window,
    /// and nothing outside one has been clicked since.
    private static var frontOnlyThroughPictureInPicture = false
    /// `systemUptime` of the last click in a picture-in-picture window.
    private static var lastPictureInPictureClick: TimeInterval?
    /// `systemUptime` of the last back to tab, so a close isn't mistaken for one.
    private static var lastBackToTab: TimeInterval?
    /// The last click in a picture-in-picture window was on its minimise button.
    private static var lastClickWasMinimise = false

    static func install() {
        guard observers.isEmpty else { return }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app != NSRunningApplication.current else { return }
            MainActor.assumeIsolated { previousApp = app }
        })
        let center = NotificationCenter.default
        // Synchronous, as AppKit posts it: the clicked window is key already.
        observers.append(center.addObserver(
            forName: NSApplication.willBecomeActiveNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                frontOnlyThroughPictureInPicture = NSApp.keyWindow.map(isPictureInPicture) ?? false
            }
        })
        observers.append(center.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated { frontOnlyThroughPictureInPicture = false }
        })
        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]
        ) { event in
            MainActor.assumeIsolated {
                if let window = event.window, isPictureInPicture(window) {
                    lastPictureInPictureClick = ProcessInfo.processInfo.systemUptime
                    if event.type == .leftMouseDown { lastClickWasMinimise = isOnMinimiseButton(event, in: window) }
                    if event.type == .leftMouseUp { watchForClose(PictureInPictureOnlyDesktop.attachedTo(window)) }
                } else if event.type != .leftMouseUp {
                    frontOnlyThroughPictureInPicture = false
                }
            }
            return event
        }
    }

    /// Whether a request to show a browser window is back-to-tab pressed
    /// from another app.
    static var isBackToTabFromAnotherApp: Bool {
        guard frontOnlyThroughPictureInPicture, NSApp.isActive,
              let click = lastPictureInPictureClick,
              ProcessInfo.processInfo.systemUptime - click < clickWindow,
              let app = previousApp, !app.isTerminated else { return false }
        return true
    }

    /// Whether a back to tab requested from another app came from the
    /// minimise button. If so the video's window is shown without taking
    /// the front, and the app you were in gets it back.
    static func minimiseFromAnotherApp() -> Bool {
        guard lastClickWasMinimise else { return false }
        lastClickWasMinimise = false
        lastBackToTab = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async {
            MainActor.assumeIsolated { returnToPreviousApp(reason: "picture-in-picture minimised") }
        }
        return true
    }

    /// Picture-in-picture's top-right buttons: close at the corner, minimise
    /// to its left. Back to tab sits at the top left.
    private static func isOnMinimiseButton(_ event: NSEvent, in window: NSWindow) -> Bool {
        let point = event.locationInWindow
        let size = window.frame.size
        return point.y > size.height - 56 && point.x > size.width / 2 && point.x < size.width - 48
    }

    /// Back to tab is bringing Phi+ forward: it stays there.
    static func noteBackToTab() {
        lastBackToTab = ProcessInfo.processInfo.systemUptime
        frontOnlyThroughPictureInPicture = false
    }

    /// After a click in `window`, looks twice (closing can animate) for the
    /// window having gone without a back to tab.
    /// A minimise asks for the tab's window as a back to tab does (a Space
    /// window through `minimiseFromAnotherApp`; a kiosk window directly), so
    /// after one the window's going is enough.
    private static func watchForClose(_ window: NSWindow) {
        guard frontOnlyThroughPictureInPicture else { return }
        let click = ProcessInfo.processInfo.systemUptime
        let minimised = lastClickWasMinimise
        weak var watched = window
        for delay in [0.35, 0.9] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated {
                    guard frontOnlyThroughPictureInPicture, NSApp.isActive,
                          minimised || (lastBackToTab ?? 0) < click,
                          watched.map({ !$0.isVisible }) ?? true else { return }
                    returnToPreviousApp(reason: minimised ? "picture-in-picture minimised" : "picture-in-picture closed")
                }
            }
        }
    }

    /// Gives the front back to the app the user was in.
    private static func returnToPreviousApp(reason: String) {
        frontOnlyThroughPictureInPicture = false
        lastPictureInPictureClick = nil
        guard let app = previousApp, !app.isTerminated else { return }
        AppLogInfo("[PiPReturn] \(reason) from another app; returning to \(app.bundleIdentifier ?? "app")")
        NSApp.yieldActivation(to: app)
        app.activate()
    }

    private static func isPictureInPicture(_ window: NSWindow) -> Bool {
        ChromiumLauncher.sharedInstance().bridge?.isPictureInPictureWindow?(
            PictureInPictureOnlyDesktop.attachedTo(window)) == true
    }
}

/// Fork: a Phi+ LIVE badge over picture-in-picture's own. Chromium draws a
/// light-blue "LIVE" label for a live stream in the window's bottom-left
/// corner, where a recording shows its time, and fades it in and out with
/// the rest of the controls. This lays a capsule in the accent of the Space
/// the video plays in (a kiosk's, the Space it opens into), with
/// a pulsing dot, over that label, and follows the controls the same way:
/// shown while the pointer is over the window, hidden 2.5 s after it stops
/// moving or as soon as it leaves.
///
/// Chromium's label sits about 16 pt from the left, just above the progress
/// bar (31 to 44 pt up, measured in Phi+'s window); the badge is a little
/// larger so it covers it whole.
@MainActor
enum ForkPictureInPictureLiveBadge {
    /// The media controllers that see a live stream in picture in picture,
    /// each with the session the stream plays in.
    private static var liveOwners: [ObjectIdentifier: WeakState] = [:]
    private static var badges: [ObjectIdentifier: BadgeView] = [:]

    private struct WeakState { weak var state: BrowserState? }

    /// Called by each media controller whenever what it sees changes: the
    /// session of the live stream it sees in picture in picture, nil
    /// (`.some(nil)` when the session has gone) or none.
    static func setLive(_ session: BrowserState??, from owner: ObjectIdentifier) {
        let previous = liveOwners[owner]
        if let session { liveOwners[owner] = WeakState(state: session) } else { liveOwners[owner] = nil }
        if previous?.state !== liveOwners[owner]?.state { badges.values.forEach { $0.applyColours() } }
        guard (previous != nil) != (session != nil) else { return }
        // The window may not exist yet when playback first reports.
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { MainActor.assumeIsolated { refresh() } }
    }

    private static func refresh() {
        let live = !liveOwners.isEmpty
        let windows = live ? NSApp.windows.filter { window in
            window.isVisible && ChromiumLauncher.sharedInstance().bridge?.isPictureInPictureWindow?(window) == true
        } : []
        let ids = Set(windows.map(ObjectIdentifier.init))
        for (id, badge) in badges where !ids.contains(id) {
            badge.detach()
            badges[id] = nil
        }
        for window in windows where badges[ObjectIdentifier(window)] == nil {
            guard let content = window.contentView else { continue }
            let badge = BadgeView()
            badge.attach(to: content)
            badges[ObjectIdentifier(window)] = badge
        }
    }

    private final class BadgeView: NSView {
        private static let left: CGFloat = 13
        private static let bottom: CGFloat = 27
        private static let height: CGFloat = 20
        private static let hideDelay: TimeInterval = 2.5

        private let label = NSTextField(labelWithString: NSLocalizedString(
            "pictureInPicture.fork.live", value: "LIVE",
            comment: "Picture in picture - badge shown over a live stream"))
        private let dot = NSView()
        private var trackingArea: NSTrackingArea?
        private weak var host: NSView?
        private var hideTimer: Timer?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = Self.height / 2
            layer?.cornerCurve = .continuous
            layer?.borderWidth = 1
            layer?.shadowOpacity = 0.25
            layer?.shadowRadius = 4
            layer?.shadowOffset = .zero
            label.font = .systemFont(ofSize: 10.5, weight: .bold)
            label.attributedStringValue = NSAttributedString(string: label.stringValue, attributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .bold), .kern: 0.6,
            ])
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3
            addSubview(dot)
            addSubview(label)
            alphaValue = 0
            applyColours()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        /// Clicks go through to the window below.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func attach(to content: NSView) {
            host = content
            label.sizeToFit()
            let width = ceil(8 + 6 + 5 + label.frame.width + 9)
            let y = content.isFlipped ? content.bounds.height - Self.bottom - Self.height : Self.bottom
            frame = NSRect(x: Self.left, y: y, width: max(width, 40), height: Self.height)
            autoresizingMask = content.isFlipped ? [.maxXMargin, .minYMargin] : [.maxXMargin, .maxYMargin]
            dot.frame = NSRect(x: 8, y: (Self.height - 6) / 2, width: 6, height: 6)
            label.frame.origin = NSPoint(x: 19, y: (Self.height - label.frame.height) / 2)
            content.addSubview(self, positioned: .above, relativeTo: nil)
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            content.addTrackingArea(area)
            trackingArea = area
            startPulse()
            if let window = content.window,
               content.bounds.contains(content.convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                show()
            }
        }

        func detach() {
            hideTimer?.invalidate()
            if let trackingArea { host?.removeTrackingArea(trackingArea) }
            removeFromSuperview()
        }

        override func mouseEntered(with event: NSEvent) { show() }
        override func mouseMoved(with event: NSEvent) { show() }
        override func mouseExited(with event: NSEvent) { hide() }

        private func show() {
            applyColours()
            hideTimer?.invalidate()
            hideTimer = Timer.scheduledTimer(withTimeInterval: Self.hideDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.hide() }
            }
            fade(to: 1)
        }

        private func hide() {
            hideTimer?.invalidate()
            fade(to: 0)
        }

        private func fade(to alpha: CGFloat) {
            guard alphaValue != alpha else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                context.timingFunction = CAMediaTimingFunction(name: .linear)
                animator().alphaValue = alpha
            }
        }

        /// The accent of the Space the stream plays in, as Phi+'s own pills
        /// use: a kiosk's overlays take the Space it opens into.
        func applyColours() {
            let state = ForkPictureInPictureLiveBadge.liveOwners.values.lazy.compactMap(\.state).first
            let provider: ThemeStateProvider = state.map { state in
                SpaceSessionControllersManager.shared.controller(for: state.windowId)?.overlayThemeSource
                    ?? state.themeContext
            } ?? ThemeManager.shared
            let accent = ThemedColor.themeColor.resolve(theme: provider.currentTheme, appearance: provider.currentAppearance)
            let rgb = accent.usingColorSpace(.sRGB) ?? accent
            let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
            let ink: NSColor = luminance > 0.6 ? NSColor.black.withAlphaComponent(0.85) : .white
            layer?.backgroundColor = accent.cgColor
            layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
            layer?.shadowColor = accent.cgColor
            label.textColor = ink
            dot.layer?.backgroundColor = ink.cgColor
        }

        private func startPulse() {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.3
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            dot.layer?.add(pulse, forKey: "pulse")
        }
    }
}
