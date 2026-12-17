// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import Combine
import CoreImage

/// Fork: Floating Tabs' tabs (`ForkTabCardsPresenter`), in the Space's tab
/// order: two columns of cards (a preview over the tab's icon and title), or
/// a list like the sidebar's. A tab group's tabs sit together (Chromium
/// keeps a group's tabs side by side) inside a dashed outline in the group's
/// colour, stepping around a group that starts or ends half way along a row
/// of cards, with the group's name on the outline and its buttons on hover.
///
/// An `NSCollectionView`, so only the tabs in view are built and they are
/// reused as it scrolls. Tabs drag to reorder (the others move apart to open
/// a gap), into or out of a group, or onto another tab to make a split.
@MainActor
final class ForkTabCardsGridView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate,
                                  NSCollectionViewDelegateFlowLayout {
    enum Style { case cards, list }

    static let inset: CGFloat = 8
    /// A list row's height, and the room a group's first and last rows keep
    /// for its outline and name.
    static let listRowHeight: CGFloat = 34
    static let listGroupTop: CGFloat = 14
    static let listGroupBottom: CGFloat = 5

    private weak var state: BrowserState?
    private let scrollView = NSScrollView()
    private let collectionView = ForkTabCardsCollectionView()
    private let flowLayout = ForkTabCardsFlowLayout()
    private let outlines = ForkTabGroupOutlineView()
    private(set) var tabs: [Tab] = []
    private(set) var style: Style
    private var highlightedId: Int?
    /// A dragged tab held over the middle of this tab would make a split,
    /// landing on this side of it (as on a sidebar tab row).
    private var splitTarget: TabSplitDropTarget? {
        didSet { if splitTarget != oldValue { refreshVisible(animated: true) } }
    }
    /// One of these tabs being dragged: its empty slot follows the pointer,
    /// the other tabs sliding aside, and it lands there. `original` is the
    /// order to go back to if it's let go somewhere else.
    private var liveDrag: (tab: Tab, original: [Tab])?
    /// Tabs opened from a rail folder, by guid, with the folder's name. They
    /// show it on a chip and stay where they are: dragging reorders and
    /// splits the normal tabs only.
    var folderNames: [Int: String] = [:]

    private func isFolderTab(_ tab: Tab) -> Bool { folderNames[tab.guid] != nil }
    private var lastContentHeight: CGFloat = 0

    var onChoose: ((Tab) -> Void)?
    /// The tabs' full height changed: the pane fits to it.
    var onContentHeightChange: (() -> Void)?
    /// Right-click between the cards.
    var onBlankMenu: (() -> NSMenu?)? {
        get { collectionView.onBlankMenu }
        set { collectionView.onBlankMenu = newValue }
    }

    override var isFlipped: Bool { true }

    init(state: BrowserState, style: Style) {
        self.state = state
        self.style = style
        super.init(frame: .zero)
        collectionView.collectionViewLayout = flowLayout
        collectionView.backgroundColors = [.clear]
        collectionView.isSelectable = true
        collectionView.allowsEmptySelection = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(ForkTabCardItem.self, forItemWithIdentifier: ForkTabCardItem.identifier)
        collectionView.registerForDraggedTypes([ForkTabManager.tabPasteboardType, ForkTabManager.bookmarkPasteboardType])
        collectionView.setDraggingSourceOperationMask(.move, forLocal: true)
        collectionView.onDragExit = { [weak self] in self?.dragLeft() }
        collectionView.onLayout = { [weak self] in self?.didLayout() }
        collectionView.addSubview(outlines)
        outlines.state = state
        applyStyleMetrics()

        scrollView.documentView = collectionView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var columns: Int { style == .cards ? 2 : 1 }
    private var cardHeight: CGFloat { style == .cards ? 110 : Self.listRowHeight }

    private func applyStyleMetrics() {
        flowLayout.minimumInteritemSpacing = 8
        // Card rows keep room between them for a group's name on its outline.
        flowLayout.minimumLineSpacing = style == .cards ? 18 : 2
        let top = style == .cards ? Self.inset + 8 : Self.inset
        flowLayout.sectionInset = NSEdgeInsets(top: top, left: Self.inset, bottom: Self.inset, right: Self.inset)
    }

    func setStyle(_ newStyle: Style) {
        guard newStyle != style else { return }
        style = newStyle
        applyStyleMetrics()
        collectionView.reloadData()
        flowLayout.invalidateLayout()
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        flowLayout.invalidateLayout()
    }

    /// The tabs' whole height, insets included.
    var contentHeight: CGFloat {
        flowLayout.collectionViewContentSize.height
    }

    private func didLayout() {
        updateOutlines()
        let height = contentHeight
        if abs(height - lastContentHeight) > 0.5 {
            lastContentHeight = height
            DispatchQueue.main.async { [weak self] in self?.onContentHeightChange?() }
        }
    }

    // MARK: Content

    /// Shows `newTabs`, animating tabs in and out when only some came or
    /// went, and lights `highlighted` (Ctrl-Tab, search).
    func apply(_ newTabs: [Tab], highlighted: Int?) {
        let old = tabs.map(\.guid)
        let new = newTabs.map(\.guid)
        highlightedId = highlighted
        let oldGroups = tabs.map(\.groupToken)
        // Mid-drag the tabs show where the dragged one would land; the same
        // tabs in the saved order mustn't pull them back.
        if liveDrag != nil, Set(old) == Set(new) {
            refreshVisible()
            return
        }
        guard old != new else {
            tabs = newTabs
            // A list's group rows keep room for the outline: their heights
            // follow group changes.
            if style == .list, oldGroups != newTabs.map(\.groupToken) { flowLayout.invalidateLayout() }
            refreshVisible()
            return
        }
        let removed = Set(old).subtracting(new)
        let inserted = Set(new).subtracting(old)
        let keptInOrder = old.filter { !removed.contains($0) } == new.filter { !inserted.contains($0) }
        tabs = newTabs
        guard keptInOrder, window != nil, !ForkTabCardsAnimation.isOff else {
            collectionView.reloadData()
            updateOutlines()
            return
        }
        let removedPaths = Set(old.enumerated().filter { removed.contains($0.element) }.map { IndexPath(item: $0.offset, section: 0) })
        let insertedPaths = Set(new.enumerated().filter { inserted.contains($0.element) }.map { IndexPath(item: $0.offset, section: 0) })
        collectionView.animator().performBatchUpdates({
            collectionView.deleteItems(at: removedPaths)
            collectionView.insertItems(at: insertedPaths)
        }, completionHandler: { [weak self] _ in
            self?.flowLayout.invalidateLayout()
            self?.updateOutlines()
        })
        refreshVisible()
    }

    /// Re-renders the tabs in view (numbers, highlight, previews).
    func refreshVisible(animated: Bool = false) {
        for item in collectionView.visibleItems() {
            guard let card = item as? ForkTabCardItem,
                  let path = collectionView.indexPath(for: item), path.item < tabs.count else { continue }
            configure(card, at: path.item, animated: animated)
        }
        updateOutlines()
    }

    private func configure(_ card: ForkTabCardItem, at index: Int, animated: Bool = false) {
        let tab = tabs[index]
        let extras = listExtras(at: index)
        card.configure(tab, style: style, highlighted: tab.guid == highlightedId,
                       anyHighlighted: highlightedId != nil, topRoom: extras.top, bottomRoom: extras.bottom,
                       state: state)
        card.setFolderName(folderNames[tab.guid])
        card.setSplitDropSide(splitTarget?.tabId == tab.guid ? splitTarget?.side : nil, animated: animated)
        // Reordering, a faint copy of the dragged tab stays in the tabs,
        // sliding with them to where it would land (AppKit hides it for the
        // drag; the picture under the pointer is the tab itself). Over
        // another tab, to split with it, it leaves.
        let isDragged = liveDrag?.tab === tab
        card.view.isHidden = false
        card.view.alphaValue = isDragged ? (splitTarget != nil ? 0 : 0.4) : 1
    }

    func scrollToTab(_ guid: Int) {
        guard let index = tabs.firstIndex(where: { $0.guid == guid }) else { return }
        collectionView.animator().scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .nearestHorizontalEdge)
    }

    /// A list row's extra room above (first of a group) and below (last).
    private func listExtras(at index: Int) -> (top: CGFloat, bottom: CGFloat) {
        guard style == .list, index < tabs.count, let token = tabs[index].groupToken else { return (0, 0) }
        let first = index == 0 || tabs[index - 1].groupToken != token
        let last = index == tabs.count - 1 || tabs[index + 1].groupToken != token
        return (first ? Self.listGroupTop : 0, last ? Self.listGroupBottom : 0)
    }

    private func updateOutlines() {
        outlines.frame = collectionView.bounds
        var runs: [(group: WebContentGroupInfo, frames: [NSRect])] = []
        var current: (token: String, group: WebContentGroupInfo, frames: [NSRect])?
        for (index, tab) in tabs.enumerated() {
            var frame = flowLayout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame ?? .zero
            let extras = listExtras(at: index)
            frame.origin.y += extras.top
            frame.size.height -= extras.top + extras.bottom
            if let token = tab.groupToken, let group = state?.groups[token] {
                if current?.token == token {
                    current?.frames.append(frame)
                } else {
                    if let current { runs.append((current.group, current.frames)) }
                    current = (token, group, [frame])
                }
            } else if let finished = current {
                runs.append((finished.group, finished.frames))
                current = nil
            }
        }
        if let current { runs.append((current.group, current.frames)) }
        outlines.update(runs: runs, pad: style == .cards ? 5 : 3)
    }

    // MARK: Data source

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        tabs.count
    }

    /// Nothing for AppKit's drop bar, should it still ask for one.
    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let view = NSView()
        view.isHidden = true
        return view
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: ForkTabCardItem.identifier, for: indexPath)
        if let card = item as? ForkTabCardItem, indexPath.item < tabs.count {
            configure(card, at: indexPath.item)
            card.onClick = { [weak self, weak card] in
                guard let self, let tab = card?.tab else { return }
                self.onChoose?(tab)
            }
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> NSSize {
        let width = floor((collectionView.bounds.width - Self.inset * 2 - CGFloat(columns - 1) * 8) / CGFloat(columns))
        let extras = listExtras(at: indexPath.item)
        return NSSize(width: max(60, width), height: cardHeight + extras.top + extras.bottom)
    }

    // MARK: Drag to reorder, group and ungroup

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard indexPath.item < tabs.count, let state, !isFolderTab(tabs[indexPath.item]) else { return nil }
        return ForkTabManager.pasteboardItem(for: tabs[indexPath.item], windowId: state.windowId)
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let bookmark = draggedBookmark(draggingInfo)
        let dragged = draggedTab(draggingInfo)
        guard dragged != nil || (bookmark.map { !$0.isFolder } ?? false) else {
            splitTarget = nil
            return []
        }
        if let dragged, let target = splitCandidate(for: dragged, at: draggingInfo) {
            splitTarget = target.target
            proposedDropIndexPath.pointee = NSIndexPath(forItem: target.index, inSection: 0)
            proposedDropOperation.pointee = .on
            return .move
        }
        splitTarget = nil
        if let dragged, let drag = liveDrag, drag.tab === dragged {
            followPointer(with: dragged, at: draggingInfo)
            let slot = tabs.firstIndex { $0 === dragged } ?? 0
            proposedDropIndexPath.pointee = NSIndexPath(forItem: slot, inSection: 0)
            proposedDropOperation.pointee = .before
            return .move
        }
        if proposedDropOperation.pointee == .on { proposedDropOperation.pointee = .before }
        return .move
    }

    // MARK: Live reorder

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        guard let path = indexPaths.first, path.item < tabs.count else { return }
        // A let-go that lands nowhere puts the tab straight back rather than
        // waiting for the image to slide home first.
        session.animatesToStartingPositionsOnCancelOrFail = false
        liveDrag = (tabs[path.item], tabs)
        refreshVisible()
    }

    /// The card drawn from its layers: `cacheDisplay` draws a layer-backed
    /// card blank.
    static func snapshot(of view: NSView) -> NSImage? {
        guard let layer = view.layer, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let scale = view.window?.backingScaleFactor ?? 2
        let width = Int((view.bounds.width * scale).rounded(.up))
        let height = Int((view.bounds.height * scale).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        if layer.contentsAreFlipped() || view.isFlipped {
            context.translateBy(x: 0, y: view.bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        view.effectiveAppearance.performAsCurrentDrawingAppearance { layer.render(in: context) }
        guard let cgImage = context.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: view.bounds.size)
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        dragLeft()
        liveDrag = nil
        refreshVisible()
    }

    /// The dragged tab's slot moves to the edge of the tab under the
    /// pointer that the pointer is nearer.
    private func followPointer(with dragged: Tab, at info: NSDraggingInfo) {
        let point = collectionView.convert(info.draggingLocation, from: nil)
        guard let path = collectionView.indexPathForItem(at: point), path.item < tabs.count,
              tabs[path.item] !== dragged, !isFolderTab(tabs[path.item]),
              let frame = collectionView.layoutAttributesForItem(at: path)?.frame,
              let from = tabs.firstIndex(where: { $0 === dragged }) else { return }
        let past = style == .cards ? point.x >= frame.midX : point.y >= frame.midY
        var to = past ? path.item + 1 : path.item
        if from < to { to -= 1 }
        moveLive(from: from, to: to)
    }

    private func moveLive(from: Int, to: Int) {
        guard from != to, tabs.indices.contains(from), tabs.indices.contains(to) else { return }
        tabs.insert(tabs.remove(at: from), at: to)
        let move = {
            self.collectionView.moveItem(at: IndexPath(item: from, section: 0), to: IndexPath(item: to, section: 0))
            if self.style == .list { self.flowLayout.invalidateLayout() }
        }
        guard !ForkTabCardsAnimation.isOff else {
            move()
            refreshVisible()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            collectionView.animator().performBatchUpdates(move) { [weak self] _ in
                self?.refreshVisible()
                self?.updateOutlines()
            }
        }
    }

    /// The drag left the tabs (or ended without landing here): no split is
    /// shown, and the tabs go back to their order.
    private func dragLeft() {
        splitTarget = nil
        guard let drag = liveDrag, let from = tabs.firstIndex(where: { $0 === drag.tab }),
              let to = drag.original.firstIndex(where: { $0 === drag.tab }) else { return }
        moveLive(from: from, to: to)
    }

    /// The tab under the pointer, when the pointer is over its middle and
    /// the dragged tab can make a split with it (or join its split). The
    /// edges stay for reordering.
    private func splitCandidate(for dragged: Tab, at info: NSDraggingInfo)
        -> (target: TabSplitDropTarget, index: Int)? {
        guard let state else { return nil }
        let point = collectionView.convert(info.draggingLocation, from: nil)
        guard let path = collectionView.indexPathForItem(at: point), path.item < tabs.count,
              let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return nil }
        let target = tabs[path.item]
        guard !isFolderTab(target) else { return nil }
        let extras = listExtras(at: path.item)
        let surface = NSRect(x: frame.minX, y: frame.minY + extras.top, width: frame.width,
                             height: frame.height - extras.top - extras.bottom)
        let middle = style == .cards
            ? surface.insetBy(dx: surface.width * 0.2, dy: surface.height * 0.15)
            : surface.insetBy(dx: 0, dy: surface.height * 0.25)
        guard target !== dragged, middle.contains(point),
              dragged.groupToken == target.groupToken,
              state.splitGroup(forTabId: dragged.guid) == nil else { return nil }
        if let group = state.splitGroup(forTabId: target.guid),
           !state.canAddNormalTabToSplit(group.id, tabId: dragged.guid) {
            return nil
        }
        let side: TabSplitDropSide = point.x < surface.midX ? .left : .right
        return (TabSplitDropTarget(tabId: target.guid, side: side), path.item)
    }

    /// Makes the split a drop on a tab's middle asked for.
    private func performSplit(_ dragged: Tab, _ target: TabSplitDropTarget, in state: BrowserState) -> Bool {
        if let group = state.splitGroup(forTabId: target.tabId),
           let pane = group.tabIds.firstIndex(of: target.tabId) {
            return state.addTabToSplit(group.id, tabId: dragged.guid, slot: pane + (target.side == .right ? 1 : 0))
        }
        return state.createSplit(
            leftTabId: target.side == .left ? dragged.guid : target.tabId,
            rightTabId: target.side == .left ? target.tabId : dragged.guid,
            layout: .vertical,
            anchorTabId: target.tabId
        ) != nil
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        guard let state else { return false }
        let split = splitTarget
        splitTarget = nil
        if dropOperation == .on, let split, let dragged = draggedTab(draggingInfo) {
            liveDrag = nil
            return performSplit(dragged, split, in: state)
        }
        let target = indexPath.item
        // A bookmark dragged out of a folder: an ordinary tab again, where it
        // was dropped.
        if let bookmark = draggedBookmark(draggingInfo), !bookmark.isFolder {
            let after = target < tabs.count ? tabs[target] : nil
            let index = after.flatMap { a in state.normalTabs.firstIndex(where: { $0 === a }) } ?? state.normalTabs.count
            state.moveBookmarkOut(bookmark, toNormalTabs: index)
            return true
        }
        guard let tab = draggedTab(draggingInfo),
              let from = state.normalTabs.firstIndex(where: { $0 === tab }) else { return false }
        // The neighbours the tab lands between decide its group: inside a
        // group (both neighbours in it), it joins; otherwise it leaves one.
        let before: Tab?
        let after: Tab?
        if let drag = liveDrag, drag.tab === tab, let slot = tabs.firstIndex(where: { $0 === tab }) {
            // Already shown where it lands.
            before = slot > 0 ? tabs[slot - 1] : nil
            after = slot + 1 < tabs.count ? tabs[slot + 1] : nil
            liveDrag = nil
        } else {
            before = target > 0 && target - 1 < tabs.count ? tabs[target - 1] : nil
            after = target < tabs.count ? tabs[target] : nil
        }
        let to = after.flatMap { a in state.normalTabs.firstIndex(where: { $0 === a }) }
            ?? before.flatMap { b in state.normalTabs.firstIndex(where: { $0 === b }).map { $0 + 1 } }
            ?? state.normalTabs.count
        if to != from, to != from + 1 {
            state.moveNormalTabLocally(from: from, to: to)
        }
        guard let bridge = ChromiumLauncher.sharedInstance().bridge else { return true }
        let ids = [NSNumber(value: Int64(tab.guid))]
        let windowId = Int64(state.windowId)
        if let token = before?.groupToken, token == after?.groupToken, before !== tab, after !== tab {
            if tab.groupToken != token { bridge.addTabsToGroup(withWindowId: windowId, tabIds: ids, tokenHex: token) }
        } else if tab.groupToken != nil, before?.groupToken != tab.groupToken || before === tab,
                  after?.groupToken != tab.groupToken || after === tab {
            bridge.removeTabsFromGroup(withWindowId: windowId, tabIds: ids)
        }
        return true
    }

    private func draggedTab(_ info: NSDraggingInfo) -> Tab? {
        guard let guid = info.draggingPasteboard.string(forType: ForkTabManager.tabPasteboardType).flatMap(Int.init) else { return nil }
        return state?.normalTabs.first { $0.guid == guid }
    }

    private func draggedBookmark(_ info: NSDraggingInfo) -> Bookmark? {
        guard let guid = info.draggingPasteboard.string(forType: ForkTabManager.bookmarkPasteboardType) else { return nil }
        return state?.bookmarkManager.bookmark(withGuid: guid)
    }

    // MARK: Ctrl-Tab and search highlight

    /// The tab for `guid` takes the chosen look and scrolls into view.
    func highlight(_ guid: Int?) {
        highlightedId = guid
        refreshVisible()
        if let guid { scrollToTab(guid) }
    }
}

