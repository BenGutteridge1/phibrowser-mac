// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import CoreImage
import Combine

/// One row of the Floating Tabs panel's columns.
enum ForkTabManagerItem {
    case tab(Tab)
    case bookmark(Bookmark, depth: Int)
    case folder(Bookmark, depth: Int, expanded: Bool)

    var id: String {
        switch self {
        case .tab(let tab): return "t\(tab.guid)"
        case .bookmark(let bookmark, _): return "b\(bookmark.guid)"
        case .folder(let folder, _, _): return "f\(folder.guid)"
        }
    }

    /// Opens on Return or a click; a folder only opens and shuts.
    var isChoosable: Bool {
        if case .folder = self { return false }
        return true
    }
}

/// The panel's columns, left to right: the Space's folders, its ungrouped
/// tabs, then one column per tab group. Each scrolls on its own and reuses
/// its rows (`NSTableView`), so hundreds of tabs open and filter at once.
/// Dividers between columns drag to resize the column on their left; the
/// widths are kept per Space.
final class ForkTabManagerColumnsView: NSView {
    enum Kind: Hashable {
        case folders, tabs, group(String)

        var key: String {
            switch self {
            case .folders: return "folders"
            case .tabs: return "tabs"
            case .group(let token): return "group:\(token)"
            }
        }
    }

    struct ColumnModel {
        let kind: Kind
        var items: [ForkTabManagerItem]
        var group: WebContentGroupInfo?
    }

    static let minColumnWidth: CGFloat = 90
    static let maxColumnWidth: CGFloat = 1200
    static let dividerWidth: CGFloat = 9
    static let defaultWidths: [String: CGFloat] = ["folders": 200, "tabs": 250]
    static let defaultGroupWidth: CGFloat = 210

    private weak var state: BrowserState?
    private var columns: [ForkTabManagerColumnView] = []
    private var dividers: [ForkTabManagerDividerView] = []
    private var widths: [String: CGFloat] = [:]

    /// The column widths changed (a drag, or columns came or went): the
    /// panel resizes to fit.
    var onPreferredSizeChange: (() -> Void)?
    var onChoose: ((ForkTabManagerItem) -> Void)?

    override var isFlipped: Bool { true }

