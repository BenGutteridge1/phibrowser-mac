// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit

/// Fork: picture-in-picture's buttons, pressed while you are working in
/// another app. Back to tab brings Phi+ forward on the video's tab. Closing
/// the window (its minimise) leaves the video playing in its tab and gives
/// the front back to the app you were in.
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

    /// Back to tab is bringing Phi+ forward: it stays there.
    static func noteBackToTab() {
        lastBackToTab = ProcessInfo.processInfo.systemUptime
        frontOnlyThroughPictureInPicture = false
    }

    /// After a click in `window`, looks twice (closing can animate) for the
    /// window having gone without a back to tab.
    private static func watchForClose(_ window: NSWindow) {
        guard frontOnlyThroughPictureInPicture else { return }
        let click = ProcessInfo.processInfo.systemUptime
        weak var watched = window
        for delay in [0.35, 0.9] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated {
                    guard frontOnlyThroughPictureInPicture, NSApp.isActive,
                          (lastBackToTab ?? 0) < click,
                          watched.map({ !$0.isVisible }) ?? true else { return }
                    returnToPreviousApp(reason: "picture-in-picture closed")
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
