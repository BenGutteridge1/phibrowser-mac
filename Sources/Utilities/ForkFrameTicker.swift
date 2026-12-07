// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import QuartzCore

/// Calls `step` once per display refresh until invalidated: the stand-in for
/// a repeating `Timer` that steps an animation by hand.
///
/// A timer drifts against the display. At 1/120 s on a 60 Hz panel it steps
/// twice in some frames and once in others, and at 1/60 s it beats against a
/// 120 Hz one, so the motion it drives judders and does work no frame shows.
/// A display link fires once per refresh of the screen the view is on (the
/// main screen without a view), in `.common` modes like the timers it
/// replaces, so it keeps going through tracking loops and menus.
///
/// `timestamp` is when the frame being prepared reaches the screen. Stepping
/// progress from it rather than from the callback's own time spaces the
/// frames evenly however late in the refresh the callback runs.
///
/// Main thread only, like the timers it replaces; it is not `@MainActor` so
/// the nonisolated classes that drive animations can hold one.
final class ForkFrameTicker: NSObject {
    private var link: CADisplayLink?
    private var fallbackTimer: Timer?
    private let step: (ForkFrameTicker) -> Void

    /// Presentation time of the frame being prepared, on the
    /// `CACurrentMediaTime()` clock.
    private(set) var timestamp: CFTimeInterval = CACurrentMediaTime()

    var isValid: Bool { link != nil || fallbackTimer != nil }

    /// Starts ticking at the next refresh of `view`'s screen.
    @discardableResult
    static func start(for view: NSView?, _ step: @escaping (ForkFrameTicker) -> Void) -> ForkFrameTicker {
        let ticker = ForkFrameTicker(step: step)
        ticker.begin(view: view)
        return ticker
    }

    private init(step: @escaping (ForkFrameTicker) -> Void) {
        self.step = step
        super.init()
    }

    private func begin(view: NSView?) {
        let link: CADisplayLink? = MainActor.assumeIsolated {
            if let view, view.window != nil {
                return view.displayLink(target: self, selector: #selector(fire(_:)))
            }
            return NSScreen.main?.displayLink(target: self, selector: #selector(fire(_:)))
        }
        if let link {
            link.add(to: .main, forMode: .common)
            self.link = link
            return
        }
        // No screen to follow (all displays asleep): tick at 60 Hz.
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.timestamp = CACurrentMediaTime()
            self.step(self)
        }
        RunLoop.main.add(timer, forMode: .common)
        fallbackTimer = timer
    }

    @objc private func fire(_ link: CADisplayLink) {
        timestamp = link.targetTimestamp
        step(self)
    }

    func invalidate() {
        link?.invalidate()
        link = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
    }
}
