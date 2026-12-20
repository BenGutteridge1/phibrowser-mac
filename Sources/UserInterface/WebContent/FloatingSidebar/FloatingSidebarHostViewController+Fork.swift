// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit

extension FloatingSidebarHostViewController {
    /// Fork: asked as the sidebar is about to hide, with the pointer gone
    /// from it. Whether something opened from the hover-revealed sidebar is
    /// up beside it, so the sidebar stays while the pointer is over that
    /// instead: a pinned tab's live card, or a window of this browser
    /// window's own that has the keyboard, such as the address bar's
    /// suggestions (Chromium attaches those as child windows). The history
    /// panel is the exception: it belongs to the page. An extension's popup
    /// holds the sidebar only while the pointer is on it: left behind, it
    /// closes and the sidebar goes with it.
    func forkKeepsFloatingSidebarOpenAtHide() -> Bool {
        guard let window = view.window else { return false }
        if ForkPinnedLivePreview.isShowingCard(over: window) { return true }
        if NSWindow.pointerIsOverChildWindow(of: window) { return true }
        if NSWindow.dismissAttachedWebPopup(of: window) { return false }
        return NSWindow.keyWindowIsAttached(to: window)
    }
}

extension NSWindow {
    /// Whether a window attached below `window` has the keyboard, such as an
    /// extension's popup or the address bar's suggestions: Chromium attaches
    /// those as child windows, and an extension popup stays up until the
    /// browser window is activated. The history panel is the exception: it
    /// belongs to the page.
    static func keyWindowIsAttached(to window: NSWindow) -> Bool {
        guard let key = NSApp.keyWindow, key !== window,
              !ForkHistoryPanelController.isHistoryPanel(key) else { return false }
        var ancestor = key.parent
        while let current = ancestor {
            if current === window { return true }
            ancestor = current.parent
        }
        return false
    }

    /// The window attached below `window` that has the keyboard when it
    /// shows a page, as an extension's popup does (Chromium's page view,
    /// RenderWidgetHostViewCocoa, is in it).
    static func attachedKeyWebPopup(of window: NSWindow) -> NSWindow? {
        guard keyWindowIsAttached(to: window), let key = NSApp.keyWindow,
              let content = key.contentView, content.forkContainsWebPage else { return nil }
        return key
    }

    /// Closes an extension's popup attached to `window` by giving the
    /// keyboard back to `window`: Chromium closes the popup once its
    /// browser window is activated. Returns whether there was one.
    @discardableResult
    static func dismissAttachedWebPopup(of window: NSWindow) -> Bool {
        guard attachedKeyWebPopup(of: window) != nil, window.isVisible else { return false }
        window.makeKey()
        return true
    }

    /// Whether the pointer is over a window attached to `window` that takes
    /// pointer events, such as an extension's popup or a pinned tab's card:
    /// hovered, it need not be the key window. Tooltips that pass events
    /// through and the history panel do not count.
    static func pointerIsOverChildWindow(of window: NSWindow) -> Bool {
        let pointer = NSEvent.mouseLocation
        var pending = window.childWindows ?? []
        while let child = pending.popLast() {
            if child.isVisible, !child.ignoresMouseEvents, !ForkHistoryPanelController.isHistoryPanel(child),
               child.frame.contains(pointer) {
                return true
            }
            pending.append(contentsOf: child.childWindows ?? [])
        }
        return false
    }
}

private extension NSView {
    /// Whether a Chromium page view is in this view's subtree.
    var forkContainsWebPage: Bool {
        var pending: [NSView] = [self]
        while let view = pending.popLast() {
            if NSStringFromClass(type(of: view)).contains("RenderWidgetHostView") { return true }
            pending.append(contentsOf: view.subviews)
        }
        return false
    }
}
