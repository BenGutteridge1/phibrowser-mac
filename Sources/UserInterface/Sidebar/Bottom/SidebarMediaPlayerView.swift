// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import Combine
import PostHog
import SwiftUI

@MainActor
private enum SidebarMediaAnalytics {
    static func capture(_ action: String) {
        PostHogSDK.shared.capture("mini_player_action", properties: ["action": action])
    }
}

/// Owns horizontal wheel gestures before they reach sidebar Space navigation.
/// A claimed gesture remains local to this window if the pointer leaves the card.
final class SidebarMediaHostingView: ThemedHostingView {
    weak var mediaController: SidebarMediaController? {
        didSet { bindSwipeCancellation() }
    }
    var mediaSurface: SidebarMediaController.Surface = .docked {
        didSet { if oldValue != mediaSurface { cancelMediaSwipe() } }
    }
    private var heightAnimationTimer: ForkFrameTicker?
    private let swipeTracker = SpaceSwipeTracker()
    private var swipeItem: SidebarMediaController.Item?
    private var swipeMonitor: Any?
    private var swipeWindowCloseObserver: NSObjectProtocol?
    private(set) var isMediaSwipeCancelled = false
    private var swipeSubscriptions = Set<AnyCancellable>()

    override var mouseDownCanMoveWindow: Bool { false }

    /// The top bar's player sits in titlebar space, whose safe-area inset
    /// would push it below the bar.
    var ignoresSafeAreaInsets = false

    override var safeAreaInsets: NSEdgeInsets {
        ignoresSafeAreaInsets ? NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) : super.safeAreaInsets
    }

    /// Update the actual host bounds so SwiftUI lays out every animation frame.
    /// Layer-only resizing can leave the hosted content at its final size.
    func animateHeight(to height: CGFloat, update: @escaping (CGFloat) -> Void) {
        cancelHeightAnimation()
        let initialHeight = frame.height
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              abs(initialHeight - height) > 0.5 else {
            update(height)
            return
        }
        let start = CACurrentMediaTime()
        heightAnimationTimer = ForkFrameTicker.start(for: self) { [weak self] ticker in
            MainActor.assumeIsolated {
                guard let self else { ticker.invalidate(); return }
                let progress = min(1, max(0, (ticker.timestamp - start) / 0.2))
                let eased = progress * progress * (3 - 2 * progress)
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.allowsImplicitAnimation = false
                    update(initialHeight + (height - initialHeight) * eased)
                }
                if progress >= 1 { self.cancelHeightAnimation() }
            }
        }
    }

    func cancelHeightAnimation() {
        heightAnimationTimer?.invalidate()
        heightAnimationTimer = nil
    }

    private func bindSwipeCancellation() {
        cancelMediaSwipe()
        swipeSubscriptions.removeAll()
        guard let controller = mediaController else { return }
        controller.$item.dropFirst().receive(on: DispatchQueue.main).sink { [weak self, weak controller] _ in
            guard let self, let controller, let item = self.swipeItem else { return }
            if !controller.matchesCurrentSource(item) { self.cancelMediaSwipe() }
        }.store(in: &swipeSubscriptions)
        controller.$presentationMode.dropFirst().sink { [weak self] _ in self?.cancelMediaSwipe() }
            .store(in: &swipeSubscriptions)
        controller.$activeSurface.dropFirst().sink { [weak self] _ in self?.cancelMediaSwipe() }
            .store(in: &swipeSubscriptions)
        controller.$isSourceVisible.dropFirst().filter { $0 }.sink { [weak self] _ in self?.cancelMediaSwipe() }
            .store(in: &swipeSubscriptions)
        controller.$isDismissed.dropFirst().filter { $0 }.sink { [weak self] _ in self?.cancelMediaSwipe() }
            .store(in: &swipeSubscriptions)
    }

    func cancelMediaSwipe() {
        swipeItem = nil
        if swipeTracker.consumesHorizontalGesture {
            // Keep this physical gesture claimed through release. Resetting
            // its axis would let changed events adopt the replacement card.
            isMediaSwipeCancelled = true
        } else {
            releaseSwipe()
            swipeTracker.reset()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if handleMediaSwipe(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                            phase: event.phase, momentum: event.momentumPhase,
                            timestamp: event.timestamp,
                            isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice) { return }
        super.scrollWheel(with: event)
    }

    /// The phase boundary also lets native tests exercise cancellation without
    /// constructing synthetic OS input or adopting a newly published source.
    @discardableResult
    func handleMediaSwipe(deltaX: CGFloat, deltaY: CGFloat, phase: NSEvent.Phase,
                          momentum: NSEvent.Phase, timestamp: TimeInterval,
                          isDirectionInvertedFromDevice: Bool = true) -> Bool {
        if phase.contains(.began) || phase.contains(.mayBegin) {
            releaseSwipe()
            swipeTracker.reset()
            isMediaSwipeCancelled = false
        }
        // Device wheel deltas point opposite a card's physical displacement;
        // natural scrolling has already reversed them. Keep finger direction
        // consistent with mouse dragging without changing the Space tracker.
        let displacementSign: CGFloat = isDirectionInvertedFromDevice ? 1 : -1
        let outcome = swipeTracker.handle(deltaX: deltaX * displacementSign, deltaY: deltaY * displacementSign,
                                          phase: phase, momentum: momentum, timestamp: timestamp)
        let consumed = handleMediaSwipe(outcome)
        if consumed, swipeTracker.consumesHorizontalGesture { retainSwipeOwnership() }
        if phase.contains(.ended) || phase.contains(.cancelled) || momentum.contains(.ended) {
            releaseSwipe()
            isMediaSwipeCancelled = false
        }
        // The first directional delta, rather than a zero-delta begin,
        // decides whether the sidebar receives vertical scrolling.
        return consumed || ((phase.contains(.began) || phase.contains(.mayBegin)) && deltaX == 0 && deltaY == 0)
    }

    @discardableResult
    private func handleMediaSwipe(_ outcome: SpaceSwipeTracker.Outcome) -> Bool {
        switch outcome {
        case .passthrough: return false
        case .consumed: return true
        case .update(_, _, let began):
            if began && !isMediaSwipeCancelled { swipeItem = mediaController?.item }
            return true
        case .end(let distance, let velocity, let cancelled):
            if !cancelled, !isMediaSwipeCancelled, distance != 0,
               SpaceSwipeTracker.shouldComplete(distance: distance, velocity: velocity, width: min(bounds.width, 114)),
               let item = swipeItem {
                SidebarMediaAnalytics.capture("switch_source")
                mediaController?.cycleSource(for: item, direction: distance < 0 ? .next : .previous,
                                             from: mediaSurface)
            }
            swipeItem = nil
            return true
        }
    }

    private func retainSwipeOwnership() {
        guard swipeMonitor == nil, let ownerWindow = window else { return }
        swipeWindowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: ownerWindow, queue: .main
        ) { [weak self] _ in self?.releaseSwipe() }
        swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self, weak ownerWindow] event in
            guard let self else { return event }
            guard let ownerWindow else { self.releaseSwipe(); return event }
            guard event.window === ownerWindow else { return event }
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                self.releaseSwipe()
                self.swipeTracker.reset()
                self.isMediaSwipeCancelled = false
                return event
            }
            _ = self.handleMediaSwipe(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                                      phase: event.phase, momentum: event.momentumPhase,
                                      timestamp: event.timestamp,
                                      isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice)
            return nil
        }
    }

    private func releaseSwipe() {
        if let swipeMonitor { NSEvent.removeMonitor(swipeMonitor) }
        swipeMonitor = nil
        if let swipeWindowCloseObserver { NotificationCenter.default.removeObserver(swipeWindowCloseObserver) }
        swipeWindowCloseObserver = nil
        swipeItem = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            cancelMediaSwipe()
            cancelHeightAnimation()
        }
    }

    isolated deinit {
        heightAnimationTimer?.invalidate()
        if let swipeMonitor { NSEvent.removeMonitor(swipeMonitor) }
        if let swipeWindowCloseObserver { NotificationCenter.default.removeObserver(swipeWindowCloseObserver) }
    }
}

