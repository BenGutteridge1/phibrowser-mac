// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import SnapKit
import Combine
import SwiftUI

class BookmarkItemView: NSView {
    // MARK: - Constants
    let maxWidth: CGFloat = 160
    let cornerRadius: CGFloat = 8

    let horizontalPadding: CGFloat = 7
    let spacing: CGFloat = 4
    let faviconSize: CGFloat = 16

    // MARK: - Properties
    let bookmark: Bookmark
    private var cancellables = Set<AnyCancellable>()
    private var themeObservation: AnyObject?
    private var faviconLoadHandle: ProfileScopedFaviconLoadHandle?
    private var secondaryFaviconLoadHandle: ProfileScopedFaviconLoadHandle?
    // Reports the clicked bookmark to the container view.
    var onClick: ((Bookmark) -> Void)?
    /// Reports a change of width (a title arriving or changing), so the bar
    /// can size itself to its pills.
    var onWidthChange: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onWidthChange?()
    }

    // Tracks hover state for background updates.
    private var isHovered = false {
        didSet {
            updateAppearance()
        }
    }

    /// The top bar drops Space pins' titles when it is short of room; the
    /// pill then keeps its favicons alone.
    var showsTitle = true {
        didSet {
            guard showsTitle != oldValue else { return }
            titleLabel.isHidden = !showsTitle
            invalidateIntrinsicContentSize()
        }
    }

    /// The bookmark's tab is the one on screen: the pill wears the sidebar's
    /// selected-row plate.
    private var isActive = false {
        didSet { if isActive != oldValue { updateAppearance() } }
    }

    /// Folders only: the folder is open in the bar, its bookmarks beside it.
    var isFolderOpen = false {
        didSet {
            guard isFolderOpen != oldValue else { return }
            updateFolderIcon()
        }
    }

    /// The sidebar's folder icon (an AppKit view since Phi 2.19), in the
    /// Space's colours.
    private var folderIconView: BookmarkFolderIconView?
    private var folderIconThemeObservation: AnyObject?
    private var folderIconTheme: (theme: Theme, appearance: Appearance)?

    private func mountFolderIcon() {
        guard folderIconView == nil else { return }
        let iconView = BookmarkFolderIconView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: faviconImageView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: faviconImageView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: faviconSize),
            iconView.heightAnchor.constraint(equalToConstant: faviconSize),
        ])
        faviconImageView.isHidden = true
        folderIconView = iconView
        folderIconThemeObservation = subscribe { [weak self] theme, appearance in
            self?.folderIconTheme = (theme, appearance)
            self?.updateFolderIcon()
        }
    }

    private func updateFolderIcon() {
        guard let folderIconView, let folderIconTheme else { return }
        folderIconView.render(
            icon: BookmarkFolderIcon.resolve(bookmark.folderIconName),
            isExpanded: isFolderOpen,
            usesStaticSnapshotIcon: false,
            theme: folderIconTheme.theme,
            appearance: folderIconTheme.appearance
        )
    }

    /// Fork: the bookmark's ⌘-number in place of its favicon while ⌘ is
    /// held (`ForkTabNumbers`).
    private var forkNumberLabel: ForkTabNumberLabel?

    private func updateForkNumber() {
        let number = MainActor.assumeIsolated { ForkTabNumbers.shared.number(forBookmark: bookmark.guid) }
        if number == nil, forkNumberLabel == nil { return }
        let label = forkNumberLabel ?? {
            let label = ForkTabNumberLabel()
            addSubview(label)
            forkNumberLabel = label
            return label
        }()
        layoutSubtreeIfNeeded()
        let shows = label.show(number, centeredOn: faviconImageView.frame)
        faviconImageView.alphaValue = shows ? 0 : 1
        secondaryFaviconImageView.alphaValue = shows ? 0 : 1
    }

    /// Fork: lit while a tab dragged from the top bar's strip would drop
    /// into this folder.
    func forkSetDropHighlighted(_ highlighted: Bool) {
        wantsLayer = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
        layer?.borderWidth = highlighted ? 2 : 0
    }

    /// A dot under the favicon while the bookmark has a tab open.
    private lazy var openIndicator: NSView = {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 2
        view.isHidden = true
        return view
    }()

    // Drag gesture state.
    private var mouseDownPoint: CGPoint?
    private var isDragging = false
    private let dragThreshold: CGFloat = 5

    // MARK: - UI Components
    private lazy var faviconImageView: NSImageView = {
        let faviconImageView = NSImageView()
        faviconImageView.imageScaling = .scaleProportionallyUpOrDown
        faviconImageView.wantsLayer = true
        faviconImageView.layer?.cornerRadius = 4
        faviconImageView.layer?.cornerCurve = .continuous
        faviconImageView.layer?.masksToBounds = true
        return faviconImageView
    }()

    /// Second favicon shown only when the bookmark represents a split view
    /// (`bookmark.secondaryUrl` is set). Sits to the right of the primary
    /// favicon and mirrors its styling so the pair reads as a single icon
    /// composed of two halves.
    private lazy var secondaryFaviconImageView: NSImageView = {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.wantsLayer = true
        view.layer?.cornerRadius = 4
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.isHidden = true
        return view
    }()

    /// Favicons for a split bookmark's panes after the second. Zero width and
    /// no gap when unused, so other bookmarks lay out as before.
    private lazy var extraFaviconImageViews: [NSImageView] = (0..<(SplitGroup.maxPaneCount - 2)).map { _ in
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.wantsLayer = true
        view.layer?.cornerRadius = 4
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.isHidden = true
        return view
    }
    private var extraFaviconLeadingConstraints: [Constraint] = []
    private var extraFaviconLoadHandles: [ProfileScopedFaviconLoadHandle] = []

    private lazy var titleLabel: NSTextField = {
        let titleLabel = NSTextField(labelWithString: "")
        titleLabel.isEditable = false
        titleLabel.isBordered = false
        titleLabel.drawsBackground = false
        titleLabel.font = NSFont.systemFont(ofSize: 12)
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        return titleLabel
    }()

    // MARK: - Initialization
    init(bookmark: Bookmark) {
        self.bookmark = bookmark
        super.init(frame: .zero)
        setupUI()
        bindData()
        bindTheme()
        if !bookmark.isFolder {
            NotificationCenter.default.publisher(for: ForkTabNumbers.changedNotification)
                .sink { [weak self] _ in self?.updateForkNumber() }
                .store(in: &cancellables)
        }
        // Expose each bar item to UI testing as a button; the bookmark bar
        // otherwise has no stable query surface for the test reset to clear.
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier(BookmarkItemView.accessibilityIdentifier)
        setAccessibilityLabel(bookmark.title)
    }

    /// Identifier stamped on every bookmark-bar item.
    static let accessibilityIdentifier = "bookmarkBarItem"

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        faviconLoadHandle?.cancel()
        secondaryFaviconLoadHandle?.cancel()
        extraFaviconLoadHandles.forEach { $0.cancel() }
    }

    // MARK: - Data Binding
    private func bindData() {
        bookmark.$isActive
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in self?.isActive = active }
            .store(in: &cancellables)
        bookmark.$isOpened
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] opened in self?.openIndicator.isHidden = !opened }
            .store(in: &cancellables)
        if bookmark.isFolder {
            // The sidebar's folder icon, in the Space's colours, opening and
            // closing with the folder.
            mountFolderIcon()
            bookmark.$folderIconName
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.updateFolderIcon() }
                .store(in: &cancellables)
            bookmark.$title
                .receive(on: DispatchQueue.main)
                .sink { [weak self] title in
                    self?.titleLabel.stringValue = title
                    self?.invalidateIntrinsicContentSize()
                }
                .store(in: &cancellables)
            return
        }

        bookmark.$url
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] url in
                guard let self else { return }
                self.updateFavicon(bookmark: self.bookmark, pageUrl: url)
            }
            .store(in: &cancellables)

        bookmark.$liveFaviconData
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateFavicon(bookmark: self.bookmark, pageUrl: self.bookmark.url)
            }
            .store(in: &cancellables)

        bookmark.$cachedFaviconData
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateFavicon(bookmark: self.bookmark, pageUrl: self.bookmark.url)
            }
            .store(in: &cancellables)

        // The display title and the secondary favicon both depend on the
        // split-pair fields. CombineLatest keeps the title rendering and the
        // second favicon in sync no matter which side updates first.
        Publishers.CombineLatest4(bookmark.$title,
                                  bookmark.$secondaryUrl,
                                  bookmark.$secondaryTitle,
                                  bookmark.$url)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] primaryTitle, secondaryUrl, secondaryTitle, _ in
                guard let self else { return }
                self.applySplitState(bookmark: self.bookmark,
                                     primaryTitle: primaryTitle,
                                     secondaryUrl: secondaryUrl,
                                     secondaryTitle: secondaryTitle)
            }
            .store(in: &cancellables)

        // A Split Bookmark's second icon lives in the Profile's favicon
        // database, not on the row. The favicon backfill hands its answer for
        // that page to the repository, which names the page (see
        // `FaviconBackfill`): resolve the second icon again when it is ours.
        ProfileScopedFaviconRepository.shared.iconStored
            .receive(on: DispatchQueue.main)
            .sink { [weak self] stored in
                guard let self,
                      let secondaryUrl = self.bookmark.secondaryUrl, !secondaryUrl.isEmpty,
                      stored.profileId == self.bookmark.profileId,
                      stored.pageURLString == secondaryUrl else { return }
                self.loadSecondaryFavicon(bookmark: self.bookmark, pageUrl: secondaryUrl)
            }
            .store(in: &cancellables)

        // The row's stored icon changing — a visit, or the backfill writing
        // the first page's — is a cue too: the second may have reached the
        // database meanwhile. The value replayed on subscription is dropped —
        // the split state above loads it.
        bookmark.$cachedFaviconData
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self,
                      let secondaryUrl = self.bookmark.secondaryUrl, !secondaryUrl.isEmpty else { return }
                self.loadSecondaryFavicon(bookmark: self.bookmark, pageUrl: secondaryUrl)
            }
            .store(in: &cancellables)
    }

    /// True while the bound bookmark is a split-view bookmark. Drives both
    /// the visibility of the secondary favicon and its zero-width collapse so
    /// non-split bookmarks lay out as before.
    private var isShowingSecondaryFavicon = false

    private func updateFavicon(bookmark: Bookmark, pageUrl: String?) {
        faviconLoadHandle?.cancel()
        faviconLoadHandle = nil

        faviconLoadHandle = BookmarkFaviconLoader.loadPrimaryFavicon(for: bookmark,
                                                                     pageURLString: pageUrl) { [weak self] image in
            self?.faviconImageView.image = image
        }
    }

    /// Joins both pane names into a single bookmark-bar label and toggles the
    /// secondary favicon. Falls back to the secondary URL's host when no
    /// explicit secondary title is stored (e.g. legacy split bookmarks saved
    /// before the title field existed).
    private func applySplitState(bookmark: Bookmark,
                                 primaryTitle: String,
                                 secondaryUrl: String?,
                                 secondaryTitle: String?) {
        guard let secondaryUrl, !secondaryUrl.isEmpty else {
            // Plain single-URL bookmark.
            setSecondaryFavicon(visible: false)
            applyExtraPanes(bookmark: bookmark, panes: [])
            secondaryFaviconLoadHandle?.cancel()
            secondaryFaviconLoadHandle = nil
            secondaryFaviconImageView.image = nil
            titleLabel.stringValue = primaryTitle
            invalidateIntrinsicContentSize()
            return
        }
        setSecondaryFavicon(visible: true)
        loadSecondaryFavicon(bookmark: bookmark, pageUrl: secondaryUrl)
        applyExtraPanes(bookmark: bookmark, panes: bookmark.splitExtraPanes)
        let resolvedSecondary = Self.displayName(forSecondaryTitle: secondaryTitle, url: secondaryUrl)
        let extraNames = bookmark.splitExtraPanes
            .map { Self.displayName(forSecondaryTitle: $0.title, url: $0.url) }
        // "•" separates the pane names so the bookmark bar makes the split
        // nature visible without taking much extra width.
        titleLabel.stringValue = ([primaryTitle, resolvedSecondary] + extraNames)
            .filter { !$0.isEmpty }
            .joined(separator: " • ")
        invalidateIntrinsicContentSize()
    }

    /// Collapses the secondary favicon to zero width when hidden so non-split
    /// bookmarks don't carry the visual gap reserved for the second icon.
    /// `NSView.isHidden` alone does not affect Auto Layout participation.
    private func setSecondaryFavicon(visible: Bool) {
        guard isShowingSecondaryFavicon != visible else {
            secondaryFaviconImageView.isHidden = !visible
            return
        }
        isShowingSecondaryFavicon = visible
        secondaryFaviconImageView.isHidden = !visible
        secondaryFaviconImageView.snp.updateConstraints { make in
            make.leading.equalTo(faviconImageView.snp.trailing).offset(visible ? 2 : 0)
            make.width.equalTo(visible ? self.faviconSize : 0)
        }
    }

    private func applyExtraPanes(bookmark: Bookmark, panes: [SplitBookmarkExtraPane]) {
        extraFaviconLoadHandles.forEach { $0.cancel() }
        extraFaviconLoadHandles = []
        for (index, view) in extraFaviconImageViews.enumerated() {
            let isUsed = index < panes.count
            view.isHidden = !isUsed
            view.snp.updateConstraints { make in
                make.width.equalTo(isUsed ? self.faviconSize : 0)
            }
            if index < extraFaviconLeadingConstraints.count {
                extraFaviconLeadingConstraints[index].update(offset: isUsed ? 2 : 0)
            }
            guard isUsed else {
                view.image = nil
                continue
            }
            let handle = BookmarkFaviconLoader.loadFavicon(profileId: bookmark.profileId,
                                                           pageURLString: panes[index].url) { [weak view] result in
                view?.image = result.image
            }
            if let handle { extraFaviconLoadHandles.append(handle) }
        }
    }

    private func loadSecondaryFavicon(bookmark: Bookmark, pageUrl: String) {
        secondaryFaviconLoadHandle?.cancel()
        secondaryFaviconLoadHandle = nil
        secondaryFaviconLoadHandle = BookmarkFaviconLoader.loadFavicon(profileId: bookmark.profileId,
                                                                       pageURLString: pageUrl) { [weak self] result in
            self?.secondaryFaviconImageView.image = result.image
        }
    }

    /// Returns the best display label for the secondary pane: the stored title
    /// if present, otherwise the URL's host with any leading `www.` stripped.
    private static func displayName(forSecondaryTitle title: String?, url: String) -> String {
        if let title, !title.isEmpty { return title }
        guard let parsed = URL(string: url), let host = parsed.host else { return "" }
        if host.hasPrefix("www."), host.count > 4 {
            return String(host.dropFirst(4))
        }
        return host
    }
    
    private func bindTheme() {
        themeObservation = subscribe { [weak self] _, _ in
            self?.updateAppearance()
        }
    }

    /// The top bar's control surfaces (stronger than the sidebar's, which
    /// barely show on the bar's glass): a resting wash, a stronger one under
    /// the pointer, and the selected-row plate for the bookmark on screen.
    private func updateAppearance() {
        let color: NSColor = isActive ? .sidebarTabSelected
            : (isHovered ? .topBarControlFillHovered : .topBarControlFill)
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            layer?.backgroundColor = color.cgColor
            openIndicator.layer?.backgroundColor = NSColor.secondaryLabelColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    // MARK: - Setup
    private func setupUI() {
        self.wantsLayer = true
        self.layer?.cornerRadius = self.cornerRadius
        self.layer?.masksToBounds = true

        addSubview(faviconImageView)
        addSubview(secondaryFaviconImageView)
        extraFaviconImageViews.forEach { addSubview($0) }
        addSubview(titleLabel)
        addSubview(openIndicator)
        openIndicator.snp.makeConstraints { make in
            make.centerX.equalTo(faviconImageView)
            make.bottom.equalToSuperview().offset(-2)
            make.width.height.equalTo(4)
        }

        faviconImageView.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(self.horizontalPadding)
            make.centerY.equalToSuperview()
            make.width.height.equalTo(self.faviconSize)
        }

        // Sits 2pt after the primary favicon when visible, the eye-spacing
        // used by the edit-dialog SplitFaviconView. Starts with no width and
        // no gap, so a non-split pill lays out exactly as `width(showingTitle:)`
        // measures it; `setSecondaryFavicon` adds both for a split.
        secondaryFaviconImageView.snp.makeConstraints { make in
            make.leading.equalTo(faviconImageView.snp.trailing).offset(0)
            make.centerY.equalToSuperview()
            make.height.equalTo(self.faviconSize)
            make.width.equalTo(0)
        }

        var rightmostFavicon: NSImageView = secondaryFaviconImageView
        for view in extraFaviconImageViews {
            let previous = rightmostFavicon
            view.snp.makeConstraints { make in
                extraFaviconLeadingConstraints.append(
                    make.leading.equalTo(previous.snp.trailing).offset(0).constraint
                )
                make.centerY.equalToSuperview()
                make.height.equalTo(self.faviconSize)
                make.width.equalTo(0)
            }
            rightmostFavicon = view
        }

        titleLabel.snp.makeConstraints { make in
            // Anchor to whichever favicon ends up rightmost. Hidden views
            // still participate in Auto Layout, so this constraint correctly
            // tracks the secondary favicon when it's the visible right edge
            // and collapses back when the secondary is hidden via the
            // intrinsic-size update below.
            make.leading.equalTo(rightmostFavicon.snp.trailing).offset(self.spacing)
            make.trailing.equalToSuperview().offset(-1 * self.horizontalPadding).priority(.high)
            make.centerY.equalToSuperview()
        }

        self.snp.makeConstraints { make in
            make.width.lessThanOrEqualTo(self.maxWidth)
        }
    }

    // MARK: - Actions
    @objc private func handleClick() {
        onClick?(bookmark)
    }

    // MARK: - NSView Overrides
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        let trackingArea = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(trackingArea)
    }

    /// Called as the pointer comes and goes: the bar grows a compressed
    /// folder under the pointer to its titled width.
    var onHoverChange: ((Bool) -> Void)?

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onHoverChange?(false)
    }

    // MARK: - Window drag

    /// The pill takes every click inside it: its favicon, title and folder
    /// icon are decoration. In the top bar the pill sits in titlebar space,
    /// where AppKit asks the view it hit-tests whether a press there moves
    /// the window, and a double press on a view that says yes zooms it
    /// (`TabItemView` precedent). AppKit only honours a `false` from a view
    /// that responds to mouse events, which takes `acceptsFirstResponder`.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        isDragging = false
    }

    override func mouseUp(with event: NSEvent) {
        if !isDragging {
            let location = convert(event.locationInWindow, from: nil)
            if self.bounds.contains(location) {
                self.handleClick()
            }
        }
        mouseDownPoint = nil
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startPoint = mouseDownPoint else { return }

        if !isDragging {
            let currentPoint = convert(event.locationInWindow, from: nil)
            let dx = abs(currentPoint.x - startPoint.x)
            let dy = abs(currentPoint.y - startPoint.y)
            if dx > dragThreshold || dy > dragThreshold {
                isDragging = true
                startDraggingSession(with: event)
            }
        }
    }

    private func startDraggingSession(with event: NSEvent) {
        let pbItem = NSPasteboardItem()
        pbItem.setString(bookmark.guid, forType: .phiBookmark)

        let draggingItem = NSDraggingItem(pasteboardWriter: pbItem)
        let bounds = self.bounds
        if let bitmap = self.bitmapImageRepForCachingDisplay(in: bounds) {
            self.cacheDisplay(in: bounds, to: bitmap)
            let image = NSImage(size: bounds.size)
            image.addRepresentation(bitmap)
            draggingItem.setDraggingFrame(bounds, contents: image)
        }
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        bookmark.makeContextMenu(on: menu, source: .bookmarkBar)
        return menu.items.isEmpty ? nil : menu
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: width(showingTitle: showsTitle), height: NSView.noIntrinsicMetric)
    }

    /// The pill's width with or without its title, without changing it.
    func width(showingTitle: Bool) -> CGFloat {
        let titleWidth = titleLabel.intrinsicContentSize.width
        // Secondary favicon adds 2pt gap + 16pt icon when it's visible.
        let secondaryFaviconWidth: CGFloat = isShowingSecondaryFavicon ? (2 + self.faviconSize) : 0
        // Each further pane's favicon adds the same.
        let extraFaviconsWidth = CGFloat(extraFaviconImageViews.filter { !$0.isHidden }.count) * (2 + self.faviconSize)
        let titleRun = showingTitle ? self.spacing + titleWidth : 0
        let totalWidth = self.horizontalPadding + self.faviconSize + secondaryFaviconWidth + extraFaviconsWidth + titleRun + self.horizontalPadding
        return min(totalWidth, maxWidth)
    }
}

extension BookmarkItemView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return [.move]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        mouseDownPoint = nil
        isDragging = false
    }
}
