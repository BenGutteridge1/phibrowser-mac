// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import Cocoa
import Combine
import SnapKit

class OmniBoxViewController: NSViewController {
    private let viewModel: OmniBoxViewModel
    private var cancellables = Set<AnyCancellable>()
    
    weak var actionDelegate: OmniBoxActionDelegate?
    
    // Published property for content size changes
    @Published var contentSize: NSSize = NSSize(width: boxWidth, height: 57)
    static let boxWidth = 680.0
    // MARK: - UI Components
    
    private lazy var backgroundContainer: NSView = {
        let view = NSView()
        view.wantsLayer = true
        view.phiLayer?.setBackgroundColor(.forkOmniboxBackground)
        view.layer?.cornerRadius = 14
        view.layer?.cornerCurve = .continuous
        view.layer?.borderWidth = 1
        view.phiLayer?.borderColor = NSColor.black.withAlphaComponent(0.2).cgColor <> NSColor.white.withAlphaComponent(0.2).cgColor
        view.clipsToBounds = true
        return view
    }()
    
    private lazy var shadow: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = .omniboxShadow
        shadow.shadowOffset = NSSize(width: 0, height: -20)
        shadow.shadowBlurRadius = 50
        return shadow
    }()
    
    private lazy var inputeAreaContainer: NSView = {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        return view
    }()
    
    private lazy var separatorView: NSView = {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.wantsLayer = true
        view.phiLayer?.setBackgroundColor(.separator)
        return view
    }()
    
    private lazy var iconImageView: NSImageView = {
        let imageView = NSImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: NSLocalizedString("addressBar.searchIcon.initialAccessibilityLabel", value: "Search", comment: "Address bar - Initial accessibility description for the search icon"))
        imageView.imageScaling = .scaleProportionallyDown
        imageView.contentTintColor = NSColor.secondaryLabelColor
        return imageView
    }()
    
    private lazy var textField: OmniBoxTextField = {
        let field = OmniBoxTextField()
        field.translatesAutoresizingMaskIntoConstraints = false
        field.omniBoxDelegate = self
        return field
    }()
    
    private lazy var suggestionView: OmniBoxSuggestionView = {
        let view = OmniBoxSuggestionView()
        view.showsSwitchToTabHint = showsSwitchToTabHint
        view.translatesAutoresizingMaskIntoConstraints = false
        view.delegate = self
        view.isHidden = true
        view.wantsLayer = true
        return view
    }()

    /// Fork: the docked bar (`setDocked`): input at the bottom, results
    /// above it nearest-first, a history button beside it.
    private(set) var isDocked = false
    /// Room the docked layout keeps to the box's right for the button.
    static let dockedAccessoryWidth: CGFloat = dockedInputHeight + 8
    private lazy var historyButton: ForkOmniboxHistoryButton = {
        let button = ForkOmniboxHistoryButton()
        button.isHidden = true
        button.onToggle = { [weak self] in self?.toggleSkipsHistory() }
        return button
    }()

    private let searchEngineBadge = NSView()
    private let searchEngineLabel = NSTextField(labelWithString: "")
    private let keywordHintLabel = NSTextField(labelWithString: "")
    
    private var suggestionViewHeightConstraint: NSLayoutConstraint?
    
    private let centredBaseHeight: CGFloat = 57
    /// Fork: docked, a slim pill with compact rows in a card of their own
    /// above it, `dockedGap` apart.
    static let dockedInputHeight: CGFloat = 36
    private let dockedGap: CGFloat = 6
    /// Docked to the window's top: results drop below the bar in their
    /// usual order. At the bottom they stack upward, nearest-first.
    private var dockedAtTop = false
    private var listRunsUpward: Bool { isDocked && !dockedAtTop }
    private var baseHeight: CGFloat { isDocked ? Self.dockedInputHeight : centredBaseHeight }
    private var suggestionRowHeight: CGFloat { isDocked ? 30 : 44 }
    private let maxVisibleSuggestions: Int = 5
    private var maxSuggestionHeight: CGFloat {
        isDocked ? CGFloat(maxVisibleSuggestions) * suggestionRowHeight
            + OmniBoxSuggestionView.topPadding + OmniBoxSuggestionView.bottomPadding + 4 : 226
    }
    
    var openningFromCurrenTab: Bool { viewModel.opennedFromCurrentTab }
    var showsSwitchToTabHintForTesting: Bool { showsSwitchToTabHint }
    var switchToTabAddsSplitForTesting: Bool { suggestionView.switchToTabAddsSplit }
    
    private weak var browserState: BrowserState?
    private let showsSwitchToTabHint: Bool
    // MARK: - Initialization
    init(viewModel: OmniBoxViewModel, state: BrowserState?) {
        self.viewModel = viewModel
        showsSwitchToTabHint = state?.isKioskWindow != true
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // MARK: - Lifecycle
    
    override func loadView() {
        // The box is frame-sized by its host. Give its required input-row
        // constraints room before the first attachment/layout pass.
        view = NSView(frame: NSRect(origin: .zero, size: contentSize))
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        view.clipsToBounds = true
        view.wantsLayer = true
        view.shadow = shadow
        setupViews()
        setupBindings()
        
        viewModel.delegate = actionDelegate
    }
    
    override func viewDidAppear() {
        super.viewDidAppear()
        
        if let window = view.window {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowDidResize),
                name: NSWindow.didResizeNotification,
                object: window
            )
        }
    }
    
    override func viewDidDisappear() {
        super.viewDidDisappear()
        viewModel.reset()
        NotificationCenter.default.removeObserver(self)
        browserState?.stopAutoCompletion()
    }
    
    // MARK: - Setup
    
    private func setupViews() {
        view.addSubview(backgroundContainer)
        
        backgroundContainer.addSubview(inputeAreaContainer)
        inputeAreaContainer.addSubview(iconImageView)
        inputeAreaContainer.addSubview(textField)
        inputeAreaContainer.addSubview(searchEngineBadge)
        searchEngineBadge.addSubview(searchEngineLabel)
        inputeAreaContainer.addSubview(keywordHintLabel)
        searchEngineBadge.wantsLayer = true
        searchEngineBadge.clipsToBounds = false
        searchEngineBadge.layer?.cornerRadius = 12
        searchEngineBadge.layer?.shadowOffset = .zero
        searchEngineBadge.layer?.shadowRadius = 7
        searchEngineBadge.layer?.shadowOpacity = 0.2
        searchEngineLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        searchEngineLabel.textColor = .white
        searchEngineLabel.lineBreakMode = .byTruncatingTail
        searchEngineLabel.maximumNumberOfLines = 1
        keywordHintLabel.font = .systemFont(ofSize: 11)
        keywordHintLabel.textColor = .secondaryLabelColor
        keywordHintLabel.lineBreakMode = .byTruncatingTail
        searchEngineBadge.isHidden = true
        keywordHintLabel.isHidden = true
        backgroundContainer.addSubview(suggestionView)
        backgroundContainer.addSubview(separatorView)
        view.addSubview(historyButton)
        setupConstraints()
    }
    
    private func setupConstraints() {
        layoutForDocking()
        iconConstraints()
    }

    /// The box's frame of rows: input on top and results below, or docked,
    /// results above an input at the bottom with the history button beside.
    private func layoutForDocking() {
        backgroundContainer.snp.remakeConstraints { make in
            make.leading.top.bottom.equalToSuperview()
            make.trailing.equalToSuperview().offset(isDocked ? -Self.dockedAccessoryWidth : 0)
        }

        inputeAreaContainer.snp.remakeConstraints { make in
            if listRunsUpward {
                make.bottom.leading.trailing.equalToSuperview()
            } else {
                make.top.leading.trailing.equalToSuperview()
            }
            make.height.equalTo(baseHeight)
            // High, not required: the natural width sizes the freestanding
            // Cmd+L panel (which frames this view at `contentSize`), but the
            // native NTP embeds the box in surfaces narrower than 680 — a
            // splitview pane — and frames it to fit (see
            // `NewTabViewController.updateContentLayout`). There the required
            // leading/trailing pins must win and compress the box instead of
            // fighting the frame.
            make.width.equalTo(Self.boxWidth).priority(.high)
        }

        suggestionView.snp.remakeConstraints { make in
            if listRunsUpward {
                make.bottom.equalTo(inputeAreaContainer.snp.top).offset(-dockedGap)
            } else {
                make.top.equalTo(inputeAreaContainer.snp.bottom).offset(isDocked ? dockedGap : 0)
            }
            make.leading.trailing.equalTo(inputeAreaContainer)
        }

        separatorView.snp.remakeConstraints { make in
            if isDocked {
                make.bottom.equalTo(inputeAreaContainer.snp.top)
            } else {
                make.top.equalTo(inputeAreaContainer.snp.bottom)
            }
            make.leading.trailing.equalToSuperview().inset(18)
            make.height.equalTo(1)
        }

        historyButton.snp.remakeConstraints { make in
            make.trailing.equalToSuperview()
            make.width.height.equalTo(Self.dockedInputHeight)
            make.centerY.equalTo(inputeAreaContainer)
        }
    }

    private func iconConstraints() {
        iconImageView.snp.makeConstraints { make in
            make.leading.equalToSuperview().offset(16)
            make.centerY.equalToSuperview()
            make.width.height.equalTo(16)
        }
        
        textField.snp.makeConstraints { make in
            make.leading.equalTo(iconImageView.snp.trailing).offset(8)
            make.trailing.equalToSuperview().offset(-12)
            make.centerY.equalTo(iconImageView)
        }

        searchEngineBadge.snp.makeConstraints { make in
            make.leading.equalTo(iconImageView.snp.trailing).offset(8)
            make.centerY.equalTo(iconImageView)
            make.height.equalTo(24)
            make.width.lessThanOrEqualTo(160)
        }
        searchEngineLabel.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview().inset(10)
            make.centerY.equalToSuperview()
        }
        keywordHintLabel.snp.makeConstraints { make in
            make.trailing.equalToSuperview().inset(12)
            make.centerY.equalTo(iconImageView)
            make.width.lessThanOrEqualTo(200)
        }
        
        suggestionViewHeightConstraint = suggestionView.heightAnchor.constraint(equalToConstant: 0)
        suggestionViewHeightConstraint?.isActive = true
    }

    /// Switches between the centred box and the docked bar. Called before
    /// each opening; the history button starts off every time.
    func setDocked(_ docked: Bool, atTop: Bool = false) {
        viewModel.skipsHistory = false
        historyButton.isOn = false
        historyButton.isHidden = !docked
        textField.placeholderFontSize = docked ? 13 : 16
        applyPlaceholder()
        sizeSearchEngineBadge(docked: docked)
        guard docked != isDocked || (docked && atTop != dockedAtTop) else {
            // The shape may have changed in Settings since the last opening.
            if docked { styleSurfaces() }
            return
        }
        isDocked = docked
        dockedAtTop = docked && atTop
        suggestionView.isReversed = listRunsUpward
        suggestionView.rowHeight = suggestionRowHeight
        separatorView.isHidden = docked
        styleSurfaces()
        layoutForDocking()
        updateSuggestionViewHeight(for: viewModel.state.suggestions.count)
        view.needsLayout = true
    }

    /// The site-search badge scales with the bar it sits in: the docked bar
    /// is shorter and its text smaller than the centred box's, and the badge
    /// takes the bar's shape (rounded or pill).
    private func sizeSearchEngineBadge(docked: Bool) {
        let height: CGFloat = docked ? 20 : 24
        searchEngineLabel.font = .systemFont(ofSize: docked ? 12 : 13, weight: .semibold)
        searchEngineBadge.layer?.cornerRadius = docked && ForkSettings.omniboxDockShape == .rounded ? 6 : height / 2
        searchEngineBadge.layer?.cornerCurve = .continuous
        searchEngineBadge.layer?.shadowRadius = docked ? 4 : 7
        searchEngineBadge.snp.updateConstraints { make in
            make.height.equalTo(height)
        }
        searchEngineLabel.snp.updateConstraints { make in
            make.leading.trailing.equalToSuperview().inset(docked ? 8 : 10)
        }
    }

    /// Centred, one box holds input and results. Docked, the box is only a
    /// frame, and the pill and the results card are surfaces of their own.
    private func styleSurfaces() {
        func surface(_ view: NSView, radius: CGFloat) {
            view.wantsLayer = true
            view.phiLayer?.setBackgroundColor(.forkOmniboxBackground)
            view.layer?.cornerRadius = radius
            view.layer?.cornerCurve = .continuous
            view.layer?.borderWidth = 1
            view.phiLayer?.borderColor = NSColor.black.withAlphaComponent(0.2).cgColor <> NSColor.white.withAlphaComponent(0.2).cgColor
            view.layer?.masksToBounds = true
        }
        func plain(_ view: NSView) {
            view.phiLayer?.setBackgroundColor(.custom(.clear))
            view.layer?.borderWidth = 0
            view.layer?.cornerRadius = 0
        }
        if isDocked {
            plain(backgroundContainer)
            backgroundContainer.clipsToBounds = false
            surface(inputeAreaContainer, radius: ForkSettings.omniboxDockShape.cornerRadius(forHeight: Self.dockedInputHeight))
            surface(suggestionView, radius: 14)
        } else {
            surface(backgroundContainer, radius: 14)
            backgroundContainer.clipsToBounds = true
            plain(inputeAreaContainer)
            plain(suggestionView)
        }
    }

    private func toggleSkipsHistory() {
        viewModel.skipsHistory.toggle()
        historyButton.isOn = viewModel.skipsHistory
        applyPlaceholder()
        focusTextField()
    }

    /// Docked, an empty results card takes no room and draws nothing.
    private func updateCorners() {
        guard isDocked else { return }
        let showingResults = !suggestionView.isHidden && (suggestionViewHeightConstraint?.constant ?? 0) > 0
        suggestionView.layer?.borderWidth = showingResults ? 1 : 0
    }

    private func applyPlaceholder() {
        textField.updateSearchPlaceholder(engineName: viewModel.selectedSearchEngine?.name,
                                          isChoosingSplitPane: viewModel.isChoosingSplitPane)
        guard viewModel.skipsHistory, viewModel.selectedSearchEngine == nil else { return }
        textField.textFiled.placeholderAttributedString = NSAttributedString(
            string: "Search without saving to history",
            attributes: [.foregroundColor: NSColor.placeholderTextColor,
                         .font: NSFont.systemFont(ofSize: textField.placeholderFontSize)])
    }
    
    private func setupBindings() {
        viewModel.$selectedSearchEngine.combineLatest(
            viewModel.$keywordSearchHint,
            viewModel.state.$selectedIndex.combineLatest(viewModel.state.$suggestions),
            viewModel.$isSearchEngineSpaceShortcutEnabled
        )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] engine, hint, _, _ in
                self?.updateKeywordSearchUI(engine: engine, hint: hint)
            }
            .store(in: &cancellables)
        viewModel.state.$inputText
            .sink { [weak self] text in
                if self?.textField.stringValue != text {
                    self?.textField.updateDisplayText(text)
                }
            }
            .store(in: &cancellables)
        
        viewModel.state.$selectedIndex
            .combineLatest(viewModel.$canUseTemporaryText.removeDuplicates())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] selectedIndex, canUseTemporaryText in
                self?.updateSelectIndex(selectedIndex, canUseTempString: canUseTemporaryText)
            }
            .store(in: &cancellables)
        
        viewModel.state.$suggestions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] suggestions in
                guard let self else { return }
                self.updateSuggestions(suggestions)
            }
            .store(in: &cancellables)
        
        viewModel.state.$suggestions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] suggestions in
                self?.updateSuggestionViewHeight(for: suggestions.count)
            }
            .store(in: &cancellables)
        
        viewModel.state.$isShowingSuggestions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isShowing in
                self?.suggestionView.isHidden = !isShowing
                self?.updateCorners()
                if isShowing {
                    let count = self?.viewModel.state.suggestions.count ?? 0
                    self?.logOpenTrace(stage: "suggestions-visible", details: "count=\(count)", once: true)
                }
            }
            .store(in: &cancellables)
    }
    
    func requestAtonce(source: OmniBoxSearchRequestSource = .manualRefresh) {
        if viewModel.state.inputText.isEmpty {
            contentSize = { contentSize }()
        } else {
            viewModel.performSearchAtonce(source: source)
        }
    }
    
    // MARK: - Public Methods

    func prepareForPresentation() {
        viewModel.beginV2Presentation()
        viewModel.refreshSearchEngineSpaceShortcut()
        suggestionView.switchToTabAddsSplit = viewModel.isChoosingSplitPane
        textField.updateSearchPlaceholder(engineName: viewModel.selectedSearchEngine?.name,
                                          isChoosingSplitPane: viewModel.isChoosingSplitPane)
    }

    func handleKeywordSearchSpaceKeyDown(_ event: NSEvent) -> Bool {
        guard event.keyCode == 49, event.characters == " ",
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let window = textField.window, event.window === window,
              let editor = textField.textFiled.currentEditor() as? NSTextView,
              window.firstResponder === editor,
              !editor.hasMarkedText(),
              editor.selectedRange.length == 0,
              editor.selectedRange.location == (editor.string as NSString).length,
              viewModel.acceptKeywordSearchWithSpace() else { return false }
        textField.updateDisplayText(viewModel.state.inputText)
        textField.selectToEnd()
        return true
    }
    
    /// Routes submissions to `handler` instead of this window (see
    /// `OmniBoxViewModel.submissionURLHandler`); nil restores normal opens.
    /// A handed-off submission never switches to an open tab, so the hint
    /// that promises it is hidden meanwhile.
    func setSubmissionURLHandler(_ handler: ((String) -> Void)?) {
        viewModel.submissionURLHandler = handler
        suggestionView.showsSwitchToTabHint = showsSwitchToTabHint && handler == nil
    }

    var isHandingOffSubmissions: Bool { viewModel.submissionURLHandler != nil }
    var showsSwitchToTabHintInSuggestionsForTesting: Bool { suggestionView.showsSwitchToTabHint }

    func setActionDelegate(_ delegate: OmniBoxActionDelegate) {
        self.actionDelegate = delegate
        viewModel.delegate = delegate
    }
    
    func focusTextField() {
        view.layoutSubtreeIfNeeded()
        view.window?.makeFirstResponder(textField)
    }
    
    // MARK: - Fork: unsent drafts

    /// Fork: text typed and left without submitting (Escape, a click
    /// elsewhere, a tab switch, the shortcut again) comes back when the box
    /// next opens the same way: one draft for a new search (⌘T), one for
    /// editing a page's address (⌘L), kept for that page. Submitting and ⌘W
    /// drop it.
    private var newSearchDraft: String?
    private var addressDraft: (tabId: Int, text: String)?
    private var draftSessionOpen = false
    private var draftSessionFromAddressBar = false
    /// What the box opened with (a page's address), which isn't a draft.
    private var draftSessionOpeningText = ""
    private var submittedSinceDraftChange = false

    /// Puts back the draft for this kind of opening, after any prefill.
    /// Returns whether it did.
    func restoreDraft(fromAddressBar: Bool) -> Bool {
        draftSessionOpen = true
        draftSessionFromAddressBar = fromAddressBar
        submittedSinceDraftChange = false
        draftSessionOpeningText = viewModel.state.inputText
        guard !viewModel.isChoosingSplitPane, viewModel.selectedSearchEngine == nil else { return false }
        let draft = fromAddressBar
            ? addressDraft.flatMap { $0.tabId == viewModel.currentTab?.guid ? $0.text : nil }
            : newSearchDraft
        guard let draft else { return false }
        viewModel.updateInputText(draft, suppressAutoComplete: true)
        return true
    }

    /// Keeps or drops the draft as the box closes.
    func storeDraft(discarding: Bool) {
        guard draftSessionOpen else { return }
        draftSessionOpen = false
        guard !viewModel.isChoosingSplitPane else { return }
        let text = viewModel.state.inputText
        let keeps = !discarding && !submittedSinceDraftChange && viewModel.selectedSearchEngine == nil
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text != draftSessionOpeningText
        if draftSessionFromAddressBar {
            addressDraft = keeps ? viewModel.currentTab.map { ($0.guid, text) } : nil
        } else {
            newSearchDraft = keeps ? text : nil
        }
    }

    /// A restored draft is continued, not replaced: the caret goes after it.
    func placeCaretAtEnd() {
        textField.selectToEnd()
    }

    func reset() {
        viewModel.skipsHistory = false
        historyButton.isOn = false
        viewModel.reset()
    }

    func endV2Presentation() {
        viewModel.endV2Presentation()
    }

    func updateStatus(with tab: Tab) {
        viewModel.updateStatus(with: tab)
    }

    func updateStatusForGroupOverview() {
        viewModel.updateStatusForGroupOverview()
    }

    func setCurrentTabForNavigation(_ tab: Tab?) {
        viewModel.setCurrentTab(tab)
    }

    func beginOpenTrace(trigger: String, addressViewPresent: Bool) {
        viewModel.beginOpenTrace(trigger: trigger, addressViewPresent: addressViewPresent)
    }

    func logOpenTrace(stage: String, details: String? = nil, once: Bool = false) {
        viewModel.logOpenTrace(stage: stage, details: details, once: once)
    }

    func updateStatus(with tab: Tab, suppressAutomaticSearch: Bool) {
        viewModel.updateStatus(with: tab, suppressAutomaticSearch: suppressAutomaticSearch)
    }

    func confirmSelection(commandKeyPressed: Bool = false) {
        submittedSinceDraftChange = true
        viewModel.handleEnterPressed(commandKeyPressed: commandKeyPressed)
    }
    
    // MARK: - Private Methods

    private func updateKeywordSearchUI(engine: OmniBoxKeywordSearchEngine?, hint: OmniBoxKeywordSearchEngine?) {
        applyPlaceholder()
        if engine != nil {
            iconImageView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        }
        searchEngineLabel.stringValue = engine?.name ?? ""
        let accent = engine?.accentColor ?? .themeColor
        searchEngineBadge.phiLayer?.setBackgroundColor(accent)
        searchEngineBadge.phiLayer?.shadowColor = accent.cgColorMapperOptional
        searchEngineBadge.isHidden = engine == nil
        keywordHintLabel.stringValue = hint.map {
            if viewModel.canAcceptKeywordSearchWithSpace {
                return String(format: NSLocalizedString("addressBar.keywordSearch.tabOrSpaceHint", value: "Tab or Space to search %@", comment: "Address bar - Hint shown when Tab or Space can select the highlighted search engine; %@ is the engine name"), $0.name)
            }
            return String(format: NSLocalizedString("addressBar.keywordSearch.tabHint", value: "Tab to search %@", comment: "Address bar - Hint to press Tab to search with the named search engine"), $0.name)
        } ?? ""
        keywordHintLabel.isHidden = hint == nil || engine != nil
        textField.snp.remakeConstraints { make in
            make.leading.equalTo(engine == nil ? iconImageView.snp.trailing : searchEngineBadge.snp.trailing).offset(8)
            if !keywordHintLabel.isHidden {
                make.trailing.equalTo(keywordHintLabel.snp.leading).offset(-8)
            } else {
                make.trailing.equalToSuperview().inset(12)
            }
            make.centerY.equalTo(iconImageView)
        }
    }
    
    private func updateSuggestions(_ suggestions: [OmniBoxSuggestion]) {
        suggestionView.updateSuggestions(suggestions, selectedIndex: viewModel.state.selectedIndex, dataSourceChanged: true)
    }
    
    private func updateSelectIndex(_ selectedIndex: Int, canUseTempString: Bool = false) {
        guard viewModel.selectedSearchEngine == nil else { return }
        let suggestions = viewModel.state.suggestions
        suggestionView.updateSuggestions(suggestions, selectedIndex: selectedIndex, dataSourceChanged: false)
        if selectedIndex >= 0, selectedIndex < suggestions.count {
            let suggestion = suggestions[selectedIndex]
            AppLogDebug("Auto-completed: \(suggestion)")
            var canUseTempString = canUseTempString
            if selectedIndex == 0, suggestion.allowedToBeDefault {
                canUseTempString = false
            }
            textField.updateSelection(inlineCompletString: suggestion.inlineCompletionString,
                                      fillString: suggestion.fillIntoEdit,
                                      canUseTempString: canUseTempString,
                                      inlineCompletionEnabled: !viewModel.preventInlineCompletion && viewModel.keywordSearchHint == nil)
            
            OmniSuggestionIconProvier.updateImage(for: iconImageView,
                                                  with: suggestion,
                                                  defaultImage:  NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: NSLocalizedString("addressBar.searchIcon.suggestionFallbackAccessibilityLabel", value: "Search", comment: "Address bar - Accessibility description for the fallback search icon shown with suggestions")))
        } else {
            iconImageView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")
        }
    }
    
    @objc private func windowDidResize() {
        suggestionView.needsUpdateConstraints = true
    }
    
    // MARK: - Dynamic Height Management
    
    private func updateSuggestionViewHeight(for suggestionCount: Int) {
        let newHeight = calculateSuggestionViewHeight(for: suggestionCount)
        
        suggestionViewHeightConstraint?.constant = newHeight
        updateCorners()
        notifyContentSizeChange()
    }
    
    private func calculateSuggestionViewHeight(for suggestionCount: Int) -> CGFloat {
        if suggestionCount == 0 {
            return 0
        } else if suggestionCount <= maxVisibleSuggestions {
            return CGFloat(suggestionCount) * suggestionRowHeight + OmniBoxSuggestionView.topPadding + OmniBoxSuggestionView.bottomPadding
        } else {
            return maxSuggestionHeight
        }
    }
    
    private func notifyContentSizeChange() {
        let results = suggestionViewHeightConstraint?.constant ?? 0
        let totalHeight = baseHeight + results + (isDocked && results > 0 ? dockedGap : 0)
        let newContentSize = NSSize(width: Self.boxWidth, height: totalHeight)
        
        if contentSize != newContentSize {
            contentSize = newContentSize
        }
    }
    
    func getContentSize() -> NSSize {
        let totalHeight = baseHeight + (suggestionViewHeightConstraint?.constant ?? 0) + 1
        return NSSize(width: Self.boxWidth, height: totalHeight)
    }
}