/// Read the shared direction while animating, including for an outgoing card
/// whose previous view value was created for the opposite cycle direction.
struct SidebarMediaCardTransition: AnimatableModifier {
    @ObservedObject var controller: SidebarMediaController
    let isInsertion: Bool
    var progress: CGFloat
    let width: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var horizontalOffset: CGFloat {
        let direction: CGFloat = controller.cycleDirection == .next ? 1 : -1
        return direction * (isInsertion ? 1 : -1) * width * progress
    }

    func body(content: Content) -> some View {
        content.offset(x: horizontalOffset).opacity(1 - Double(progress))
    }
}

/// Shared feedback for transport, source, PiP and dismissal buttons.
private struct SidebarMediaButtonStyle: ButtonStyle {
    var isSelected = false
    @Environment(\.phiTheme) private var theme
    @Environment(\.phiAppearance) private var appearance
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(RoundedRectangle(cornerRadius: 5))
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(ThemedColor.textPrimary.swiftUIColor(theme: theme, appearance: appearance)
                        .opacity(isEnabled ? (configuration.isPressed || isSelected ? 0.18 : (isHovering ? 0.1 : 0)) : 0))
            }
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(isEnabled && configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovering)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
            .onHover { isHovering = $0 }
    }
}

/// Uses the selected presentation mode. The hosting view is
/// constrained to the sidebar's live width by SidebarViewController.
struct SidebarMediaPlayerView: View {
    private struct ScrubTarget: Equatable {
        let tabId: Int
        let wrapperId: ObjectIdentifier
        let documentEpoch: Int
        let sourceToken: String
        let token: String

        init(_ item: SidebarMediaController.Item) {
            tabId = item.tabId
            wrapperId = item.wrapperId
            documentEpoch = item.documentEpoch
            sourceToken = item.playback.sourceToken
            token = item.playback.token
        }
    }