    init(state: BrowserState) {
        self.state = state
        super.init(frame: .zero)
        wantsLayer = true
        loadWidths()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Size

    var preferredWidth: CGFloat {
        columns.reduce(0) { $0 + width(for: $1.kind) } + CGFloat(max(0, columns.count - 1)) * Self.dividerWidth
    }

    /// Enough for the longest column, within what the panel allows.
    var preferredHeight: CGFloat {
        columns.map(\.contentHeight).max() ?? 0
    }

    private func width(for kind: Kind) -> CGFloat {
        widths[kind.key] ?? Self.defaultWidths[kind.key] ?? Self.defaultGroupWidth
    }

    private var widthsKey: String? {
        state.map { ForkSettings.Key.tabManagerWidthsPrefix + $0.spaceId }
    }

    private func loadWidths() {
        guard let key = widthsKey,
              let stored = UserDefaults.standard.dictionary(forKey: key) as? [String: Double] else { return }
        widths = stored.mapValues { CGFloat($0) }
    }

    private func saveWidths() {
        guard let key = widthsKey else { return }
        UserDefaults.standard.set(widths.mapValues { Double($0) }, forKey: key)
    }

    // MARK: Content

    /// Rebuilds the columns from `models`, keeping each column's view (and
    /// its scroll position) across updates. Columns that came or went
    /// animate in or out with the panel's size.
    func apply(_ models: [ColumnModel], highlighted: String?) {
        guard let state else { return }
        var byKind = Dictionary(uniqueKeysWithValues: columns.map { ($0.kind, $0) })
        var next: [ForkTabManagerColumnView] = []
        for model in models {
            let column = byKind.removeValue(forKey: model.kind) ?? {
                let column = ForkTabManagerColumnView(kind: model.kind, state: state)
                column.onChoose = { [weak self] item in self?.onChoose?(item) }
                column.onToggleFolder = { [weak self] _ in self?.onFolderToggled?() }
                column.onExpandFolder = { [weak self] guid in self?.onExpandFolder?(guid) }
                addSubview(column)
                return column
            }()
            column.update(items: model.items, group: model.group, highlighted: highlighted)
            column.setBottomInset(bottomInset)
            next.append(column)
        }
        let changedColumns = next.map(\.kind) != columns.map(\.kind)
        for gone in byKind.values { gone.removeFromSuperview() }
        columns = next
        while dividers.count < max(0, columns.count - 1) {
            let divider = ForkTabManagerDividerView()
            divider.onDrag = { [weak self, weak divider] delta, phase in
                guard let self, let divider else { return }
                self.dividerDragged(divider, delta: delta, phase: phase)
            }
            addSubview(divider)
            dividers.append(divider)
        }
        while dividers.count > max(0, columns.count - 1) {
            dividers.removeLast().removeFromSuperview()
        }
        needsLayout = true
        if changedColumns { onPreferredSizeChange?() }
    }

    var onFolderToggled: (() -> Void)?
    var onExpandFolder: ((String) -> Void)?

    /// Every choosable row in order, left column first: what Return and the
    /// arrow keys walk.
    var choosableItems: [ForkTabManagerItem] {
        columns.flatMap { $0.items.filter(\.isChoosable) }
    }

    func scrollToItem(id: String) {
        for column in columns where column.scrollToItem(id: id) { return }
    }

    /// Room kept below every column's rows (the mini player's), so the last
    /// rows scroll clear of it.
    private(set) var bottomInset: CGFloat = 0

    func setBottomInset(_ inset: CGFloat) {
        guard inset != bottomInset else { return }
        bottomInset = inset
        columns.forEach { $0.setBottomInset(inset) }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for (index, column) in columns.enumerated() {
            let isLast = index == columns.count - 1
            let width = isLast ? max(Self.minColumnWidth, bounds.width - x) : width(for: column.kind)
            column.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width
            if !isLast {
                dividers[index].frame = NSRect(x: x, y: 0, width: Self.dividerWidth, height: bounds.height)
                x += Self.dividerWidth
            }
        }
    }

    // MARK: Resizing

    private var dragStartWidth: CGFloat = 0

    private func dividerDragged(_ divider: ForkTabManagerDividerView, delta: CGFloat, phase: ForkTabManagerDividerView.Phase) {
        guard let index = dividers.firstIndex(where: { $0 === divider }), index < columns.count else { return }
        let kind = columns[index].kind
        switch phase {
        case .began:
            dragStartWidth = columns[index].frame.width
        case .changed:
            widths[kind.key] = min(Self.maxColumnWidth, max(Self.minColumnWidth, dragStartWidth + delta))
            onPreferredSizeChange?()
            needsLayout = true
        case .ended:
            saveWidths()
        }
    }
}

// MARK: - Column

/// One column: a group's header (its colour, name, Ungroup and Close), then
/// its rows in a scroll view that reuses them.
final class ForkTabManagerColumnView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    let kind: ForkTabManagerColumnsView.Kind
    private weak var state: BrowserState?
    private(set) var items: [ForkTabManagerItem] = []
    private var group: WebContentGroupInfo?
    private var highlighted: String?

    var onChoose: ((ForkTabManagerItem) -> Void)?
    var onToggleFolder: ((Bookmark) -> Void)?

    private let scrollView = NSScrollView()
    private let tableView = ForkTabManagerTableView()
    /// Lit while a drag over the column would land in it (a group, or the
    /// ungrouped tabs).
    private let dropPlate = NSView()
    /// The folder row lit while a drag would land in that folder.
    private var dropRow: Int?
    private let header = NSView()
    private let headerDot = NSView()
    private let nameField = NSTextField()
    private lazy var ungroupButton = Self.headerButton(symbol: "rectangle.split.2x1",
        tooltip: NSLocalizedString("tabManager.group.ungroup", value: "Ungroup tabs",
            comment: "Floating Tabs panel - button on a tab group's column that moves its tabs out of the group, ending the group"))
    private lazy var closeButton = Self.headerButton(symbol: "xmark",
        tooltip: NSLocalizedString("tabManager.group.close", value: "Close group and its tabs",
            comment: "Floating Tabs panel - button on a tab group's column that closes the group and every tab in it"))
    private var groupCancellables = Set<AnyCancellable>()

    static let headerHeight: CGFloat = 32
    static let topPadding: CGFloat = 8

    override var isFlipped: Bool { true }

    init(kind: ForkTabManagerColumnsView.Kind, state: BrowserState) {
        self.kind = kind
        self.state = state
        super.init(frame: .zero)

        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.selectionHighlightStyle = .none
        tableView.style = .plain
        tableView.focusRingType = .none
        tableView.addTableColumn(NSTableColumn(identifier: .init("main")))
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)
        tableView.doubleAction = #selector(rowDoubleClicked)
        tableView.registerForDraggedTypes([ForkTabManager.tabPasteboardType, ForkTabManager.bookmarkPasteboardType])
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        tableView.draggingDestinationFeedbackStyle = .regular

        dropPlate.wantsLayer = true
        dropPlate.layer?.cornerRadius = 10
        dropPlate.layer?.cornerCurve = .continuous
        dropPlate.alphaValue = 0
        addSubview(dropPlate)
        tableView.dropOwner = self

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        addSubview(scrollView)

