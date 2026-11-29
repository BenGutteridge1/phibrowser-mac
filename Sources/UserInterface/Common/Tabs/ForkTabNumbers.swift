// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import Observation

/// Fork: hold ⌘ and every tab ⌘1–⌘9 can reach shows its number in place of
/// its icon, in the sidebar and the top bar, bookmarks in open folders
/// included (`BrowserState.forkTabNumberLabels`). A hidden top bar slides in
/// while ⌘ is held and goes once a number is pressed or ⌘ let go.
///
/// ⌘ has to be held alone for a moment, so a shortcut typed at speed never
/// flashes the numbers. Observable: sidebar rows render inside observation
/// tracking and follow it on their own; other views listen for
/// `changedNotification`.
@MainActor
@Observable
final class ForkTabNumbers {
    struct Labels: Equatable {
        var tabs: [Int: Int] = [:]
        var bookmarks: [String: Int] = [:]
    }

    static let shared = ForkTabNumbers()
    @ObservationIgnored static let changedNotification = Notification.Name("ForkTabNumbersChanged")
    /// How long ⌘ is held alone before the numbers show.
    @ObservationIgnored static let holdDelay: TimeInterval = 0.25

    /// The key window's numbers while they show; nil otherwise.
    private(set) var labels: Labels?

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var showWork: DispatchWorkItem?
    /// The window whose top bar slid in for the numbers.
    @ObservationIgnored private weak var revealedFor: SpaceSessionController?

    private init() {}

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.end() }
        })
    }

    func number(forTab guid: Int?) -> Int? {
        guard let labels, let guid else { return nil }
        return labels.tabs[guid]
    }

    func number(forBookmark guid: String?) -> Int? {
        guard let labels, let guid else { return nil }
        return labels.bookmarks[guid]
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .subtracting([.capsLock, .numericPad, .function])
            if flags == .command {
                guard labels == nil, showWork == nil, ForkSettings.tabNumbersOnCommand else { return }
                let work = DispatchWorkItem { [weak self] in
                    self?.showWork = nil
                    self?.show()
                }
                showWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDelay, execute: work)
            } else {
                end()
            }
        case .keyDown:
            // ⌘ plus a key: a shortcut, not a look at the numbers. A number
            // switches tab, and the bar that slid in goes once it has.
            end()
        default:
            break
        }
    }

    private func show() {
        guard NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let controller = SpaceSessionControllersManager.shared.activeWindowController,
              controller.window?.isKeyWindow == true else { return }
        labels = controller.browserState.forkTabNumberLabels()
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
        if controller.mainSplitViewController.webContentContainerViewController.forkSetCommandReveal(true) {
            revealedFor = controller
        }
    }

    private func end() {
        showWork?.cancel()
        showWork = nil
        if let controller = revealedFor {
            revealedFor = nil
            // After this turn, so a pressed number switches tab first.
            DispatchQueue.main.async {
                controller.mainSplitViewController.webContentContainerViewController.forkSetCommandReveal(false)
            }
        }
        guard labels != nil else { return }
        labels = nil
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }
}

/// Fork: a tab's ⌘-number, drawn over its favicon while `ForkTabNumbers`
/// shows; the favicon fades out meanwhile.
final class ForkTabNumberLabel: NSTextField {
    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        alignment = .center
        font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        textColor = .labelColor
        isHidden = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows `number` centred on `rect` (in the superview), or hides.
    /// Returns whether it shows; the caller hides the favicon meanwhile.
    @discardableResult
    func show(_ number: Int?, centeredOn rect: NSRect) -> Bool {
        guard let number else {
            isHidden = true
            return false
        }
        stringValue = "\(number)"
        let size = NSSize(width: max(rect.width, 16), height: 16)
        frame = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                       width: size.width, height: size.height)
        isHidden = false
        return true
    }
}