    @ObservedObject var controller: SidebarMediaController
    let surface: SidebarMediaController.Surface
    /// Top bar only: previous, next and volume, which a narrow bar drops.
    var showsTrackControls = true
    @Environment(\.phiTheme) private var theme
    @Environment(\.phiAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Clicks on the site icon, which dismiss its tab preview.
    @State private var iconClicks = 0
    @FocusState private var compactFocused: Bool
    @FocusState private var playPauseFocused: Bool
    @State private var keyboardExpanded = false
    @State private var scrubbing = false
    @State private var scrubCancelled = false
    @State private var scrubValue: Double = 0
    @State private var scrubTarget: ScrubTarget?
    @State private var isHovering = false
    @State private var hoverExitWorkItem: DispatchWorkItem?
    @State private var volumeTarget: SidebarMediaController.Item?
    @State private var cardDragItem: SidebarMediaController.Item?

    private var foreground: Color {
        ThemedColor.textPrimary.swiftUIColor(theme: theme, appearance: appearance)
    }

    private var secondary: Color {
        ThemedColor.textSecondary.swiftUIColor(theme: theme, appearance: appearance)
    }

    var body: some View {
        if surface.kind == .topBar {
            topBarBody
        } else {
            sidebarBody
        }
    }

    /// How far the card stacked behind the top bar player, while other media
    /// plays, sits to the right of it and above it: the player behind, pulled
    /// north-east. The player keeps that room beside and above its card.
    static let topBarStackPeek: CGFloat = 5
    static let topBarStackRaise: CGFloat = 3
    /// The Floating Tabs panel's card: the theme's own surface, solid, lifted
    /// a step towards white in dark themes and to near white in light ones.
    /// The Floating Tabs panes' own colours when they are opaque: the
    /// Space's colour run, or the theme's overlay colour, solid.
    private var panelCardFill: AnyShapeStyle {
        if let colors = theme.navigationColors(for: appearance), colors.count > 1 {
            return AnyShapeStyle(LinearGradient(colors: colors.map { Color(nsColor: $0.withAlphaComponent(1)) },
                                                startPoint: .top, endPoint: .bottom))
        }
        let base = theme.navigationColors(for: appearance)?.first
            ?? ThemedColor.windowOverlayBackground.resolve(theme: theme, appearance: appearance)
        return AnyShapeStyle(Color(nsColor: base.withAlphaComponent(1)))
    }

    /// The Floating Tabs panel's stack: the top bar's, a touch deeper for
    /// the taller card.
    static let panelStackPeek: CGFloat = 6
    static let panelStackRaise: CGFloat = 4

    /// Fork: the card stacked behind the player while other media plays:
    /// another player card, at full strength rather than faded, so it looks
    /// like the same kind of card sitting behind. It takes the front card's
    /// own surface and border, a shade dimmer, with the front card's soft
    /// shadow falling on it. Only what shows past the front card is drawn,
    /// so a translucent front card never doubles up over it.
    /// `front` is where the front card sits in this card's frame, and
    /// `frontOutset` how much wider it is on each side.
    private func stackedBackCard(cornerRadius: CGFloat, front: CGSize,
                                 frontOutset: CGFloat = 0) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        let isDark = appearance.isDark
        let fill = surface.kind == .panel ? panelCardFill : AnyShapeStyle(.regularMaterial)
        return ZStack {
            shape.fill(fill)
            shape.fill(Color.black.opacity(isDark ? 0.08 : 0.04))
            shape.fill(Color.black)
                .padding(.horizontal, -frontOutset)
                .offset(front)
                .shadow(color: .black.opacity(isDark ? 0.35 : 0.15), radius: 2)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(ThemedColor.border.swiftUIColor(theme: theme, appearance: appearance)))
        .mask {
            Rectangle()
                .overlay(shape
                    .padding(.horizontal, -frontOutset)
                    .offset(front)
                    .blendMode(.destinationOut))
                .compositingGroup()
        }
    }