/// Reports each layout pass, so the group outlines follow the tabs.
final class ForkTabCardsCollectionView: NSCollectionView {
    var onLayout: (() -> Void)?
    /// Right-click between the cards: the tab area menu.
    var onBlankMenu: (() -> NSMenu?)?
    /// A drag left the cards, or ended.
    var onDragExit: (() -> Void)?

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        onDragExit?()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        super.draggingEnded(sender)
        onDragExit?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onBlankMenu?()
    }

    override func layout() {
        super.layout()
        onLayout?()
    }
}

// MARK: - Group outlines

/// The dashed outline of each tab group, traced around its tabs: a plain
/// rounded box when the group fills whole rows, stepping in at the top when
/// it starts on a row's right and out at the bottom when it ends on a row's
/// left. The group's name sits on the outline; Ungroup and Close appear on
/// hover.
final class ForkTabGroupOutlineView: NSView {
    weak var state: BrowserState?
    private var shapes: [CAShapeLayer] = []
    private var labels: [ForkTabGroupLabel] = []

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.zPosition = 10
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Only the group labels take the pointer.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        var view = hit
        while let current = view, current !== self {
            if current is ForkTabGroupLabel { return hit }
            view = current.superview
        }
        return nil
    }

    func update(runs: [(group: WebContentGroupInfo, frames: [NSRect])], pad: CGFloat) {
        while shapes.count < runs.count {
            let shape = CAShapeLayer()
            shape.fillColor = nil
            shape.lineWidth = 1.5
            shape.lineDashPattern = [5, 4]
            layer?.addSublayer(shape)
            shapes.append(shape)
            let label = ForkTabGroupLabel()
            addSubview(label)
            labels.append(label)
        }
        while shapes.count > runs.count {
            shapes.removeLast().removeFromSuperlayer()
            labels.removeLast().removeFromSuperview()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, run) in runs.enumerated() {
            let color = run.group.color.nsColor
            shapes[index].frame = bounds
            shapes[index].strokeColor = color.cgColor
            shapes[index].path = Self.path(around: run.frames, pad: pad)
            let top = run.frames.first.map { $0.minY - pad } ?? 0
            let left = run.frames.map(\.minX).min() ?? 0
            labels[index].configure(group: run.group, state: state)
            let size = labels[index].fittingSize
            labels[index].frame = NSRect(x: left + 6, y: top - size.height / 2, width: size.width, height: size.height)
        }
        CATransaction.commit()
    }

    /// Traces the tabs' union, `pad` out, with rounded corners: the rows'
    /// outer edges, stepping where the first or last row is part full.
    static func path(around frames: [NSRect], pad: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard !frames.isEmpty else { return path }
        let rows = Dictionary(grouping: frames, by: { Int($0.minY.rounded()) }).sorted { $0.key < $1.key }
        let boxes: [NSRect] = rows.map { _, cards in
            cards.reduce(cards[0]) { $0.union($1) }.insetBy(dx: -pad, dy: -pad)
        }
        // Neighbouring rows meet half way across the gap between them, so the
        // outline is one line around them all.
        var outline: [CGPoint] = []
        for (i, box) in boxes.enumerated() {
            let top = i == 0 ? box.minY : (boxes[i - 1].maxY + box.minY) / 2
            let bottom = i == boxes.count - 1 ? box.maxY : (box.maxY + boxes[i + 1].minY) / 2
            outline.append(CGPoint(x: box.maxX, y: top))
            outline.append(CGPoint(x: box.maxX, y: bottom))
        }
        for (i, box) in boxes.enumerated().reversed() {
            let top = i == 0 ? box.minY : (boxes[i - 1].maxY + box.minY) / 2
            let bottom = i == boxes.count - 1 ? box.maxY : (box.maxY + boxes[i + 1].minY) / 2
            outline.append(CGPoint(x: box.minX, y: bottom))
            outline.append(CGPoint(x: box.minX, y: top))
        }
        var points: [CGPoint] = []
        for point in outline where points.last != point { points.append(point) }
        if points.first == points.last { points.removeLast() }
        var corners: [CGPoint] = []
        for (i, p) in points.enumerated() {
            let prev = points[(i - 1 + points.count) % points.count]
            let next = points[(i + 1) % points.count]
            let straight = (prev.x == p.x && p.x == next.x) || (prev.y == p.y && p.y == next.y)
            if !straight { corners.append(p) }
        }
        guard corners.count >= 3 else { return path }
        let radius: CGFloat = 10
        let start = CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2)
        path.move(to: start)
        for i in 0..<corners.count {
            let corner = corners[(i + 1) % corners.count]
            let after = corners[(i + 2) % corners.count]
            let span = min(abs(corner.x - after.x) + abs(corner.y - after.y),
                           abs(corner.x - corners[i].x) + abs(corner.y - corners[i].y))
            path.addArc(tangent1End: corner, tangent2End: after, radius: min(radius, span / 2))
        }
        path.closeSubpath()
        return path
    }
}