        if case .group = kind {
            headerDot.wantsLayer = true
            headerDot.layer?.cornerRadius = 4
            nameField.isBordered = false
            nameField.drawsBackground = false
            nameField.focusRingType = .none
            nameField.font = .systemFont(ofSize: 12, weight: .semibold)
            nameField.lineBreakMode = .byTruncatingTail
            nameField.cell?.usesSingleLineMode = true
            nameField.delegate = self
            nameField.placeholderString = NSLocalizedString("tabManager.group.namePlaceholder", value: "Name this group",
                comment: "Floating Tabs panel - placeholder of a tab group's name field while it has no name")
            ungroupButton.target = self
            ungroupButton.action = #selector(ungroupClicked)
            closeButton.target = self
            closeButton.action = #selector(closeGroupClicked)
            for view in [headerDot, nameField, ungroupButton, closeButton] { header.addSubview(view) }
            addSubview(header)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func headerButton(symbol: String, tooltip: String) -> NSButton {
        let button = NSButton()
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        return button
    }

    private var hasHeader: Bool {
        if case .group = kind { return true }
        return false
    }

    /// Rows grow tighter as a column fills: 30pt for a few, 24pt for many.
    var rowHeight: CGFloat {
        max(24, min(30, 30 - (CGFloat(items.count) - 6) * 0.6))
    }

    var contentHeight: CGFloat {
        (hasHeader ? Self.headerHeight : Self.topPadding)
            + CGFloat(items.count) * (rowHeight + 2) + 8
    }

    override func layout() {
        super.layout()
        dropPlate.frame = bounds.insetBy(dx: 3, dy: 2)
        let top = hasHeader ? Self.headerHeight : Self.topPadding
        if hasHeader {
            header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
            let mid = Self.headerHeight / 2
            closeButton.frame = NSRect(x: bounds.width - 30, y: mid - 11, width: 22, height: 22)
            ungroupButton.frame = NSRect(x: bounds.width - 54, y: mid - 11, width: 22, height: 22)
            headerDot.frame = NSRect(x: 14, y: mid - 4, width: 8, height: 8)
            let nameX: CGFloat = 28
            nameField.frame = NSRect(x: nameX, y: mid - 9, width: max(20, bounds.width - 58 - nameX), height: 18)
        }
        scrollView.frame = NSRect(x: 6, y: top, width: max(0, bounds.width - 12), height: max(0, bounds.height - top))
        tableView.tableColumns.first?.width = scrollView.contentSize.width
    }

    // MARK: Content

    func update(items newItems: [ForkTabManagerItem], group newGroup: WebContentGroupInfo?, highlighted newHighlight: String?) {
        let oldIds = items.map(\.id)
        let newIds = newItems.map(\.id)
        let heightChanged = rowHeight != max(24, min(30, 30 - (CGFloat(newItems.count) - 6) * 0.6))
        items = newItems
        highlighted = newHighlight
        bindGroup(newGroup)
        tableView.rowHeight = rowHeight
        if oldIds == newIds {
            // Same rows: refresh what they show in place.
            tableView.enumerateAvailableRowViews { _, row in
                guard row < self.items.count,
                      let cell = self.tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ForkTabManagerRowView else { return }
                cell.configure(self.items[row], highlighted: self.items[row].id == self.highlighted, state: self.state)
            }
            if heightChanged { tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count)) }
            return
        }
        // Rows only came or went: animate them in and out.
        let kept = oldIds.filter { Set(newIds).contains($0) }
        if kept == newIds.filter({ Set(oldIds).contains($0) }), !heightChanged {
            let removed = IndexSet(oldIds.indices.filter { !Set(newIds).contains(oldIds[$0]) })
            let inserted = IndexSet(newIds.indices.filter { !Set(oldIds).contains(newIds[$0]) })
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            tableView.beginUpdates()
            tableView.removeRows(at: removed, withAnimation: reduce ? [] : .effectFade)
            tableView.insertRows(at: inserted, withAnimation: reduce ? [] : .effectFade)
            tableView.endUpdates()
            tableView.enumerateAvailableRowViews { _, row in
                guard row < self.items.count,
                      let cell = self.tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ForkTabManagerRowView else { return }
                cell.configure(self.items[row], highlighted: self.items[row].id == self.highlighted, state: self.state)
            }
        } else {
            tableView.reloadData()
        }
    }

    func setBottomInset(_ inset: CGFloat) {
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8 + inset, right: 0)
    }

    @discardableResult
    func scrollToItem(id: String) -> Bool {
        guard let row = items.firstIndex(where: { $0.id == id }) else { return false }
        tableView.scrollRowToVisible(row)
        return true
    }

    private func bindGroup(_ newGroup: WebContentGroupInfo?) {
        guard newGroup !== group else { return }
        group = newGroup
        groupCancellables.removeAll()
        guard let newGroup else { return }
        newGroup.$title.combineLatest(newGroup.$color)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] title, color in
                guard let self else { return }
                if self.nameField.currentEditor() == nil { self.nameField.stringValue = title }
                self.headerDot.layer?.backgroundColor = color.nsColor.cgColor
            }
            .store(in: &groupCancellables)
    }

    // MARK: Group actions

    private var groupToken: String? {
        if case .group(let token) = kind { return token }
        return nil
    }

    @objc private func ungroupClicked() {
        guard let state, let token = groupToken,
              let bridge = ChromiumLauncher.sharedInstance().bridge else { return }
        let members = state.normalTabs.filter { $0.groupToken == token }.map { NSNumber(value: Int64($0.guid)) }
        guard !members.isEmpty else { return }
        bridge.removeTabsFromGroup(withWindowId: Int64(state.windowId), tabIds: members)
    }

    @objc private func closeGroupClicked() {
        guard let state, let token = groupToken,
              let bridge = ChromiumLauncher.sharedInstance().bridge else { return }
        bridge.closeGroup(withWindowId: Int64(state.windowId), tokenHex: token)
    }

    /// The name is saved when editing ends (Return, Tab or a click away).
    func controlTextDidEndEditing(_ obj: Notification) {
        guard let state, let token = groupToken,
              let bridge = ChromiumLauncher.sharedInstance().bridge else { return }
        let title = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        guard title != group?.title else { return }
        bridge.updateTabGroupTitle(withWindowId: Int64(state.windowId), tokenHex: token, title: title)
    }

    // MARK: Rows

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("forkTabManagerRow")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: nil) as? ForkTabManagerRowView)
            ?? { let view = ForkTabManagerRowView(); view.identifier = identifier; return view }()
        cell.configure(items[row], highlighted: items[row].id == highlighted, state: state)
        cell.setDropTarget(row == dropRow)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ForkTabManagerPlainRowView()
    }

    @objc private func rowClicked() {
        let row = tableView.clickedRow
        guard row >= 0, row < items.count else { return }
        let item = items[row]
        ForkTabClickDeferral.cancel()
        if case .folder(let folder, _, _) = item {
            onToggleFolder?(folder)
        }
        // With double-click to close on, a tab waits a moment for a second
        // click before it is chosen, as in the sidebar and the top bar, so a
        // double-click closes it without switching to it (or shutting the
        // panel) first. The current tab waits too: choosing it shuts the
        // panel.
        if case .tab = item, Self.doubleClickClosesTabs(NSApp.currentEvent?.modifierFlags ?? []) {
            ForkTabClickDeferral.deferSwitch { [weak self] in self?.onChoose?(item) }
            return
        }
        onChoose?(item)
    }

    /// The second click of a double-click on a tab closes it.
    @objc private func rowDoubleClicked() {
        let row = tableView.clickedRow
        ForkTabClickDeferral.cancel()
        guard row >= 0, row < items.count, case .tab(let tab) = items[row] else { return }
        _ = tab.closeOnDoubleClick(modifierFlags: NSApp.currentEvent?.modifierFlags ?? [])
    }

    private static func doubleClickClosesTabs(_ flags: NSEvent.ModifierFlags) -> Bool {
        PhiPreferences.GeneralSettings.doubleClickToCloseTabs.loadValue()
            && flags.intersection([.command, .shift, .option, .control]).isEmpty
    }

    // MARK: Drag and drop

    /// Lights the folder row (`row`) or the whole column a drag would land
    /// in; nil and false put both out.
    func setDropHighlight(row: Int?, column: Bool) {
        if row != dropRow {
            for old in [dropRow, row].compactMap({ $0 }) where old < items.count {
                (tableView.view(atColumn: 0, row: old, makeIfNecessary: false) as? ForkTabManagerRowView)?
                    .setDropTarget(old == row)
            }
            dropRow = row
        }
        let alpha: CGFloat = column ? 1 : 0
        guard dropPlate.alphaValue != alpha else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dropPlate.layer?.backgroundColor = NSColor(resource: .sidebarTabHovered).cgColor
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            dropPlate.animator().alphaValue = alpha
        }
    }

    func clearDropHighlight() {
        setDropHighlight(row: nil, column: false)
        springOpen(nil)
    }

    /// A folder took a drop: it opens, to show what went in.
    var onExpandFolder: ((String) -> Void)?

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row < items.count else { return nil }
        let item = NSPasteboardItem()
        switch items[row] {
        case .tab(let tab):
            item.setString(String(tab.guid), forType: ForkTabManager.tabPasteboardType)
        case .bookmark(let bookmark, _), .folder(let bookmark, _, _):
            item.setString(bookmark.guid, forType: ForkTabManager.bookmarkPasteboardType)
        }
        return item
    }

    /// The folder row under the pointer, if any. A shut folder held under a
    /// drag opens, so a folder inside it can be reached.
    private func folderUnderPointer(_ info: NSDraggingInfo) -> (row: Int, folder: Bookmark)? {
        let row = tableView.row(at: tableView.convert(info.draggingLocation, from: nil))
        guard row >= 0, row < items.count, case .folder(let folder, _, let expanded) = items[row] else {
            springOpen(nil)
            return nil
        }
        springOpen(expanded ? nil : folder.guid)
        return (row, folder)
    }

    private var springGuid: String?
    private var springWork: DispatchWorkItem?

    private func springOpen(_ guid: String?) {
        guard guid != springGuid else { return }
        springWork?.cancel()
        springWork = nil
        springGuid = guid
        guard let guid else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.springGuid == guid else { return }
            self.onExpandFolder?(guid)
        }
        springWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        springOpen(nil)
    }


    /// Whether `folder` is `bookmark` or lies inside it.
    private static func isInside(_ folder: Bookmark, _ bookmark: Bookmark) -> Bool {
        var current: Bookmark? = folder
        while let node = current {
            if node === bookmark || node.guid == bookmark.guid { return true }
            current = node.parent
        }
        return false
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        let result = dropTarget(info, proposedRow: row, operation: operation)
        switch result {
        case .reorder:
            tableView.draggingDestinationFeedbackStyle = .regular
            setDropHighlight(row: nil, column: false)
            if operation == .on { tableView.setDropRow(row, dropOperation: .above) }
            return .move
        case .folder(let folderRow):
            tableView.draggingDestinationFeedbackStyle = .none
            setDropHighlight(row: folderRow, column: false)
            tableView.setDropRow(folderRow, dropOperation: .on)
            return .move
        case .column:
            tableView.draggingDestinationFeedbackStyle = .none
            setDropHighlight(row: nil, column: true)
            tableView.setDropRow(-1, dropOperation: .on)
            return .move
        case .none:
            setDropHighlight(row: nil, column: false)
            return []
        }
    }

    private enum DropTarget { case reorder, folder(Int), column, none }

    private func dropTarget(_ info: NSDraggingInfo, proposedRow row: Int,
                            operation: NSTableView.DropOperation) -> DropTarget {
        if let tab = draggedTab(info) {
            // Within its own column: it moves to where it is dropped.
            if isOwnColumn(tab) { return .reorder }
            switch kind {
            case .folders:
                // Only onto a folder: a tab in this column is one of a folder's.
                guard let target = folderUnderPointer(info) else { return .none }
                return .folder(target.row)
            case .tabs, .group:
                return .column
            }
        }
        if let bookmark = draggedBookmark(info) {
            switch kind {
            case .folders:
                guard let target = folderUnderPointer(info), !Self.isInside(target.folder, bookmark),
                      target.folder !== bookmark.parent else { return .none }
                return .folder(target.row)
            case .tabs, .group:
                return bookmark.isFolder ? .none : .column
            }
        }
        return .none
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        clearDropHighlight()
        guard let state, let bridge = ChromiumLauncher.sharedInstance().bridge else { return false }
        let windowId = Int64(state.windowId)
        if let tab = draggedTab(info) {
            if isOwnColumn(tab) {
                return reorder(tab, toRow: row, in: state)
            }
            let tabIds = [NSNumber(value: Int64(tab.guid))]
            switch kind {
            case .tabs:
                bridge.removeTabsFromGroup(withWindowId: windowId, tabIds: tabIds)
            case .group(let token):
                bridge.addTabsToGroup(withWindowId: windowId, tabIds: tabIds, tokenHex: token)
            case .folders:
                guard row >= 0, row < items.count, case .folder(let folder, _, _) = items[row] else { return false }
                if !state.addSplitBookmarkFromTab(tab, toFolderGuid: folder.guid) {
                    _ = state.moveNormalTab(tabId: tab.guid, toBookmark: folder.guid, index: nil)
                }
                onExpandFolder?(folder.guid)
            }
            return true
        }
        if let bookmark = draggedBookmark(info) {
            switch kind {
            case .folders:
                guard row >= 0, row < items.count, case .folder(let folder, _, _) = items[row] else { return false }
                state.bookmarkManager.moveBookmark(bookmark, to: folder)
                onExpandFolder?(folder.guid)
            case .tabs:
                // Out of its folder: an ordinary tab again, at the end.
                state.moveBookmarkOut(bookmark, toNormalTabs: state.normalTabs.count)
            case .group(let token):
                let members = state.normalTabs.enumerated().filter { $0.element.groupToken == token }
                let after = (members.last?.offset ?? (state.normalTabs.count - 1)) + 1
                _ = state.moveBookmarkIntoGroup(bookmark, toGroup: token, groupIndex: members.count,
                                                normalTabsIndex: after)
            }
            return true
        }
        return false
    }

    private func draggedBookmark(_ info: NSDraggingInfo) -> Bookmark? {
        guard let guid = info.draggingPasteboard.string(forType: ForkTabManager.bookmarkPasteboardType) else { return nil }
        return state?.bookmarkManager.bookmark(withGuid: guid)
    }

    private func isOwnColumn(_ tab: Tab) -> Bool {
        switch kind {
        case .tabs: return tab.groupToken == nil
        case .group(let token): return tab.groupToken == token
        case .folders: return false
        }
    }

    /// Moves `tab` to before the column's row `row` (after its last row past
    /// the end), in the window's tab order; a group's tab stays in its group.
    private func reorder(_ tab: Tab, toRow row: Int, in state: BrowserState) -> Bool {
        let tabs = state.normalTabs
        guard let from = tabs.firstIndex(where: { $0 === tab }) else { return false }
        let columnTabs = items.compactMap { item -> Tab? in
            if case .tab(let tab) = item { return tab }
            return nil
        }
        let to: Int
        if row < columnTabs.count, let anchor = tabs.firstIndex(where: { $0 === columnTabs[row] }) {
            to = anchor
        } else if let last = columnTabs.last, let lastIndex = tabs.firstIndex(where: { $0 === last }) {
            to = lastIndex + 1
        } else {
            return false
        }
        guard to != from, to != from + 1 else { return false }
        state.moveNormalTabLocally(from: from, to: to)
        if case .group(let token) = kind, let bridge = ChromiumLauncher.sharedInstance().bridge {
            bridge.addTabsToGroup(withWindowId: Int64(state.windowId),
                                  tabIds: [NSNumber(value: Int64(tab.guid))], tokenHex: token)
        }
        return true
    }

    private func draggedTab(_ info: NSDraggingInfo) -> Tab? {
        guard let guidString = info.draggingPasteboard.string(forType: ForkTabManager.tabPasteboardType),
              let guid = Int(guidString) else { return nil }
        return state?.normalTabs.first { $0.guid == guid }
    }
}

