// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import SwiftUI

/// Fork: closes the extensions menu a moment after the pointer leaves it and
/// the button that opened it, as the hover-revealed sidebar and Floating Tabs
/// panes go. A popover is otherwise transient: it waits for a click elsewhere,
/// and the hover sidebar pins itself open while a popover from it is up, so
/// leaving the menu with the pointer kept both on screen.
///
/// A press, an open menu (the website settings menu) or a sheet holds it.
@MainActor
final class ForkExtensionMenuPointerLeaveWatcher: ObservableObject {
    /// The button that opened the menu.
    weak var anchorView: NSView?
    /// A view inside the menu, whose window is the popover's.
    weak var contentView: NSView?

    private var timer: Timer?
    private var shownAt: Date?
    private var pointerOutsideSince: Date?
    private var onLeave: (() -> Void)?

    /// Room around the menu and its button, so the gap between them and a
    /// slight overshoot don't count as leaving.
    private static let slack: CGFloat = 14

    func presentationChanged(_ isPresented: Bool, onLeave: @escaping () -> Void) {
        stop()
        guard isPresented else { return }
        self.onLeave = onLeave
        shownAt = Date()
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        // Common modes, so it also runs while a menu is tracking (and holds).
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        shownAt = nil
        pointerOutsideSince = nil
        onLeave = nil
    }

    private func check() {
        guard let anchor = anchorView, let window = anchor.window else { return stop() }
        let pointer = NSEvent.mouseLocation
        var zone = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let menuWindow = contentView?.window
        if let menuWindow, menuWindow.isVisible {
            zone = zone.union(menuWindow.frame)
        }
        let inside = zone.insetBy(dx: -Self.slack, dy: -Self.slack).contains(pointer)
            || (menuWindow.map { NSWindow.pointerIsOverChildWindow(of: $0) } ?? false)
        let busy = NSEvent.pressedMouseButtons != 0
            || RunLoop.current.currentMode == .eventTracking
            || window.attachedSheet != nil
            || menuWindow?.attachedSheet != nil
        if inside || busy {
            pointerOutsideSince = nil
            return
        }
        let since = pointerOutsideSince ?? Date()
        pointerOutsideSince = since
        let shownFor = Date().timeIntervalSince(shownAt ?? .distantPast)
        if Date().timeIntervalSince(since) >= FloatingSidebarHostViewController.floatingSidebarHideDelay,
           shownFor >= FloatingSidebarHostViewController.floatingSidebarMinimumVisibleDuration {
            let onLeave = self.onLeave
            stop()
            onLeave?()
        }
    }
}

extension View {
    /// Fork: on the extensions menu's content, lets `watcher` find the
    /// popover's window.
    func forkExtensionMenuContent(_ watcher: ForkExtensionMenuPointerLeaveWatcher) -> some View {
        background(
            AddressBarAnchorView { view in
                watcher.contentView = view
            }
            .allowsHitTesting(false)
        )
    }

    /// Fork: on the extensions button, closes the menu once the pointer has
    /// left it and the button (see `ForkExtensionMenuPointerLeaveWatcher`).
    func forkClosesExtensionMenuOnPointerLeave(
        _ watcher: ForkExtensionMenuPointerLeaveWatcher,
        isPresented: Binding<Bool>
    ) -> some View {
        onChange(of: isPresented.wrappedValue) { _, shown in
            watcher.presentationChanged(shown) { isPresented.wrappedValue = false }
        }
        .onDisappear { watcher.stop() }
    }
}