/// A group's name on its outline, with Ungroup and Close shown on hover.
final class ForkTabGroupLabel: NSView {
    private let name = NSTextField(labelWithString: "")
    private let ungroup = NSButton()
    private let close = NSButton()
    private let plate = NSView()
    private weak var group: WebContentGroupInfo?
    private weak var state: BrowserState?
    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { updateButtons() } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        plate.wantsLayer = true
        plate.layer?.cornerRadius = 5
        name.font = .systemFont(ofSize: 10.5, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        for (button, symbol, tip) in [
            (ungroup, "rectangle.split.2x1", NSLocalizedString("tabManager.group.ungroup", value: "Ungroup tabs",
                comment: "Floating Tabs panel - button on a tab group's column that moves its tabs out of the group, ending the group")),
            (close, "xmark", NSLocalizedString("tabManager.group.close", value: "Close group and its tabs",
                comment: "Floating Tabs panel - button on a tab group's column that closes the group and every tab in it")),
        ] {
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
            button.contentTintColor = .labelColor
            button.toolTip = tip
            button.target = self
            button.alphaValue = 0
        }
        ungroup.action = #selector(ungroupClicked)
        close.action = #selector(closeClicked)
        for view in [plate, name, ungroup, close] { addSubview(view) }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(group: WebContentGroupInfo, state: BrowserState?) {
        self.group = group
        self.state = state
        let members = state?.normalTabs.filter { $0.groupToken == group.token }.count ?? 0
        name.stringValue = group.title.isEmpty ? group.displayTitle(memberCount: members) : group.title
        name.textColor = group.color.nsColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            plate.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
        }
        needsLayout = true
    }