    /// The Comfortable top bar's player: the compact transport row alone, at
    /// the bar's size. It never expands. Other media playing stacks a card
    /// behind it that peeks out at its trailing edge (the sidebar's peeks
    /// above, which the bar has no room for), and switching between them,
    /// by a two-finger swipe or a drag across the card as in the sidebar,
    /// slides the cards sideways on the sidebar card's own transition.
    @ViewBuilder
    private var topBarBody: some View {
        if let item = controller.item, controller.isEnabled,
           !controller.isRevalidating,
           !controller.isSourceVisible, !controller.isDismissed {
            GeometryReader { geometry in
                ZStack {
                    transportRow(item)
                        .id(item.tabId)
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .modifier(
                                active: SidebarMediaCardTransition(controller: controller, isInsertion: true,
                                                                   progress: 1, width: geometry.size.width),
                                identity: SidebarMediaCardTransition(controller: controller, isInsertion: true,
                                                                     progress: 0, width: geometry.size.width)),
                            removal: .modifier(
                                active: SidebarMediaCardTransition(controller: controller, isInsertion: false,
                                                                   progress: 1, width: geometry.size.width),
                                identity: SidebarMediaCardTransition(controller: controller, isInsertion: false,
                                                                     progress: 0, width: geometry.size.width))))
                }
                .clipped()
                .animation(.easeInOut(duration: reduceMotion ? 0.12 : 0.22),
                           value: controller.cycleAnimationGeneration)
            }
                // The sidebar card's own surface: its material and border, at
                // the bar's corner radius. The border sits inside the card's
                // edge, which is also the player's, so none of it is clipped.
                .background(RoundedRectangle(cornerRadius: 8).fill(.regularMaterial))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(ThemedColor.border.swiftUIColor(theme: theme, appearance: appearance)))
                .background {
                    if controller.backgroundSourceCount > 1 {
                        // A player the same size, behind and pulled up and to
                        // the right.
                        stackedBackCard(cornerRadius: 8,
                                        front: CGSize(width: -Self.topBarStackPeek,
                                                      height: Self.topBarStackRaise))
                            .offset(x: Self.topBarStackPeek, y: -Self.topBarStackRaise)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .accessibilityIdentifier("sidebarMedia.stack")
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                           value: controller.backgroundSourceCount > 1)
                .padding(.trailing, Self.topBarStackPeek)
                .padding(.top, Self.topBarStackRaise)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("sidebarMedia.card")
                .allowsHitTesting(controller.activeSurface == surface)
                .accessibilityHidden(controller.activeSurface != surface)
                // Compact with title swaps its title for the controls on hover.
                .onHover { isHovering = $0 }
                .onChange(of: controller.activeSurface) { _, activeSurface in
                    if activeSurface != surface { resetInteraction() }
                }
                .onDisappear { resetInteraction() }
        }
    }

    private var sidebarBody: some View {
        Group {
            // Resident cards keep drawing while the active sidebar changes.
            if let item = controller.item, controller.isEnabled,
               !controller.isRevalidating,
               !controller.isSourceVisible, !controller.isDismissed {
                GeometryReader { geometry in
                    ZStack {
                      VStack(spacing: 0) {
                       GeometryReader { contentGeometry in
                        let detailsHeight = max(0, contentGeometry.size.height - 32)
                        let revealProgress = min(max((detailsHeight - 54) / 32, 0), 1)
                        ZStack(alignment: .bottom) {
                            // Reveal details near the end of expansion, reversing on collapse.
                            // Clip before filling the host so content cannot cover transport.
                            expandedDetails(item)
                                .frame(height: detailsHeight, alignment: .top)
                                .clipped()
                                .opacity(revealProgress)
                                .frame(maxHeight: .infinity, alignment: .top)
                                .allowsHitTesting(controller.isExpanded && revealProgress >= 0.95)
                                .accessibilityHidden(!controller.isExpanded || revealProgress < 0.95)
                            transportRow(item)
                        }
                       }
                       volumeRow(item)
                           .frame(height: controller.isVolumeExpanded ? 34 : 0)
                           .clipped()
                           .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                                      value: controller.isVolumeExpanded)
                           // Hide immediately while the row height finishes collapsing.
                           .opacity(controller.isVolumeExpanded ? 1 : 0)
                           .animation(nil, value: controller.isVolumeExpanded)
                           .allowsHitTesting(controller.isVolumeExpanded)
                           .accessibilityHidden(!controller.isVolumeExpanded)
                      }
                      .id(item.tabId)
                      .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .modifier(
                            active: SidebarMediaCardTransition(controller: controller, isInsertion: true,
                                                               progress: 1, width: geometry.size.width),
                            identity: SidebarMediaCardTransition(controller: controller, isInsertion: true,
                                                                 progress: 0, width: geometry.size.width)),
                        removal: .modifier(
                            active: SidebarMediaCardTransition(controller: controller, isInsertion: false,
                                                               progress: 1, width: geometry.size.width),
                            identity: SidebarMediaCardTransition(controller: controller, isInsertion: false,
                                                                 progress: 0, width: geometry.size.width))))
                    }
                    .clipped()
                    .animation(.easeInOut(duration: reduceMotion ? 0.12 : 0.22),
                               value: controller.cycleAnimationGeneration)
                }
                .frame(maxWidth: .infinity)
                .frame(maxHeight: .infinity)
                .background {
                    if controller.backgroundSourceCount > 1, surface.kind != .panel {
                        // A card a little narrower, peeking out above.
                        stackedBackCard(cornerRadius: 9, front: CGSize(width: 0, height: 4),
                                        frontOutset: 4)
                            .padding(.horizontal, 4).offset(y: -4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("sidebarMedia.stack")
                    }
                    if surface.kind == .panel {
                        // Fork: a solid card a step lifted from the panel, so
                        // it reads as its own little window over the panel,
                        // see-through or not.
                        RoundedRectangle(cornerRadius: 9).fill(panelCardFill)
                    } else {
                        RoundedRectangle(cornerRadius: 9).fill(.regularMaterial)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 9)
                    .stroke(ThemedColor.border.swiftUIColor(theme: theme,
                                                            appearance: appearance)))
                // Fork: the Floating Tabs panel stacks other media the top
                // bar's way, a card pulled up and to the right, expanded or not.
                .background {
                    if surface.kind == .panel, controller.backgroundSourceCount > 1 {
                        stackedBackCard(cornerRadius: 9,
                                        front: CGSize(width: -Self.panelStackPeek,
                                                      height: Self.panelStackRaise))
                            .offset(x: Self.panelStackPeek, y: -Self.panelStackRaise)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .accessibilityIdentifier("sidebarMedia.stack")
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                           value: controller.backgroundSourceCount > 1)
                .padding(.trailing, surface.kind == .panel ? Self.panelStackPeek : 0)
                .padding(.top, surface.kind == .panel ? Self.panelStackRaise : 0)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("sidebarMedia.card")
                .allowsHitTesting(controller.activeSurface == surface)
                .accessibilityHidden(controller.activeSurface != surface)
                .onHover { hovering in
                    isHovering = hovering
                    hoverExitWorkItem?.cancel()
                    hoverExitWorkItem = nil
                    controller.setHovering(hovering, on: surface)
                    if !hovering && !keyboardExpanded && scrubTarget == nil {
                        scheduleHoverCollapse()
                    }
                }
                .onExitCommand { collapse() }
                .onChange(of: controller.isVolumeExpanded) { _, expanded in
                    hoverExitWorkItem?.cancel()
                    hoverExitWorkItem = nil
                    if !expanded && !isHovering { scheduleHoverCollapse() }
                }
                .onChange(of: controller.presentationMode) { _, _ in
                    hoverExitWorkItem?.cancel()
                    hoverExitWorkItem = nil
                    keyboardExpanded = false
                    if isHovering { controller.setHovering(true, on: surface) }
                }
                .onChange(of: ScrubTarget(item)) { _, _ in
                    controller.setHovering(false, on: surface)
                    if isHovering { controller.setHovering(true, on: surface) }
                    keyboardExpanded = false
                    // Keep the original target locked through the active
                    // gesture. A later drag event must not adopt new media.
                    scrubCancelled = scrubTarget != nil
                    scrubbing = false
                    hoverExitWorkItem?.cancel()
                    hoverExitWorkItem = nil
                    if !isHovering && scrubTarget == nil { scheduleHoverCollapse() }
                }
                .onChange(of: item.playback.currentTime) { _, newValue in
                    if !scrubbing, let newValue { scrubValue = newValue }
                }
                .onChange(of: controller.activeSurface) { _, activeSurface in
                    if activeSurface != surface { resetInteraction() }
                }
                .onDisappear {
                    controller.setHovering(false, on: surface)
                    resetInteraction()
                    controller.setExpanded(false, on: surface)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
            }
        }
    }

    private func resetInteraction() {
        hoverExitWorkItem?.cancel()
        hoverExitWorkItem = nil
        scrubTarget = nil
        volumeTarget = nil
        cardDragItem = nil
        scrubCancelled = false
        scrubbing = false
        isHovering = false
        keyboardExpanded = false
    }

    /// Only non-slider regions can begin a source drag. Keeping the recognizer
    /// off the sliders' ancestors prevents simultaneous seek/volume and cycling.
    private func cardDragGesture(_ item: SidebarMediaController.Item) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { _ in
                // Wheel gestures belong to the AppKit host.
                guard NSEvent.pressedMouseButtons & 1 != 0,
                      controller.backgroundSourceCount > 1,
                      controller.matchesCurrentSource(item) else { return }
                if cardDragItem == nil { cardDragItem = item }
            }
            .onEnded { value in
                defer { cardDragItem = nil }
                guard let source = cardDragItem,
                      abs(value.translation.width) >= 40,
                      abs(value.translation.width) > abs(value.translation.height) else { return }
                SidebarMediaAnalytics.capture("switch_source")
                controller.cycleSource(for: source,
                                       direction: value.translation.width < 0 ? .next : .previous,
                                       from: surface)
            }
    }

    /// Fork: the card's body behind a row's buttons, where a drag cycles
    /// sources and a double click dismisses the player as its chevron does.
    /// It sits behind the buttons rather than around them, so a button's
    /// click never waits to see whether a second click follows.
    private func cardBody(_ item: SidebarMediaController.Item) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(TapGesture(count: 2).onEnded {
                guard controller.matchesCurrentSource(item) else { return }
                SidebarMediaAnalytics.capture("dismiss")
                controller.dismissCurrent(for: item, from: surface)
            })
            .simultaneousGesture(cardDragGesture(item))
    }

    /// The source tab's title for the icon's tooltip. A tab left paused in
    /// the background can be unloaded and lose its live title while the
    /// player still shows it; the media's own title stands in then.
    private func tabTitle(for item: SidebarMediaController.Item) -> String {
        let title = controller.previewSource(for: item)?.tab.title ?? ""
        return title.isEmpty ? item.playback.title : title
    }

    /// Keep the transport in one view at the card's bottom so the buttons do
    /// not move or change identity when pointer hover reveals the details.
    private func transportRow(_ item: SidebarMediaController.Item) -> some View {
        let isTopBar = surface.kind == .topBar
        let showsTrackControls = !isTopBar || self.showsTrackControls
        let restsOnTitle = showsTitleAtRest
        return HStack(spacing: 4) {
            Button(action: {
                iconClicks += 1
                SidebarMediaAnalytics.capture("show_tab")
                controller.showTab(for: item, from: surface)
            }) {
                siteIcon(item).frame(width: 24, height: 24)
            }
            .buttonStyle(SidebarMediaButtonStyle())
            .focusEffectDisabled()
            .focused($compactFocused)
            // What hovering the source's tab shows: its preview card, or
            // with Settings › Tab previews off, its title as a tooltip. A
            // click still goes to the tab.
            .background(MediaIconPreviewAnchor(
                source: controller.previewSource(for: item),
                placement: surface.kind == .topBar ? .belowAttached : .rightTopAttached,
                clicks: iconClicks))
            // The title shows sooner than a system tooltip would: the icon
            // stands in for the tab, and the card is small enough that the
            // pointer seldom rests on it long.
            .customTooltip(
                PhiPreferences.GeneralSettings.showTabPreviews.loadValue() ? nil : tabTitle(for: item),
                configuration: CustomTooltipConfiguration(
                    showDelay: 0.15,
                    placement: surface.kind == .topBar ? .below : .right))
            .accessibilityLabel(openTabLabel)
            .accessibilityIdentifier("sidebarMedia.sourceTab")
            .onChange(of: compactFocused) { _, focused in
                if focused && controller.presentationMode == .dynamic
                    && controller.matchesCurrentSource(item) {
                    keyboardExpanded = true
                    setExpanded(true)
                }
            }

            if restsOnTitle {
                restingTitle(item)
                    .transition(.opacity)
            } else {
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                if showsTrackControls {
                    controlButton("backward.end.fill", label: previousTrackLabel,
                                  enabled: item.playback.canPreviousTrack) {
                        SidebarMediaAnalytics.capture("previous_track")
                        controller.perform(.previousTrack, for: item, from: surface)
                    }
                    .accessibilityIdentifier("sidebarMedia.previousTrack")
                }
                playPauseButton(item)
                if showsTrackControls {
                    controlButton("forward.end.fill", label: nextTrackLabel,
                                  enabled: item.playback.canNextTrack) {
                        SidebarMediaAnalytics.capture("next_track")
                        controller.perform(.nextTrack, for: item, from: surface)
                    }
                    .accessibilityIdentifier("sidebarMedia.nextTrack")
                }
            }
            Spacer(minLength: 0)
            if showsTrackControls {
                controlButton(item.playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                              label: volumeLabel,
                              enabled: true, isSelected: controller.isVolumeExpanded, action: {
                                  // The volume slider opens below the player,
                                  // which the top bar has no room for: there
                                  // the button mutes, as Option-click does.
                                  let optionPressed = NSEvent.modifierFlags.contains(.option) || isTopBar
                                  SidebarMediaAnalytics.capture(optionPressed || item.playback.isMuted
                                      ? "toggle_mute" : "toggle_volume")
                                  controller.volumeButtonClicked(for: item, from: surface,
                                      optionPressed: optionPressed)
                              })
                    .frame(width: 24)
                    .accessibilityIdentifier("sidebarMedia.volumeButton")
                    .accessibilityAddTraits(controller.isVolumeExpanded ? .isSelected : [])
                    .accessibilityValue(item.playback.isMuted ? mutedStatusLabel : unmutedStatusLabel)
            }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: restsOnTitle)
        .padding(.horizontal, isTopBar ? 3 : 8)
        .frame(height: isTopBar ? TopBarController.miniPlayerHeight : 32)
        .overlay(alignment: .bottom) { compactProgress(item) }
        .background(cardBody(item))
        .simultaneousGesture(cardDragGesture(item))
    }

    /// Fork: Compact with title shows the media's title and time played while
    /// the pointer is elsewhere; hovering or focusing the card brings the
    /// controls back in their place.
    private var showsTitleAtRest: Bool {
        controller.presentationMode == .compactTitle && !controller.isExpanded
            && !isHovering && !compactFocused && !playPauseFocused && !controller.isVolumeExpanded
    }

    private func restingTitle(_ item: SidebarMediaController.Item) -> some View {
        HStack(spacing: 6) {
            Text(item.playback.title.isEmpty ? fallbackTitle : item.playback.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.playback.isLive {
                Text(liveLabel)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(secondary)
            } else if let position = item.playback.currentTime {
                Text(Self.timeString(max(0, scrubbing ? scrubValue : position)))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(secondary)
            }
        }
        .padding(.trailing, 4)
        // Clicks and drags fall through to the card's body behind.
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    /// Fork: the compact modes' progress, a hairline version of the expanded
    /// player's timeline in its colours, along the card's bottom edge and cut
    /// to the card's rounded corners.
    @ViewBuilder
    private func compactProgress(_ item: SidebarMediaController.Item) -> some View {
        let mode = controller.presentationMode
        if mode == .alwaysCompact || mode == .compactTitle, !controller.isExpanded,
           !item.playback.isLive, let duration = item.playback.duration, duration > 0,
           let position = item.playback.currentTime {
            let fraction = min(max(position / duration, 0), 1)
            GeometryReader { geometry in
                ZStack(alignment: .bottomLeading) {
                    Rectangle().fill(secondary.opacity(0.34))
                        .frame(height: 2)
                    Rectangle().fill(foreground.opacity(0.8))
                        .frame(width: geometry.size.width * fraction, height: 2)
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottomLeading)
                .clipShape(RoundedRectangle(cornerRadius: surface.kind == .topBar ? 8 : 9))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(reduceMotion ? nil : .linear(duration: 1), value: fraction)
        }
    }

    private func volumeRow(_ item: SidebarMediaController.Item) -> some View {
        HStack(spacing: 6) {
            if let volume = item.playback.volume {
                Slider(value: Binding(
                    get: { item.playback.volume ?? volume },
                    set: {
                        if volumeTarget == nil { SidebarMediaAnalytics.capture("adjust_volume") }
                        controller.setVolume($0, for: volumeTarget ?? item, from: surface)
                    }
                ), in: 0...1, onEditingChanged: { editing in
                    if !editing, volumeTarget != nil {
                        SidebarMediaAnalytics.capture("adjust_volume")
                    }
                    volumeTarget = editing ? item : nil
                })
                .themedTint(.themeColor)
                .disabled(item.playback.isMuted || !item.playback.canSetVolume || controller.isChangingTrack)
                .accessibilityLabel(volumeSliderLabel)
                .accessibilityIdentifier("sidebarMedia.volumeSlider")
            } else if item.playback.isLoadingVolume {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 10)
    }

    private func expandedDetails(_ item: SidebarMediaController.Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(item.playback.title.isEmpty ? fallbackTitle : item.playback.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(foreground)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("sidebarMedia.title")
                    if item.playback.canPictureInPicture {
                        Button {
                            SidebarMediaAnalytics.capture("picture_in_picture")
                            controller.perform(.pictureInPicture, for: item, from: surface)
                        } label: {
                            Image(item.playback.isPictureInPicture
                                  ? "sidebar-media-pip-exit" : "sidebar-media-pip-enter")
                                .resizable()
                                .renderingMode(.template)
                                .scaledToFit()
                                .frame(width: 16, height: 16)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(SidebarMediaButtonStyle())
                        .focusEffectDisabled()
                        .foregroundStyle(foreground)
                        .help(item.playback.isPictureInPicture ? exitPictureInPictureLabel
                                                               : enterPictureInPictureLabel)
                        .accessibilityLabel(item.playback.isPictureInPicture
                                            ? exitPictureInPictureLabel
                                            : enterPictureInPictureLabel)
                        .accessibilityIdentifier("sidebarMedia.pictureInPicture")
                    }
                    Button(action: {
                        SidebarMediaAnalytics.capture("dismiss")
                        controller.dismissCurrent(for: item, from: surface)
                    }) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(SidebarMediaButtonStyle())
                    .focusEffectDisabled()
                    .foregroundStyle(secondary)
                    .help(dismissLabel)
                    .accessibilityLabel(dismissLabel)
                    .accessibilityIdentifier("sidebarMedia.dismiss")
                }
                if let artist = item.playback.artist {
                    Text(artist)
                        .font(.system(size: 10))
                        .foregroundStyle(secondary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
            }
            .background(cardBody(item))
            .simultaneousGesture(cardDragGesture(item))

            if item.playback.isLive {
                liveTimeline
            } else if let duration = item.playback.duration, let position = item.playback.currentTime {
                VStack(spacing: 4) {
                    timeline(item, duration: duration, currentTime: position)
                    HStack {
                        Text(Self.timeString(position))
                            .accessibilityIdentifier("sidebarMedia.elapsed")
                        Spacer(minLength: 2)
                        Text(Self.timeString(duration))
                            .accessibilityIdentifier("sidebarMedia.duration")
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(secondary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
    }

    /// Fork: a live stream has no end, so the line is full and LIVE stands
    /// where the elapsed time would be.
    private var liveTimeline: some View {
        VStack(spacing: 4) {
            Capsule().fill(foreground.opacity(0.8))
                .frame(height: 3)
                .frame(maxWidth: .infinity)
                .frame(height: 18)
            HStack {
                Text(liveLabel)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("sidebarMedia.live")
                Spacer(minLength: 2)
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(liveAccessibilityLabel)
    }

    private var liveLabel: String {
        NSLocalizedString("sidebar.media.fork.live", value: "LIVE",
                          comment: "Sidebar media player - shown under the full progress line while the media is a live stream")
    }

    private var liveAccessibilityLabel: String {
        NSLocalizedString("sidebar.media.fork.liveAccessibility", value: "Live stream",
                          comment: "Sidebar media player - accessible description of the progress area for a live stream")
    }

    /// A single quiet progress line; the larger invisible hit area supports
    /// dragging, keyboard arrows, and VoiceOver adjustment without a knob.
    private func timeline(_ item: SidebarMediaController.Item,
                          duration: Double, currentTime: Double) -> some View {
        GeometryReader { geometry in
            let position = scrubbing ? scrubValue : currentTime
            let fraction = min(max(position / duration, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(secondary.opacity(0.34))
                Capsule().fill(foreground.opacity(0.8))
                    .frame(width: max(0, geometry.size.width * fraction))
            }
            .frame(height: 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard item.playback.canSeek else { return }
                    let target = ScrubTarget(item)
                    if scrubTarget == nil { scrubTarget = target }
                    guard !scrubCancelled, scrubTarget == target,
                          let current = controller.item,
                          ScrubTarget(current) == target else {
                        scrubCancelled = true
                        scrubbing = false
                        return
                    }
                    scrubbing = true
                    scrubValue = duration * min(max(value.location.x
                                                     / max(geometry.size.width, 1), 0), 1)
                }
                .onEnded { value in
                    guard item.playback.canSeek, !scrubCancelled,
                          let target = scrubTarget,
                          target == ScrubTarget(item),
                          let current = controller.item,
                          target == ScrubTarget(current) else {
                        scrubTarget = nil
                        scrubCancelled = false
                        scrubbing = false
                        if !isHovering { scheduleHoverCollapse() }
                        return
                    }
                    scrubValue = duration * min(max(value.location.x
                                                     / max(geometry.size.width, 1), 0), 1)
                    seek(scrubValue, for: item)
                    scrubTarget = nil
                    scrubCancelled = false
                    scrubbing = false
                    if !isHovering { scheduleHoverCollapse() }
                })
        }
        .frame(height: 18)
        .focusable(item.playback.canSeek)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            guard item.playback.canSeek else { return }
            switch direction {
            case .left: seek(currentTime - 5, for: item)
            case .right: seek(currentTime + 5, for: item)
            default: break
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(progressLabel)
        .accessibilityIdentifier("sidebarMedia.timeline")
        .accessibilityValue(String(
            format: progressValueFormat,
            Self.timeString(currentTime), Self.timeString(duration)))
        .accessibilityAdjustableAction { direction in
            guard item.playback.canSeek else { return }
            switch direction {
            case .increment: seek(currentTime + 5, for: item)
            case .decrement: seek(currentTime - 5, for: item)
            @unknown default: break
            }
        }
    }

    private func siteIcon(_ item: SidebarMediaController.Item) -> some View {
        Group {
            if let data = item.faviconData, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "waveform")
                    .resizable().aspectRatio(contentMode: .fit)
                    .foregroundStyle(secondary)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func playPauseButton(_ item: SidebarMediaController.Item) -> some View {
        let button = Button {
            SidebarMediaAnalytics.capture(item.playback.isPlaying ? "pause" : "play")
            controller.perform(.playPause, for: item, from: surface)
        } label: {
            Image(systemName: item.playback.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(SidebarMediaButtonStyle())
        .focusEffectDisabled()
        .disabled(!item.playback.canPlayPause)
        .focused($playPauseFocused)
        .help(item.playback.isPlaying ? pauseLabel : playLabel)
        .accessibilityLabel(item.playback.isPlaying ? pauseLabel : playLabel)
        .accessibilityIdentifier("sidebarMedia.playPause")
        button.accessibilityActions {
            if controller.backgroundSourceCount > 1 {
                Button(nextSourceLabel) {
                    SidebarMediaAnalytics.capture("switch_source")
                    controller.cycleSource(for: item, from: surface)
                }
            }
            if controller.presentationMode == .dynamic {
                Button(showDetailsLabel) {
                    guard controller.matchesCurrentSource(item) else { return }
                    SidebarMediaAnalytics.capture("show_details")
                    keyboardExpanded = true
                    setExpanded(true)
                }
            }
        }
    }

    private func seek(_ time: Double, for item: SidebarMediaController.Item) {
        SidebarMediaAnalytics.capture("seek")
        controller.perform(.seek(time), for: item, from: surface)
    }

    private func controlButton(_ symbol: String, label: String, enabled: Bool,
                               isSelected: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(foreground)
                .frame(width: 22, height: 22)
        }
        .buttonStyle(SidebarMediaButtonStyle(isSelected: isSelected))
        .focusEffectDisabled()
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }

    private func setExpanded(_ expanded: Bool) {
        guard controller.isExpanded != expanded else { return }
        controller.setExpanded(expanded, on: surface)
        if expanded && keyboardExpanded {
            DispatchQueue.main.async { playPauseFocused = true }
        }
    }

    private func scheduleHoverCollapse() {
        guard controller.presentationMode == .dynamic, !controller.isVolumeExpanded else { return }
        hoverExitWorkItem?.cancel()
        let task = DispatchWorkItem {
            hoverExitWorkItem = nil
            if controller.presentationMode == .dynamic,
               !keyboardExpanded && scrubTarget == nil && !isHovering && !controller.isVolumeExpanded {
                setExpanded(false)
            }
        }
        hoverExitWorkItem = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: task)
    }

    private func collapse() {
        controller.setHovering(false, on: surface)
        hoverExitWorkItem?.cancel()
        hoverExitWorkItem = nil
        keyboardExpanded = false
        setExpanded(false)
    }

    static func timeString(_ seconds: Double) -> String {
        let safeSeconds = seconds.isFinite ? min(max(0, seconds), Double(Int.max / 2)) : 0
        let whole = Int(safeSeconds)
        let minutes = whole / 60
        let remainder = whole % 60
        if minutes >= 60 {
            let minutePart = minutes % 60
            return "\(minutes / 60):\(minutePart < 10 ? "0" : "")\(minutePart):\(remainder < 10 ? "0" : "")\(remainder)"
        }
        return "\(minutes):\(remainder < 10 ? "0" : "")\(remainder)"
    }

    private var fallbackTitle: String {
        NSLocalizedString("sidebar.media.untitled", value: "Media",
                          comment: "Sidebar media player - Fallback title when the page and media session have no title")
    }
    private var nextSourceLabel: String {
        NSLocalizedString("sidebar.media.nextSource", value: "Next media source",
                          comment: "Sidebar media accessibility action - Cycle to the next background media tab without changing playback or tab focus")
    }
    private var dismissLabel: String {
        NSLocalizedString("sidebar.media.dismiss", value: "Dismiss media player",
                          comment: "Sidebar media player - Hide this media source without changing playback")
    }
    private var showDetailsLabel: String {
        NSLocalizedString("sidebar.media.showDetails", value: "Show media details",
                          comment: "Sidebar media player - VoiceOver action to reveal metadata and seeking controls without pointer hover")
    }
    private var progressLabel: String {
        NSLocalizedString("sidebar.media.progress", value: "Playback position",
                          comment: "Sidebar media player - Accessible label for the seek timeline")
    }
    private var progressValueFormat: String {
        NSLocalizedString("sidebar.media.progressValue", value: "%1$@ of %2$@",
                          comment: "Sidebar media player - Accessible playback position; first time is elapsed, second time is total duration")
    }
    private var mutedStatusLabel: String {
        NSLocalizedString("sidebar.media.mutedStatus", value: "Muted",
                          comment: "Sidebar media player - Accessible status when the source tab is muted")
    }
    private var unmutedStatusLabel: String {
        NSLocalizedString("sidebar.media.unmutedStatus", value: "Unmuted",
                          comment: "Sidebar media player - Accessible status when the source tab is not muted")
    }
    private var volumeLabel: String {
        NSLocalizedString("sidebar.media.volumeButton", value: "Volume (⌥-click to toggle mute)",
                          comment: "Sidebar media player - Open volume slider; Option-click toggles tab mute")
    }
    private var volumeSliderLabel: String {
        NSLocalizedString("sidebar.media.volumeSlider", value: "Playback volume",
                          comment: "Sidebar media player - Adjust the tab playback volume from zero to one hundred percent")
    }
    private var previousTrackLabel: String {
        NSLocalizedString("sidebar.media.previousTrack", value: "Previous track",
                          comment: "Sidebar media player - Play the previous track in the page queue")
    }
    private var nextTrackLabel: String {
        NSLocalizedString("sidebar.media.nextTrack", value: "Next track",
                          comment: "Sidebar media player - Play the next track in the page queue")
    }
    private var pauseLabel: String {
        NSLocalizedString("sidebar.media.pause", value: "Pause",
                          comment: "Sidebar media player - Pause the current page media")
    }
    private var playLabel: String {
        NSLocalizedString("sidebar.media.play", value: "Play",
                          comment: "Sidebar media player - Resume the current page media")
    }
    private var openTabLabel: String {
        NSLocalizedString("sidebar.media.openTab", value: "Show playing tab",
                          comment: "Sidebar media player - Switch to the tab that owns the media")
    }
    private var muteLabel: String {
        NSLocalizedString("sidebar.media.mute", value: "Mute tab",
                          comment: "Sidebar media player - Mute the tab that owns the media")
    }
    private var unmuteLabel: String {
        NSLocalizedString("sidebar.media.unmute", value: "Unmute tab",
                          comment: "Sidebar media player - Unmute the tab that owns the media")
    }
    private var enterPictureInPictureLabel: String {
        NSLocalizedString("sidebar.media.enterPictureInPicture",
                          value: "Open picture in picture",
                          comment: "Sidebar media player - Pop the playing video into a floating picture-in-picture window")
    }
    private var exitPictureInPictureLabel: String {
        NSLocalizedString("sidebar.media.exitPictureInPicture",
                          value: "Close picture in picture",
                          comment: "Sidebar media player - Return a picture-in-picture video to its page")
    }
}

/// The source tab's hover preview (title, address and snapshot, Settings ›
/// Tab previews) from the mini player's site icon: below it in the top bar,
/// beside it in the sidebar. An invisible AppKit view over the icon tracks
/// the pointer itself, as the tabs' own views do, and takes no clicks.
private struct MediaIconPreviewAnchor: NSViewRepresentable {
    let source: (tab: Tab, state: BrowserState)?
    let placement: CustomTooltipPlacement
    /// Bumped by each click on the icon, which dismisses the preview.
    let clicks: Int

    func makeNSView(context: Context) -> MediaIconPreviewAnchorView {
        MediaIconPreviewAnchorView()
    }

    func updateNSView(_ view: MediaIconPreviewAnchorView, context: Context) {
        view.update(source: source, placement: placement, clicks: clicks)
    }

    static func dismantleNSView(_ view: MediaIconPreviewAnchorView, coordinator: Void) {
        view.invalidate()
    }
}

@MainActor
private final class MediaIconPreviewAnchorView: NSView {
    private let registration = TabPreviewRegistration()
    private var trackingArea: NSTrackingArea?
    private var clicks = 0
    private var isHovering = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(source: (tab: Tab, state: BrowserState)?, placement: CustomTooltipPlacement, clicks: Int) {
        if clicks != self.clicks {
            self.clicks = clicks
            registration.cancelForInteraction()
        }
        guard let source else {
            registration.invalidate()
            return
        }
        registration.configure(anchorView: self, target: .tab(source.tab),
                               browserState: source.state, placement: placement)
        if isHovering { registration.setHovering(true) }
    }

    func invalidate() {
        isHovering = false
        registration.invalidate()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        registration.setHovering(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        registration.setHovering(false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { invalidate() }
    }
}