/// Rows lay out flat: no selection painting of the table's own.
final class ForkTabManagerPlainRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {}
    override var isEmphasized: Bool { get { false } set {} }
}

/// The column's table: a click on a row acts at once, and dragging starts
/// from anywhere on the row.
final class ForkTabManagerTableView: NSTableView {
    weak var dropOwner: ForkTabManagerColumnView?

    override var acceptsFirstResponder: Bool { false }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        dropOwner?.clearDropHighlight()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        super.draggingEnded(sender)
        dropOwner?.clearDropHighlight()
    }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

// MARK: - Row

/// A tab, bookmark or folder: its icon and title, the window's active tab
/// lit as in the sidebar, and a close button on a tab under the pointer.
final class ForkTabManagerRowView: NSTableCellView {
    private let icon = NSImageView()
    /// The sidebar's folder icon, opening and shutting with the folder.
    private let folderIcon = BookmarkFolderIconView()
    private var themeObservation: AnyObject?
    private var theme: (theme: Theme, appearance: Appearance)?
    /// An unloaded tab's favicon: smaller, faded and grey, in a dashed ring,
    /// as in the sidebar (Settings: unloaded tab indicators).
    private var isAsleep = false
    private let asleepRing = CAShapeLayer()
    /// The tab's ⌘-number while ⌘ is held (`ForkTabNumbers`).
    private let numberLabel = ForkTabNumberLabel()
    private var numbersObserver: AnyCancellable?
    private let chevron = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private let background = NSView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false { didSet { updateBackground() } }
    private var isHighlighted = false
    private var isDropTarget = false
    private var isActiveTab = false
    private var depth = 0
    private var item: ForkTabManagerItem?
    private weak var state: BrowserState?
    private var cancellables = Set<AnyCancellable>()