    private var textWidth: CGFloat { min(150, ceil(name.intrinsicContentSize.width)) }

    override var fittingSize: NSSize {
        NSSize(width: textWidth + 12 + 42, height: 16)
    }

    override func layout() {
        super.layout()
        plate.frame = NSRect(x: 0, y: 0, width: textWidth + 12, height: bounds.height)
        name.frame = NSRect(x: 6, y: 1, width: textWidth, height: bounds.height - 2)
        ungroup.frame = NSRect(x: textWidth + 14, y: -1, width: 18, height: 18)
        close.frame = NSRect(x: textWidth + 33, y: -1, width: 18, height: 18)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    private func updateButtons() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            ungroup.animator().alphaValue = isHovered ? 1 : 0
            close.animator().alphaValue = isHovered ? 1 : 0
        }
    }

    @objc private func ungroupClicked() {
        guard let state, let group, let bridge = ChromiumLauncher.sharedInstance().bridge else { return }
        let members = state.normalTabs.filter { $0.groupToken == group.token }.map { NSNumber(value: Int64($0.guid)) }
        guard !members.isEmpty else { return }
        bridge.removeTabsFromGroup(withWindowId: Int64(state.windowId), tabIds: members)
    }

    @objc private func closeClicked() {
        guard let state, let group, let bridge = ChromiumLauncher.sharedInstance().bridge else { return }
        bridge.closeGroup(withWindowId: Int64(state.windowId), tokenHex: group.token)
    }
}

