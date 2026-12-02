// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import Combine

/// Fork: the Floating Tabs panel's mini player (`ForkTabManager`): the
/// sidebar's own player on the panel's surface (`Surface.Kind.panel`), with
/// its expanded, compact and expand-on-hover modes and its swipes, and other
/// media stacked behind it as in the top bar.
///
/// It reads as a little window resting on the panel, whether the panel is
/// see-through or opaque: it stands in from the panel's bottom-right corner,
/// on a denser sheet of the Space's own colour, with a fine rim and a soft
/// shadow cast onto the panel. It grows in and fades out on its own.
@MainActor
final class ForkTabManagerMiniPlayer: NSView {
    /// The sidebar's player width, with room for the stacked card.
    static let width: CGFloat = 236 + SidebarMediaPlayerView.panelStackPeek
    /// Clear room between the card and the panel's right and bottom edges.
    static let margin: CGFloat = 8
    private static let cornerRadius: CGFloat = 9

    private let controller: SidebarMediaController
    private let surface: SidebarMediaController.Surface
    private let host: SidebarMediaHostingView
    private var cancellables = Set<AnyCancellable>()

    /// The card's height now (0 while nothing plays), stack room included.
    private(set) var cardHeight: CGFloat = 0
    /// Room the panel keeps below its columns for the card.
    var reservedHeight: CGFloat { cardHeight > 0 ? cardHeight + Self.margin * 2 : 0 }
    /// The card's height changed: the panel lays it out (and its columns'
    /// room) again.
    var onHeightChange: (() -> Void)?

    override var isFlipped: Bool { true }

    init(state: BrowserState, controller: SidebarMediaController) {
        self.controller = controller
        surface = .init(session: state, kind: .panel)
        host = SidebarMediaHostingView(
            rootView: SidebarMediaPlayerView(controller: controller, surface: surface),
            themeSource: state.themeContext
        )
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        isHidden = true
        alphaValue = 0

        host.subtreeThemeSource = state.themeContext
        host.mediaController = controller
        host.mediaSurface = surface
        host.sizingOptions = []
        addSubview(host)

        // A soft shadow cast onto the panel from the card alone.
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.3
        layer?.shadowRadius = 9
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        bind()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The panel is up: its player takes the media.
    func setActive(_ active: Bool) {
        controller.setActive(active, on: surface)
    }

    // MARK: Size

    /// The player's own height for the state it is in: the sidebar's sizes,
    /// and room above for the stacked card.
    private func bind() {
        controller.$item
            .combineLatest(controller.$isExpanded, controller.$isRevalidating)
            .combineLatest(controller.$isSourceVisible.combineLatest(controller.$isDismissed))
            .combineLatest(controller.$isEnabled, controller.$isVolumeExpanded, controller.$activeSurface)
            .map { [surface] state, enabled, volumeExpanded, activeSurface in
                let (presentation, visibility) = state
                let (item, expanded, revalidating) = presentation
                let (sourceVisible, dismissed) = visibility
                guard enabled, item != nil, !revalidating, !sourceVisible, !dismissed,
                      activeSurface == surface else { return CGFloat(0) }
                // The sidebar's player heights, and room above for the stack.
                return (expanded ? 124 : 38) + (volumeExpanded ? 34 : 0) + SidebarMediaPlayerView.panelStackRaise
            }
            .debounce(for: .zero, scheduler: DispatchQueue.main)
            .removeDuplicates()
            .sink { [weak self] height in self?.setCardHeight(height) }
            .store(in: &cancellables)
    }

    private func setCardHeight(_ height: CGFloat) {
        let old = cardHeight
        guard height != old else { return }
        if old == 0 {
            // Appears: sized at once, then grows in.
            cardHeight = height
            onHeightChange?()
            appear()
        } else if height == 0 {
            disappear { [weak self] in
                guard let self, self.cardHeight != 0 else { return }
                self.cardHeight = 0
                self.onHeightChange?()
            }
        } else {
            // Expanding or collapsing: the player's own height animation.
            host.animateHeight(to: height) { [weak self] current in
                guard let self else { return }
                self.cardHeight = current
                self.onHeightChange?()
            }
        }
    }

    override func layout() {
        super.layout()
        let peek = SidebarMediaPlayerView.panelStackPeek
        let raise = SidebarMediaPlayerView.panelStackRaise
        host.frame = bounds
        let card = NSRect(x: 0, y: raise, width: bounds.width - peek, height: max(0, bounds.height - raise))
        layer?.shadowPath = CGPath(roundedRect: card, cornerWidth: Self.cornerRadius,
                                   cornerHeight: Self.cornerRadius, transform: nil)
    }

    // MARK: Appear and disappear

    private var isDisappearing = false

    /// Rises a few points and settles from 92% while fading in.
    private func appear() {
        isDisappearing = false
        isHidden = false
        layer?.removeAllAnimations()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer else {
            alphaValue = 1
            return
        }
        alphaValue = 0
        layoutSubtreeIfNeeded()
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = scaled(0.92, lift: 10)
        spring.toValue = CATransform3DIdentity
        spring.mass = 1
        spring.stiffness = 300
        spring.damping = 24
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "appear")
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    /// Sinks a little and fades out.
    private func disappear(completion: @escaping () -> Void) {
        guard !isHidden, !isDisappearing else {
            completion()
            return
        }
        isDisappearing = true
        let finish = { [weak self] in
            guard let self, self.isDisappearing else { return }
            self.isDisappearing = false
            self.isHidden = true
            self.layer?.removeAllAnimations()
            completion()
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer else {
            alphaValue = 0
            finish()
            return
        }
        let shrink = CABasicAnimation(keyPath: "transform")
        shrink.fromValue = CATransform3DIdentity
        shrink.toValue = scaled(0.94, lift: 6)
        shrink.duration = 0.18
        shrink.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.8, 0.6)
        shrink.fillMode = .forwards
        shrink.isRemovedOnCompletion = false
        layer.add(shrink, forKey: "disappear")
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        }, completionHandler: finish)
    }

    /// A scale about the card's centre, moved `lift` points towards the
    /// panel's bottom edge.
    private func scaled(_ scale: CGFloat, lift: CGFloat) -> CATransform3D {
        let mid = NSPoint(x: bounds.midX, y: bounds.midY)
        var transform = CATransform3DMakeTranslation(mid.x, mid.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -mid.x, -mid.y, 0)
        // Layer space runs upwards: a negative y sits lower on screen.
        return CATransform3DConcat(transform, CATransform3DMakeTranslation(0, -lift, 0))
    }
}
