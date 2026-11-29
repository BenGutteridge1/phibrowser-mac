// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit

/// Fork: picture-in-picture's back-to-tab button, pressed while you are
/// working in another app, puts the video back in its tab without bringing
/// Phi+ forward.
///
/// A click on a picture-in-picture window makes it key and activates Phi+
/// (`PictureInPictureActivationHandOff`), and back-to-tab then has Chromium
/// ask for the tab's window (`SpaceManager.presentHostedWindow`). When Phi+
/// is in front only through that click, the window's Space and tab still
/// follow the video, but the window stays where it is and the app you were
/// in gets the front back.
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
                if event.window.map(isPictureInPicture) == true {
                    lastPictureInPictureClick = ProcessInfo.processInfo.systemUptime
                } else if event.type != .leftMouseUp {
                    frontOnlyThroughPictureInPicture = false
                }
            }
            return event
        }
    }

    /// Whether a request to show a browser window is back-to-tab pressed
    /// from another app: the window should follow without coming forward.
    static var isQuietReturn: Bool {
        guard frontOnlyThroughPictureInPicture, NSApp.isActive,
              let click = lastPictureInPictureClick,
              ProcessInfo.processInfo.systemUptime - click < clickWindow,
              let app = previousApp, !app.isTerminated else { return false }
        return true
    }

    /// Gives the front back to the app the user was in.
    static func returnToPreviousApp() {
        frontOnlyThroughPictureInPicture = false
        lastPictureInPictureClick = nil
        guard let app = previousApp, !app.isTerminated else { return }
        AppLogInfo("[PiPReturn] back to tab from another app; returning to \(app.bundleIdentifier ?? "app")")
        NSApp.yieldActivation(to: app)
        app.activate()
    }

    private static func isPictureInPicture(_ window: NSWindow) -> Bool {
        ChromiumLauncher.sharedInstance().bridge?.isPictureInPictureWindow?(
            PictureInPictureOnlyDesktop.attachedTo(window)) == true
    }
}
