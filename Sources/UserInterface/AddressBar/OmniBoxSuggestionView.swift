// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import Cocoa
import Kingfisher
protocol OmniBoxSuggestionViewDelegate: AnyObject {
    func suggestionView(_ suggestionView: OmniBoxSuggestionView, didClickSuggestion suggestion: OmniBoxSuggestion, at index: Int)
    func suggestionView(_ suggestionView: OmniBoxSuggestionView, didDeleteSuggestion suggestion: OmniBoxSuggestion, at index: Int)
}

class OmniBoxSuggestionView: NSView {
    weak var delegate: OmniBoxSuggestionViewDelegate?
    var showsSwitchToTabHint = true
    var switchToTabAddsSplit = false
    /// Fork: rows drawn bottom-up, the first suggestion nearest the input
    /// below them (the docked bar). Indices given and reported stay the
    /// suggestions' own.
    /// Fork: the docked bar's rows are more compact.
    var rowHeight: CGFloat = 44 {
        didSet { if rowHeight != oldValue { tableView.reloadData() } }
    }
    var isReversed = false {
        didSet { if isReversed != oldValue { tableView.reloadData() } }
    }
    /// The table row showing suggestion `index`, and back: the same mapping
    /// either way.
    private func row(_ index: Int) -> Int {
        guard isReversed, index >= 0, index < suggestions.count else { return index }
        return suggestions.count - 1 - index
    }
    static let topPadding: CGFloat = 2
    static let bottomPadding: CGFloat = 4
    private var suggestions: [OmniBoxSuggestion] = []
    private var selectedIndex: Int = -1
    private var isProgrammaticSelection = false
    private lazy var scrollView: NSScrollView = {
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.backgroundColor = NSColor.clear
        scrollView.drawsBackground = false
        return scrollView
    }()
    
    private lazy var tableView: NSTableView = {
        let table = NSTableView()
        table.translatesAutoresizingMaskIntoConstraints = false
        table.headerView = nil
        table.intercellSpacing = NSSize.zero
        table.selectionHighlightStyle = .none
        table.backgroundColor = NSColor.clear
        table.gridStyleMask = []
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.rowSizeStyle = .custom
        table.style = .fullWidth
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(handleRowClick(_:))
        
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("suggestion"))
        column.width = 100
        table.addTableColumn(column)
        
        return table
    }()
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }
    
    private func setupViews() {
        wantsLayer = true
        
        addSubview(scrollView)
        scrollView.documentView = tableView
        
        scrollView.snp.makeConstraints { make in
            make.leading.equalToSuperview()
            make.trailing.equalToSuperview()
            make.top.equalToSuperview().offset(Self.topPadding)
            // The suggestion area collapses to zero when empty. Its padding
            // must yield instead of requiring a negative scroll-view height.
            make.bottom.equalToSuperview().offset(-Self.bottomPadding).priority(.high)
            make.height.greaterThanOrEqualTo(0)
        }
    }
    
    func updateSuggestions(_ suggestions: [OmniBoxSuggestion], selectedIndex: Int = -1, dataSourceChanged: Bool) {
        self.suggestions = suggestions
        self.selectedIndex = selectedIndex
        
        func applySelection(_ index: Int) {
            if selectedIndex >= 0 && selectedIndex < self.suggestions.count {
                let oldSelection = tableView.selectedRow
                let selectedRow = row(selectedIndex)
                self.isProgrammaticSelection = true
                self.tableView.selectRowIndexes(IndexSet(integer: selectedRow), byExtendingSelection: false)
                self.tableView.scrollRowToVisible(selectedRow)
                self.isProgrammaticSelection = false
                if oldSelection != selectedRow {
                    var rowsToReload = IndexSet()
                    if oldSelection >= 0 { rowsToReload.insert(oldSelection) }
                    if selectedRow >= 0 { rowsToReload.insert(selectedRow) }
                    if !rowsToReload.isEmpty {
                        tableView.reloadData(forRowIndexes: rowsToReload, columnIndexes: IndexSet(integer: 0))
                    }
                }
            } else {
                self.tableView.deselectAll(nil)
            }
        }
        if dataSourceChanged {
            tableView.reloadData()
            applySelection(selectedIndex)
        } else {
            applySelection(selectedIndex)
        }
    }
    
    @objc private func handleRowClick(_ sender: Any?) {
        let clicked = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard clicked >= 0, clicked < suggestions.count else { return }
        let index = row(clicked)
        let suggestion = suggestions[index]
        delegate?.suggestionView(self, didClickSuggestion: suggestion, at: index)
    }
}

// MARK: - NSTableViewDataSource

extension OmniBoxSuggestionView: NSTableViewDataSource {
    func numberOfRows(in tableView: NSTableView) -> Int {
        return suggestions.count
    }
}

// MARK: - NSTableViewDelegate
extension OmniBoxSuggestionView: NSTableViewDelegate {
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < suggestions.count else { return nil }
        let index = self.row(row)
        let cellView = OmniBoxSuggestionCellView(
            suggestion: suggestions[index],
            index: index,
            showsSwitchToTabHint: showsSwitchToTabHint,
            switchToTabAddsSplit: switchToTabAddsSplit
        )
        cellView.configure(with: suggestions[index], index: index)
        cellView.delegate = self
        
        return cellView
    }
    
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        return InsetTableRowView(insets: .init(top: 2, left: 6, bottom: 2, right: 6))
    }
    
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        return rowHeight
    }
    
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        return true
    }
}

// MARK: - OmniBoxSuggestionCellViewDelegate

extension OmniBoxSuggestionView: OmniBoxSuggestionCellViewDelegate {
    func suggestionCellView(_ cellView: OmniBoxSuggestionCellView, didClick suggestion: OmniBoxSuggestion, at index: Int) {
        delegate?.suggestionView(self, didClickSuggestion: suggestion, at: index)
    }
    
    func suggestionCellView(_ cellView: OmniBoxSuggestionCellView, didRequestDelete suggestion: OmniBoxSuggestion, at index: Int) {
        delegate?.suggestionView(self, didDeleteSuggestion: suggestion, at: index)
    }
}