    private static let activeShadow: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.15)
        shadow.shadowBlurRadius = 1
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        return shadow
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        background.wantsLayer = true
        background.layer?.cornerRadius = 7
        background.layer?.cornerCurve = .continuous
        icon.imageScaling = .scaleProportionallyUpOrDown
        chevron.imageScaling = .scaleProportionallyDown
        chevron.contentTintColor = .tertiaryLabelColor
        title.font = .systemFont(ofSize: 12.5)
        title.lineBreakMode = .byTruncatingTail
        title.cell?.usesSingleLineMode = true
        closeButton.isBordered = false
        closeButton.bezelStyle = .regularSquare
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription:
            NSLocalizedString("tabManager.row.close", value: "Close tab",
                comment: "Floating Tabs panel - accessibility label of the close button on a tab's row"))?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.isHidden = true
        folderIcon.isHidden = true
        asleepRing.fillColor = nil
        asleepRing.lineWidth = 1
        asleepRing.lineDashPattern = [3, 3]
        asleepRing.lineCap = .round
        asleepRing.isHidden = true
        for view in [background, chevron, icon, folderIcon, title, closeButton, numberLabel] { addSubview(view) }
        layer?.addSublayer(asleepRing)
        numbersObserver = NotificationCenter.default.publisher(for: ForkTabNumbers.changedNotification)
            .sink { [weak self] _ in self?.updateNumber() }
        themeObservation = subscribe { [weak self] theme, appearance in
            self?.theme = (theme, appearance)
            self?.renderFolderIcon()
        }
    }

    private func renderFolderIcon() {
        guard case .folder(let folder, _, let expanded) = item, let theme else { return }
        folderIcon.render(icon: BookmarkFolderIcon.resolve(folder.folderIconName), isExpanded: expanded,
                          usesStaticSnapshotIcon: false, theme: theme.theme, appearance: theme.appearance)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ item: ForkTabManagerItem, highlighted: Bool, state: BrowserState?) {
        self.item = item
        self.state = state
        isHighlighted = highlighted
        cancellables.removeAll()
        chevron.isHidden = true
        icon.isHidden = false
        folderIcon.isHidden = true
        icon.contentTintColor = nil
        setAsleep(false)
        switch item {
        case .tab(let tab):
            depth = 0
            isActiveTab = tab === state?.focusingTab
            tab.$title.combineLatest(tab.$url)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] title, url in
                    self?.title.stringValue = title.isEmpty ? (url ?? "") : title
                }
                .store(in: &cancellables)
            Publishers.CombineLatest3(tab.$isDiscarded, tab.$isUnloaded, TabFaviconPresentation.dimmingEnabledPublisher)
                .map { TabFaviconPresentation.isAsleep(isDiscarded: $0, isUnloaded: $1, dimmingEnabled: $2) }
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] asleep in self?.setAsleep(asleep) }
                .store(in: &cancellables)
            tab.$liveFaviconData
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak tab] data in
                    guard let self else { return }
                    if let data, let image = NSImage(data: data) {
                        self.icon.image = image
                    } else {
                        self.icon.setFavicon(for: tab?.url, configuration: FaviconConfiguration(cornerRadius: 3))
                    }
                }
                .store(in: &cancellables)
        case .bookmark(let bookmark, let depth):
            self.depth = depth
            isActiveTab = bookmark.isActive
            title.stringValue = bookmark.title.isEmpty ? (bookmark.url ?? "") : bookmark.title
            icon.setFavicon(for: bookmark.url, configuration: FaviconConfiguration(cornerRadius: 3))
        case .folder(let folder, let depth, _):
            self.depth = depth
            isActiveTab = false
            title.stringValue = folder.title
            icon.isHidden = true
            icon.image = nil
            folderIcon.isHidden = false
            renderFolderIcon()
        }
        title.font = .systemFont(ofSize: 12.5, weight: isActiveTab ? .medium : .regular)
        updateBackground()
        updateNumber()
        needsLayout = true
    }

    private func setAsleep(_ asleep: Bool) {
        guard asleep != isAsleep else { return }
        isAsleep = asleep
        icon.alphaValue = asleep ? TabFaviconPresentation.unloadedFaviconOpacity : 1
        icon.wantsLayer = true
        icon.layerUsesCoreImageFilters = true
        icon.contentFilters = asleep
            ? [CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: 0]) ?? CIFilter()]
            : []
        asleepRing.isHidden = !asleep
        updateRingColor()
        needsLayout = true
    }

    private func updateRingColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            asleepRing.strokeColor = NSColor.labelColor.withAlphaComponent(0.4).cgColor
        }
    }

    private var iconSlot: NSRect = .zero

    private func updateNumber() {
        let number: Int?
        switch item {
        case .tab(let tab)?: number = MainActor.assumeIsolated { ForkTabNumbers.shared.number(forTab: tab.guid) }
        case .bookmark(let bookmark, _)?: number = MainActor.assumeIsolated { ForkTabNumbers.shared.number(forBookmark: bookmark.guid) }
        default: number = nil
        }
        let shows = numberLabel.show(number, centeredOn: iconSlot)
        let isFolder: Bool = { if case .folder = item { return true }; return false }()
        icon.isHidden = shows || isFolder
        asleepRing.isHidden = shows || !isAsleep
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        let mid = bounds.height / 2
        var x: CGFloat = 8 + CGFloat(depth) * 14
        if !chevron.isHidden {
            chevron.frame = NSRect(x: x, y: mid - 5, width: 10, height: 10)
            x += 13
        }
        iconSlot = NSRect(x: x, y: mid - 8, width: 16, height: 16)
        let iconSize: CGFloat = isAsleep ? 12.8 : 16
        icon.frame = NSRect(x: iconSlot.midX - iconSize / 2, y: mid - iconSize / 2, width: iconSize, height: iconSize)
        if isAsleep {
            let ring = TabCornerBadgeMetrics.discardedOutlineSize(for: 16, cornerRadius: 3)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            asleepRing.frame = bounds
            asleepRing.path = CGPath(ellipseIn: NSRect(x: iconSlot.midX - ring / 2, y: mid - ring / 2,
                                                       width: ring, height: ring), transform: nil)
            CATransaction.commit()
        }
        if !numberLabel.isHidden { numberLabel.show(Int(numberLabel.stringValue), centeredOn: iconSlot) }
        folderIcon.frame = NSRect(x: x - 1, y: mid - 9, width: 18, height: 18)
        x += 24
        let closeWidth: CGFloat = closeButton.isHidden ? 0 : 22
        closeButton.frame = NSRect(x: bounds.width - 24, y: mid - 9, width: 18, height: 18)
        title.frame = NSRect(x: x, y: mid - 8, width: max(0, bounds.width - x - 6 - closeWidth), height: 16)
    }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        cancellables.removeAll()
    }

    private func updateBackground() {
        if case .tab = item {
            closeButton.isHidden = !isHovered
        } else {
            closeButton.isHidden = true
        }
        // The sidebar's own row fills, border and shadow.
        let color: NSColor
        if isDropTarget {
            color = NSColor(resource: .sidebarTabHovered)
        } else if isActiveTab {
            color = NSColor(resource: .sidebarTabSelected)
        } else if isHovered || isHighlighted {
            color = NSColor(resource: .sidebarTabHovered)
        } else {
            color = .clear
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            background.layer?.backgroundColor = color.cgColor
        }
        let isDark = theme?.appearance.isDark ?? (effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        let showsBorder = isActiveTab && !isDropTarget && isDark
        background.layer?.borderWidth = showsBorder ? 1 : 0
        background.layer?.borderColor = showsBorder ? NSColor.white.withAlphaComponent(0.2).cgColor : nil
        background.shadow = isActiveTab && !isDropTarget ? Self.activeShadow : nil
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
        updateRingColor()
    }

    /// Lit while a drag would land in this folder.
    func setDropTarget(_ target: Bool) {
        guard target != isDropTarget else { return }
        isDropTarget = target
        updateBackground()
    }

    @objc private func closeClicked() {
        guard case .tab(let tab) = item else { return }
        state?.closeTab(tab.guid)
    }
}