// MARK: - Tab

/// One tab. As a card: its preview (Chromium's thumbnail, or its icon large
/// while there is none; faded and grey while the tab is unloaded), then its
/// icon and title. As a list row: icon and title, as in the sidebar. The
/// chosen tab takes the sidebar's selected fill; during Ctrl-Tab or a search
/// that is the tab it would switch to. ⌘ held shows the tab's number in
/// place of its icon. A click chooses it, waiting a moment for a second
/// click when double-click closes tabs.
final class ForkTabCardItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("forkTabCard")
    private static let previews = NSCache<NSNumber, NSImage>()

    private let card = ForkTabCardView()
    private let preview = NSImageView()
    private let previewPlate = NSView()
    private let previewIcon = NSImageView()
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private let numberLabel = ForkTabNumberLabel()
    private(set) weak var tab: Tab?
    private weak var state: BrowserState?
    private var style: ForkTabCardsGridView.Style = .cards
    private var cancellables = Set<AnyCancellable>()
    private var numbersObserver: AnyCancellable?
    private var isAsleep = false
    private var isHighlighted = false
    private var anyHighlighted = false
    private var topRoom: CGFloat = 0
    private var bottomRoom: CGFloat = 0
    private var faviconImage: NSImage?
    /// A dragged tab would land on this side of the tab, as a split: the
    /// tab makes room for it, as a sidebar row does.
    private var splitDropSide: TabSplitDropSide?
    private var splitPlaceholder: SideTabSplitPlaceholderView?
    /// The rail folder a tab opened from a bookmark belongs to.
    private let folderChip = ForkFolderChip()
    private static let splitGap: CGFloat = 4
    var onClick: (() -> Void)?

    /// The picture under the pointer while the tab is dragged: the whole
    /// card. AppKit's own is built from `imageView` and `textField`, which
    /// this item doesn't use, so it dragged nothing visible.
    override var draggingImageComponents: [NSDraggingImageComponent] {
        guard let image = ForkTabCardsGridView.snapshot(of: view) else { return [] }
        let component = NSDraggingImageComponent(key: .icon)
        component.contents = image
        component.frame = view.bounds
        return [component]
    }

    override func loadView() {
        view = card
        card.wantsLayer = true
        card.surface.wantsLayer = true
        card.surface.layer?.cornerCurve = .continuous
        previewPlate.wantsLayer = true
        previewPlate.layer?.cornerRadius = 6
        previewPlate.layer?.cornerCurve = .continuous
        previewPlate.layer?.masksToBounds = true
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.imageAlignment = .alignTop
        previewIcon.imageScaling = .scaleProportionallyUpOrDown
        previewPlate.addSubview(previewIcon)
        previewPlate.addSubview(preview)
        icon.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.usesSingleLineMode = true
        closeButton.isBordered = false
        closeButton.bezelStyle = .regularSquare
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.isHidden = true
        closeButton.toolTip = NSLocalizedString("tabCards.closeTab", value: "Close tab",
            comment: "Floating Tabs - button on a tab that closes it")
        for subview in [previewPlate, icon, titleLabel, numberLabel, closeButton, folderChip] { card.surface.addSubview(subview) }
        card.onLayout = { [weak self] in self?.layoutCard() }
        card.onClick = { [weak self] event in self?.clicked(event) }
        card.onMenu = { [weak self] in self?.tabMenu() }
        card.onHover = { [weak self] hovered in
            self?.closeButton.isHidden = !hovered
            self?.updateFill()
        }
        numbersObserver = NotificationCenter.default.publisher(for: ForkTabNumbers.changedNotification)
            .sink { [weak self] _ in self?.updateNumber() }
    }

    func setFolderName(_ name: String?) {
        folderChip.setName(name, overPreview: style == .cards)
        view.needsLayout = true
        layoutCard()
    }

    func configure(_ tab: Tab, style: ForkTabCardsGridView.Style, highlighted: Bool, anyHighlighted: Bool,
                   topRoom: CGFloat, bottomRoom: CGFloat, state: BrowserState?) {
        let sameTab = self.tab === tab && self.style == style
        self.tab = tab
        self.state = state
        self.style = style
        isHighlighted = highlighted
        self.anyHighlighted = anyHighlighted
        self.topRoom = topRoom
        self.bottomRoom = bottomRoom
        previewPlate.isHidden = style != .cards
        titleLabel.font = .systemFont(ofSize: style == .cards ? 12 : 13)
        card.surface.layer?.cornerRadius = style == .cards ? 10 : 8
        if !sameTab {
            cancellables.removeAll()
            tab.$title.combineLatest(tab.$url)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] title, url in self?.titleLabel.stringValue = title.isEmpty ? (url ?? "") : title }
                .store(in: &cancellables)
            tab.$liveFaviconData.combineLatest(tab.$cachedFaviconData)
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak tab] live, cached in
                    guard let self else { return }
                    if let data = live ?? cached, let image = NSImage(data: data) {
                        self.faviconImage = image
                        self.icon.image = image
                    } else {
                        self.faviconImage = nil
                        self.icon.setFavicon(for: tab?.url, configuration: FaviconConfiguration(cornerRadius: 3))
                    }
                    self.updatePreviewPlaceholder()
                }
                .store(in: &cancellables)
            Publishers.CombineLatest3(tab.$isDiscarded, tab.$isUnloaded, TabFaviconPresentation.dimmingEnabledPublisher)
                .map { TabFaviconPresentation.isAsleep(isDiscarded: $0, isUnloaded: $1, dimmingEnabled: $2) }
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] asleep in self?.setAsleep(asleep) }
                .store(in: &cancellables)
            // A fresh preview once a load finishes.
            tab.$isLoading.removeDuplicates().filter { !$0 }.dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak tab] _ in
                    guard let tab else { return }
                    Self.previews.removeObject(forKey: NSNumber(value: tab.guid))
                    self?.loadPreview()
                }
                .store(in: &cancellables)
        }
        loadPreview()
        updateFill()
        updateNumber()
        card.needsLayout = true
    }

    private func loadPreview() {
        guard let tab, style == .cards else { return }
        let key = NSNumber(value: tab.guid)
        if let cached = Self.previews.object(forKey: key) {
            preview.image = cached
        } else if let data = ChromiumLauncher.sharedInstance().bridge?.thumbnail(forTab: Int64(tab.guid)),
                  let image = NSImage(data: data) {
            Self.previews.setObject(image, forKey: key)
            preview.image = image
        } else {
            preview.image = nil
        }
        updatePreviewPlaceholder()
    }

    /// No thumbnail yet (a tab not shown since launch): its icon, large, on
    /// a plate.
    private func updatePreviewPlaceholder() {
        let empty = preview.image == nil
        previewIcon.isHidden = !empty
        previewIcon.image = faviconImage ?? icon.image
        card.effectiveAppearance.performAsCurrentDrawingAppearance {
            previewPlate.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(empty ? 0.06 : 0).cgColor
        }
    }

    private func setAsleep(_ asleep: Bool) {
        isAsleep = asleep
        let filters = asleep ? [CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: 0]) ?? CIFilter()] : []
        for view in [previewPlate, icon] {
            view.wantsLayer = true
            view.layerUsesCoreImageFilters = true
            view.contentFilters = filters
        }
        icon.alphaValue = asleep ? TabFaviconPresentation.unloadedFaviconOpacity : 1
        previewPlate.alphaValue = asleep ? 0.6 : 1
        card.needsLayout = true
    }

    private func updateNumber() {
        let number = tab.flatMap { tab in MainActor.assumeIsolated { ForkTabNumbers.shared.number(forTab: tab.guid) } }
        let shows = numberLabel.show(number, centeredOn: iconSlot)
        icon.isHidden = shows
        card.showsAsleepRing = isAsleep && !shows
    }

    private var isActive: Bool { tab != nil && tab === state?.focusingTab }

    /// The chosen look: the tab Ctrl-Tab or a search would switch to while
    /// there is one, otherwise the tab in front.
    private var looksChosen: Bool { anyHighlighted ? isHighlighted : isActive }

    private func updateFill() {
        let fill: NSColor
        if looksChosen {
            fill = NSColor(resource: .sidebarTabSelected)
        } else if card.isHovered {
            fill = NSColor(resource: .sidebarTabHovered)
        } else {
            fill = style == .cards ? NSColor.labelColor.withAlphaComponent(0.05) : .clear
        }
        card.effectiveAppearance.performAsCurrentDrawingAppearance {
            card.surface.layer?.backgroundColor = fill.cgColor
        }
        titleLabel.textColor = looksChosen || style == .cards ? .labelColor : .labelColor.withAlphaComponent(0.85)
    }

    private var iconSlot: NSRect = .zero

    func setSplitDropSide(_ side: TabSplitDropSide?, animated: Bool) {
        guard side != splitDropSide else { return }
        splitDropSide = side
        if side != nil, splitPlaceholder == nil {
            let placeholder = SideTabSplitPlaceholderView()
            placeholder.layer?.cornerRadius = style == .cards ? 10 : 8
            placeholder.alphaValue = 0
            card.addSubview(placeholder, positioned: .below, relativeTo: card.surface)
            splitPlaceholder = placeholder
            layoutCard()
        }
        guard animated else {
            splitPlaceholder?.alphaValue = side == nil ? 0 : 1
            layoutCard()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            splitPlaceholder?.animator().alphaValue = side == nil ? 0 : 1
            layoutCard()
            card.surface.layoutSubtreeIfNeeded()
        }
    }

    private func layoutCard() {
        let bounds = card.bounds
        var surface = NSRect(x: 0, y: topRoom, width: bounds.width, height: max(0, bounds.height - topRoom - bottomRoom))
        if let side = splitDropSide {
            let half = floor((surface.width - Self.splitGap) / 2)
            let other = surface.width - half - Self.splitGap
            if side == .left {
                splitPlaceholder?.frame = NSRect(x: 0, y: surface.minY, width: half, height: surface.height)
                surface = NSRect(x: half + Self.splitGap, y: surface.minY, width: other, height: surface.height)
            } else {
                splitPlaceholder?.frame = NSRect(x: other + Self.splitGap, y: surface.minY, width: half, height: surface.height)
                surface.size.width = other
            }
        } else if let splitPlaceholder {
            splitPlaceholder.frame = surface.insetBy(dx: surface.width / 4, dy: 0)
        }
        card.surface.frame = surface
        let inner = card.surface.bounds
        if style == .cards {
            previewPlate.frame = NSRect(x: 5, y: 5, width: inner.width - 10, height: inner.height - 33)
            preview.frame = previewPlate.bounds
            let iconSize: CGFloat = 30
            previewIcon.frame = NSRect(x: (previewPlate.bounds.width - iconSize) / 2,
                                       y: (previewPlate.bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
            let rowY = inner.height - 25
            iconSlot = NSRect(x: 7, y: rowY + 2, width: 16, height: 16)
            titleLabel.frame = NSRect(x: 29, y: rowY + 2, width: max(0, inner.width - 37 - 16), height: 17)
            closeButton.frame = NSRect(x: inner.width - 22, y: rowY + 1, width: 18, height: 18)
            // Top left of the preview.
            let chip = folderChip.fittingSize
            folderChip.frame = NSRect(x: previewPlate.frame.minX + 5, y: previewPlate.frame.minY + 5,
                                      width: min(chip.width, previewPlate.frame.width - 10), height: chip.height)
        } else {
            let mid = inner.height / 2
            iconSlot = NSRect(x: 10, y: mid - 9, width: 18, height: 18)
            // Before the close button, the title making room for it.
            let chip = folderChip.isHidden ? .zero : folderChip.fittingSize
            let chipWidth = min(chip.width, max(0, (inner.width - 62) / 2))
            folderChip.frame = NSRect(x: inner.width - 28 - chipWidth, y: mid - chip.height / 2,
                                      width: chipWidth, height: chip.height)
            let titleRoom = folderChip.isHidden ? 26 : 34 + chipWidth
            titleLabel.frame = NSRect(x: 36, y: mid - 9, width: max(0, inner.width - 36 - titleRoom), height: 18)
            closeButton.frame = NSRect(x: inner.width - 24, y: mid - 9, width: 18, height: 18)
        }
        let iconSize = isAsleep ? iconSlot.width * 0.8 : iconSlot.width
        icon.frame = NSRect(x: iconSlot.midX - iconSize / 2, y: iconSlot.midY - iconSize / 2, width: iconSize, height: iconSize)
        card.ringCentre = NSPoint(x: iconSlot.midX, y: iconSlot.midY)
        card.ringSize = iconSlot.width + 4
        updateNumber()
    }

    /// The tab's sidebar menu, or the selection's when this tab is in it.
    private func tabMenu() -> NSMenu? {
        guard let tab, let state else { return nil }
        let menu = NSMenu()
        if state.multiSelection.guids.contains(tab.guid),
           TabMultiSelectionMenu.populateIfNeeded(menu, browserState: state) {
            return menu
        }
        tab.makeContextMenu(on: menu)
        return menu
    }

    private func clicked(_ event: NSEvent) {
        if event.clickCount >= 2 {
            ForkTabClickDeferral.cancel()
            _ = tab?.closeOnDoubleClick(modifierFlags: event.modifierFlags)
            return
        }
        ForkTabClickDeferral.cancel()
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if PhiPreferences.GeneralSettings.doubleClickToCloseTabs.loadValue(), flags.isEmpty {
            ForkTabClickDeferral.deferSwitch { [weak self] in self?.onClick?() }
        } else {
            onClick?()
        }
    }

    /// Asks Chromium to close the tab, as the sidebar's X does.
    /// `BrowserState.closeTab` only records a close Chromium already made,
    /// so calling it left the page playing and the window on a black screen.
    @objc private func closeClicked() {
        tab?.close()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        splitDropSide = nil
        splitPlaceholder?.alphaValue = 0
        cancellables.removeAll()
        tab = nil
        preview.image = nil
    }
}

/// The tab's own view: hover, clicks, and the dashed ring of an unloaded
/// tab's icon. Its `surface` is the tab's plate (a list row's group room
/// sits outside it).
final class ForkTabCardView: NSView {
    let surface = ForkFlippedView()
    var onLayout: (() -> Void)?
    /// Right-click: the tab's own menu, as in the sidebar.
    var onMenu: (() -> NSMenu?)?
    var onClick: ((NSEvent) -> Void)?
    var onHover: ((Bool) -> Void)?
    private(set) var isHovered = false
    private var tracking: NSTrackingArea?
    private let ring = CAShapeLayer()
    var ringCentre: NSPoint = .zero { didSet { updateRing() } }
    var ringSize: CGFloat = 19 { didSet { updateRing() } }
    var showsAsleepRing = false { didSet { updateRing() } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(surface)
        ring.fillColor = nil
        ring.lineWidth = 1
        ring.lineDashPattern = [3, 3]
        ring.isHidden = true
        surface.wantsLayer = true
        surface.layer?.addSublayer(ring)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    private func updateRing() {
        ring.isHidden = !showsAsleepRing
        guard showsAsleepRing else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.frame = surface.bounds
        ring.path = CGPath(ellipseIn: NSRect(x: ringCentre.x - ringSize / 2, y: ringCentre.y - ringSize / 2,
                                             width: ringSize, height: ringSize), transform: nil)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ring.strokeColor = NSColor.labelColor.withAlphaComponent(0.4).cgColor
        }
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onHover?(false)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?(event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onMenu?()
    }

    override var mouseDownCanMoveWindow: Bool { false }
}

/// The flow layout without AppKit's bar marking where a drop lands: the
/// tabs sliding aside show it.
private final class ForkTabCardsFlowLayout: NSCollectionViewFlowLayout {
    override func layoutAttributesForInterItemGap(before indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        nil
    }

    override func layoutAttributesForSupplementaryView(ofKind elementKind: NSCollectionView.SupplementaryElementKind,
                                                       at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard elementKind != NSCollectionView.elementKindInterItemGapIndicator else { return nil }
        return super.layoutAttributesForSupplementaryView(ofKind: elementKind, at: indexPath)
    }
}

/// A tab's rail folder: its icon and name on a small pill.
final class ForkFolderChip: NSView {
    private let glyph = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var overPreview = true
    private var theme: (theme: Theme, appearance: Appearance)?
    private var themeObservation: AnyObject?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        glyph.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        addSubview(glyph)
        addSubview(label)
        isHidden = true
        // Follows the Space's theme, not just the app's: a Space switch or
        // a theme edit recolours the chip in place.
        themeObservation = subscribe { [weak self] theme, appearance in
            self?.theme = (theme, appearance)
            self?.updateColors()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setName(_ name: String?, overPreview: Bool) {
        isHidden = name == nil
        label.stringValue = name ?? ""
        toolTip = name
        self.overPreview = overPreview
        updateColors()
        needsLayout = true
    }

    override var fittingSize: NSSize {
        NSSize(width: ceil(label.intrinsicContentSize.width) + 30, height: 16)
    }

    override func layout() {
        super.layout()
        glyph.frame = NSRect(x: 5, y: (bounds.height - 11) / 2, width: 12, height: 11)
        let height = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 20, y: (bounds.height - height) / 2, width: max(0, bounds.width - 22), height: height)
    }

    private func updateColors() {
        // The theme colour: solid over a page preview, where it has to read
        // against anything; a tint in a list row, its text in the colour.
        let theme = self.theme.map { ThemedColor.themeColor.resolve(theme: $0.theme, appearance: $0.appearance) }
            ?? ThemedColor.themeColor.resolve(in: self)
        let ink: NSColor
        if overPreview {
            layer?.backgroundColor = theme.cgColor
            let rgb = theme.usingColorSpace(.sRGB) ?? theme
            let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
            ink = luminance > 0.6 ? NSColor.black.withAlphaComponent(0.85) : .white
        } else {
            let isDark = self.theme?.appearance.isDark
                ?? (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            layer?.backgroundColor = theme.withAlphaComponent(isDark ? 0.32 : 0.2).cgColor
            // Lifted toward white on a dark row, deepened on a light one, so
            // a muted theme colour still reads.
            ink = isDark ? (theme.blended(withFraction: 0.55, of: .white) ?? theme)
                         : (theme.blended(withFraction: 0.45, of: .black) ?? theme)
        }
        label.textColor = ink
        glyph.contentTintColor = ink
    }
}