// MARK: - OmniBoxTextFieldDelegate

extension OmniBoxViewController: OmniBoxTextFieldDelegate {
    func omniBoxTextFieldDidReceiveTabEvent(_ textField: OmniBoxTextField) -> Bool {
        guard viewModel.acceptKeywordSearch() else { return false }
        textField.updateDisplayText(viewModel.state.inputText)
        textField.selectToEnd()
        return true
    }

    func omniBoxTextFieldDidReceiveEmptyBackspaceEvent(_ textField: OmniBoxTextField) -> Bool {
        guard viewModel.exitKeywordSearchIfEmpty() else { return false }
        textField.updateDisplayText(viewModel.state.inputText)
        textField.selectToEnd()
        return true
    }

    // Docked, the list runs bottom-up from the input, so up goes on down it.
    func omniBoxTextFieldDidReceiveMoveDownEvent(_ textField: OmniBoxTextField) -> Bool {
        if listRunsUpward { viewModel.selectPreviousSuggestion() } else { viewModel.selectNextSuggestion() }
        return true
    }
    
    func omniBoxTextFieldDidReceiveMoveUpEvent(_ textField: OmniBoxTextField) -> Bool {
        if listRunsUpward { viewModel.selectNextSuggestion() } else { viewModel.selectPreviousSuggestion() }
        return true
    }
    
