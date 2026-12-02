// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import Observation

/// Fork: hold ⌘ and every tab ⌘1–⌘9 can reach shows its number in place of
/// its icon, in the sidebar and the top bar, bookmarks in open folders
/// included (`BrowserState.forkTabNumberLabels`). A hidden top bar slides in
/// while ⌘ is held, through ⌘-number switches, and goes once ⌘ is let go.
/// Either ⌘ key, or only the left or right one (Settings → Spaces).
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
    @ObservationIgnored static let holdDelay: TimeInterval = 0.1

    /// The key window's numbers while they show; nil otherwise.
    private(set) var labels: Labels?

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var showWork: DispatchWorkItem?
    /// ⌘ is being held for the numbers, the reveal, or both.
    @ObservationIgnored private var isHolding = false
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

    /// Which ⌘ key holds the numbers up (Settings → Spaces).
    enum CommandKey: String, CaseIterable {
        case either, left, right
    }

    /// The key codes of the two ⌘ keys.
    private static let leftCommandKey: UInt16 = 55
    private static let rightCommandKey: UInt16 = 54

    /// Whether `event` is the ⌘ the user chose going down. Read from the
    /// key itself: a modifier state macOS re-sends as focus moves carries
    /// no key, and is never a press.
    private static func isChosenCommandPress(_ event: NSEvent) -> Bool {
        switch ForkSettings.tabNumbersCommandKey {
        case .either: return event.keyCode == leftCommandKey || event.keyCode == rightCommandKey
        case .left: return event.keyCode == leftCommandKey
        case .right: return event.keyCode == rightCommandKey
        }
    }

    private static func onlyCommand(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function]) == .command
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            let commandOnly = Self.onlyCommand(event.modifierFlags)
            if isHolding || showWork != nil {
                // ⌘ still down alone: the same hold, whatever re-sent it
                // (the panel taking focus re-sends the modifiers). Only
                // letting go, or another modifier, ends it.
                if !commandOnly { end() }
                return
            }
            if commandOnly, Self.isChosenCommandPress(event) {
                guard ForkSettings.tabNumbersOnCommand || ForkSettings.commandReveals else { return }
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
            // ⌘ and a number switches tab: the numbers and the bar stay up
            // while ⌘ is held, renumbered once the switch has run. Any other
            // key is a shortcut, not a look at the numbers.
            if isHolding || showWork != nil, Self.onlyCommand(event.modifierFlags),
               let key = event.charactersIgnoringModifiers, key.count == 1,
               let digit = Int(key), (1...9).contains(digit) {
                DispatchQueue.main.async { [weak self] in self?.refresh() }
                return
            }
            end()
        default:
            break
        }
    }

    /// Renumbers for the key window while the numbers show.
    private func refresh() {
        guard labels != nil,
              let controller = SpaceSessionControllersManager.shared.activeWindowController else { return }
        let fresh = controller.browserState.forkTabNumberLabels()
        guard fresh != labels else { return }
        labels = fresh
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    private func show() {
        guard Self.onlyCommand(NSEvent.modifierFlags),
              let controller = SpaceSessionControllersManager.shared.activeWindowController,
              controller.window?.isKeyWindow == true else { return }
        isHolding = true
        if ForkSettings.tabNumbersOnCommand {
            labels = controller.browserState.forkTabNumberLabels()
            NotificationCenter.default.post(name: Self.changedNotification, object: nil)
        }
        // Held for as long as ⌘ is, whether the bar floats now or starts to;
        // in Floating Tabs, the tab panel opens instead. A setting of its own.
        guard ForkSettings.commandReveals else { return }
        if ForkTabManager.isLayoutActive {
            ForkTabManager.setCommandReveal(true, in: controller.window)
        } else {
            controller.mainSplitViewController.webContentContainerViewController.forkSetCommandReveal(true)
        }
        revealedFor = controller
    }

    private func end() {
        showWork?.cancel()
        showWork = nil
        isHolding = false
        if let controller = revealedFor {
            revealedFor = nil
            // After this turn, so a pressed number switches tab first.
            DispatchQueue.main.async {
                controller.mainSplitViewController.webContentContainerViewController.forkSetCommandReveal(false)
                ForkTabManager.setCommandReveal(false, in: controller.window)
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