// MARK: - Divider

/// The rule between two columns, a little shorter than the columns and
/// fading at its ends, which drags to resize the column on its left.
final class ForkTabManagerDividerView: NSView {
    enum Phase { case began, changed, ended }
    var onDrag: ((_ delta: CGFloat, _ phase: Phase) -> Void)?

    private let line = CAGradientLayer()
    private var startX: CGFloat = 0
    private var isDragging = false { didSet { updateLine() } }
    private var isHovered = false { didSet { updateLine() } }
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(line)
        themeObservation = subscribe { [weak self] theme, appearance in
            self?.themedBorder = ThemedColor.border.resolve(theme: theme, appearance: appearance)
            self?.updateLine()
        }
        updateLine()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let inset = bounds.height * 0.07
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = NSRect(x: (bounds.width - 1) / 2, y: inset, width: 1, height: max(0, bounds.height - inset * 2))
        CATransaction.commit()
    }

    private var themeObservation: AnyObject?
    private var themedBorder: NSColor?

    private func updateLine() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base = (isDragging || isHovered) ? NSColor.controlAccentColor.withAlphaComponent(0.6)
                : (themedBorder ?? NSColor.separatorColor)
            line.colors = [NSColor.clear.cgColor, base.cgColor, base.cgColor, NSColor.clear.cgColor]
            line.locations = [0, 0.18, 0.82, 1]
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLine()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        startX = event.locationInWindow.x
        isDragging = true
        onDrag?(0, .began)
    }

    override func mouseDragged(with event: NSEvent) {
        onDrag?(event.locationInWindow.x - startX, .changed)
    }

    override func mouseUp(with event: NSEvent) {
        isDragging = false
        onDrag?(event.locationInWindow.x - startX, .ended)
    }

    override var mouseDownCanMoveWindow: Bool { false }
}