    func omniBoxTextFieldDidReceiveEnterEvent(_ textField: OmniBoxTextField, commandKeyPressed: Bool) -> Bool {
        submittedSinceDraftChange = true
        viewModel.handleEnterPressed(commandKeyPressed: commandKeyPressed)
        return true
    }

    func omniBoxTextFieldDidReceiveLiteralEnterEvent(_ textField: OmniBoxTextField, typedText: String) -> Bool {
        submittedSinceDraftChange = true
        return viewModel.searchTypedText(typedText)
    }
    
    
    func omniBoxTextFieldDidChange(_ textField: OmniBoxTextField, suppressAutoComplete: Bool) {
        submittedSinceDraftChange = false
        viewModel.updateInputText(textField.stringValue, suppressAutoComplete: suppressAutoComplete)
    }
    
    func omniBoxTextFieldDidBeginEditing(_ textField: OmniBoxTextField) {
        viewModel.setFocused(true)
    }
    
    func omniBoxTextFieldDidEndEditing(_ textField: OmniBoxTextField) {
        viewModel.setFocused(false)
    }
}

// MARK: - OmniBoxSuggestionViewDelegate

extension OmniBoxViewController: OmniBoxSuggestionViewDelegate {
    func suggestionView(_ suggestionView: OmniBoxSuggestionView, didClickSuggestion suggestion: OmniBoxSuggestion, at index: Int) {
        submittedSinceDraftChange = true
        viewModel.clickSuggestionAtIndex(index)
    }
    
    func suggestionView(_ suggestionView: OmniBoxSuggestionView, didDeleteSuggestion suggestion: OmniBoxSuggestion, at index: Int) {
        viewModel.deleteSuggestion(at: index)
    }
}


/// Fork: the docked bar's round "don't save to history" toggle.
final class ForkOmniboxHistoryButton: NSView {
    var onToggle: (() -> Void)?
    var isOn = false { didSet { updateLook() } }
    private let icon = NSImageView()
    private var themeObservation: AnyObject?
    private var theme: (theme: Theme, appearance: Appearance)?
    private var isHovered = false { didSet { updateLook() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.borderWidth = 1
        icon.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "Don't save to history")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        icon.imageScaling = .scaleNone
        addSubview(icon)
        themeObservation = subscribe { [weak self] theme, appearance in
            self?.theme = (theme, appearance)
            self?.updateLook()
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel("Don't save to history")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        icon.frame = bounds
        // A circle whatever the bar's shape.
        layer?.cornerRadius = bounds.height / 2
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onToggle?()
    }
    override func accessibilityPerformPress() -> Bool { onToggle?(); return true }
    override func accessibilityValue() -> Any? { isOn }

    private func updateLook() {
        let resolve: (ThemedColor) -> NSColor = { color in
            self.theme.map { color.resolve(theme: $0.theme, appearance: $0.appearance) } ?? color.resolve(in: self)
        }
        let isDark = theme?.appearance.isDark ?? (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        if isOn {
            let fill = resolve(.themeColor)
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = fill.cgColor
            let rgb = fill.usingColorSpace(.sRGB) ?? fill
            let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
            icon.contentTintColor = luminance > 0.6 ? NSColor.black.withAlphaComponent(0.85) : .white
        } else {
            let base = resolve(.forkOmniboxBackground)
            layer?.backgroundColor = (isHovered ? base.blended(withFraction: 0.08, of: isDark ? .white : .black) ?? base : base).cgColor
            layer?.borderColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.2).cgColor
            icon.contentTintColor = .secondaryLabelColor
        }
        toolTip = isOn ? "History is off for this search" : "Don't save this search to history"
    }
}
