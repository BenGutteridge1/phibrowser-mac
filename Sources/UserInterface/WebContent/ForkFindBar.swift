// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import Combine

/// Fork: find in page as a capsule at the top right of the page (query,
/// "2/12", previous, next, close) with a map of the matches along the page's
/// right edge; clicking a tick jumps to that match. It replaces Chromium's
/// find bar on web pages. The search itself runs as a script in the page
/// (`ForkFindEngine`); pages it can't reach, such as PDFs and internal pages,
/// keep Chromium's own find bar.
@MainActor
final class ForkFindBarController: NSObject, NSTextFieldDelegate {
    private static var controllers: [ObjectIdentifier: ForkFindBarController] = [:]

    /// Handles Find, Find Next and Find Previous for `window`. Returns false
    /// to leave the command to Chromium.
    static func handle(_ command: CommandWrapper, in window: NSWindow) -> Bool {
        guard let windowController = SpaceSessionControllersManager.shared.findControllerWith(window: window) else {
            return false
        }
        let key = ObjectIdentifier(window)
        let existing = controllers[key]
        switch command {
        case .IDC_FIND:
            // The Find key closes the bar when it's open.
            if let existing, existing.isShown {
                existing.hide(focusPage: true)
                return true
            }
            guard let tab = windowController.browserState.focusingTab, ForkFindEngine.canSearch(tab) else {
                return false
            }
            let controller = existing ?? ForkFindBarController(windowController: windowController, window: window)
            controllers[key] = controller
            controller.show()
            return true
        case .IDC_FIND_NEXT, .IDC_FIND_PREVIOUS:
            guard let existing, existing.isShown else { return false }
            existing.step(command == .IDC_FIND_NEXT ? 1 : -1)
            return true
        default:
            return false
        }
    }

    private weak var windowController: SpaceSessionController?
    private weak var window: NSWindow?
    private let bar = ForkFindBarView()
    private let map = ForkFindMatchMapView()
    private let engine = ForkFindEngine()
    private var observers: [AnyCancellable] = []
    private var frameObservers: [NSObjectProtocol] = []
    private weak var pageView: NSView?
    private weak var tab: Tab?
    private var searchDebounce: DispatchWorkItem?
    private var reloadDebounce: DispatchWorkItem?
    private(set) var isShown = false

    private init(windowController: SpaceSessionController, window: NSWindow) {
        self.windowController = windowController
        self.window = window
        super.init()
        bar.field.delegate = self
        bar.onPrevious = { [weak self] in self?.step(-1) }
        bar.onNext = { [weak self] in self?.step(1) }
        bar.onClose = { [weak self] in self?.hide(focusPage: true) }
        map.onSelect = { [weak self] index in self?.go(to: index) }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hide(focusPage: false)
                Self.controllers[ObjectIdentifier(window)] = nil
            }
        }
    }

    private var container: WebContentContainerViewController? {
        guard !(windowController is KioskBrowserWindowController) else { return nil }
        return windowController?.mainSplitViewController.webContentContainerViewController
    }

    private var kioskContent: KioskBrowserContentViewController? {
        (windowController as? KioskBrowserWindowController)?.contentViewController as? KioskBrowserContentViewController
    }

    /// The view the bar and map sit in. A Kiosk's page area drops every view
    /// but the page when the tab changes, so there they sit one level up.
    private var hostView: NSView? { kioskContent?.view ?? container?.view }

    private var currentPageView: NSView? { kioskContent?.pageAreaView ?? container?.currentPageView }

    private func focusPage() {
        if let kioskContent { kioskContent.focusPage() } else { container?.focusWebContent() }
    }

    // MARK: Showing

    private func show() {
        guard let hostView, let window else { return }
        if !isShown {
            isShown = true
            // Set before mounting: views bind their theme as they enter the window.
            let themeSource = windowController?.overlayThemeSource
            bar.subtreeThemeSource = themeSource
            map.subtreeThemeSource = themeSource
            hostView.addSubview(map)
            hostView.addSubview(bar)
            observeState()
            attach(to: windowController?.browserState.focusingTab)
            bar.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                bar.animator().alphaValue = 1
            }
        }
        layoutOverlays()
        focusField(in: window)
        if !bar.field.stringValue.isEmpty { search(immediately: true) }
    }

    /// Chromium hands focus back to the page after the key that opened the
    /// bar has been handled, so focus the field once that's done, and again
    /// shortly after in case the page took it back late.
    private func focusField(in window: NSWindow) {
        // The window a command arrives with can be Chromium's, not the one
        // on screen that holds the bar: focus the bar's own window.
        let focus = { [weak self, weak window] in
            guard let self, self.isShown, let window = self.bar.window ?? window else { return }
            if !window.isKeyWindow, window.isVisible, NSApp.isActive { window.makeKey() }
            if window.firstResponder !== self.bar.field.currentEditor() {
                window.makeFirstResponder(self.bar.field)
                self.bar.field.currentEditor()?.selectAll(nil)
            }
        }
        focus()
        DispatchQueue.main.async(execute: focus)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: focus)
    }

    private func hide(focusPage: Bool) {
        guard isShown else { return }
        isShown = false
        observers.removeAll()
        tabObserver = nil
        frameObservers.forEach(NotificationCenter.default.removeObserver)
        frameObservers.removeAll()
        searchDebounce?.cancel()
        reloadDebounce?.cancel()
        if let tab { engine.clear(in: tab) }
        engine.close()
        tab = nil
        bar.removeFromSuperview()
        map.removeFromSuperview()
        map.update(marks: [], current: nil)
        bar.showResult(count: 0, current: 0, query: "")
        if focusPage { self.focusPage() }
    }

    private func observeState() {
        guard let state = windowController?.browserState else { return }
        state.$focusingTab
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tab in
                guard let self, tab?.guid != self.tab?.guid else { return }
                if let old = self.tab { self.engine.clear(in: old) }
                guard let tab, ForkFindEngine.canSearch(tab) else {
                    self.hide(focusPage: false)
                    return
                }
                self.attach(to: tab)
                // The new page's view mounts after the focus change.
                DispatchQueue.main.async { self.layoutOverlays() }
                self.search(immediately: true)
            }
            .store(in: &observers)
    }

    private func attach(to tab: Tab?) {
        self.tab = tab
        reloadDebounce?.cancel()
        tabObserver = tab?.$url
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.pageChanged() }
        watchFrames()
    }

    private var tabObserver: AnyCancellable?

    /// A navigation drops the page's script and its highlights: search the
    /// new page once it has had a moment to render.
    private func pageChanged() {
        map.update(marks: [], current: nil)
        reloadDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isShown else { return }
            if let tab = self.tab, !ForkFindEngine.canSearch(tab) {
                self.hide(focusPage: false)
                return
            }
            self.search(immediately: true)
        }
        reloadDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    private func watchFrames() {
        frameObservers.forEach(NotificationCenter.default.removeObserver)
        frameObservers.removeAll()
        guard let hostView else { return }
        pageView = currentPageView
        for view in [hostView, pageView].compactMap({ $0 }) {
            view.postsFrameChangedNotifications = true
            frameObservers.append(NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: view, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.layoutOverlays() }
            })
        }
    }

    private func layoutOverlays() {
        guard isShown, let host = hostView else { return }
        if pageView == nil || pageView !== currentPageView { watchFrames() }
        let page: NSRect = {
            guard let pageView, pageView.window != nil else { return host.bounds }
            return host.convert(pageView.bounds, from: pageView)
        }()
        let size = bar.fittingSize
        let inset: CGFloat = 12
        // `host` isn't flipped: the top of the page is its maxY.
        bar.frame = NSRect(x: page.maxX - size.width - inset - ForkFindMatchMapView.width,
                           y: page.maxY - size.height - inset,
                           width: size.width, height: size.height)
        map.frame = NSRect(x: page.maxX - ForkFindMatchMapView.width, y: page.minY,
                           width: ForkFindMatchMapView.width, height: page.height)
    }

    // MARK: Searching

    func controlTextDidChange(_ obj: Notification) {
        search(immediately: false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let backwards = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            step(backwards ? -1 : 1)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide(focusPage: true)
            return true
        default:
            return false
        }
    }

    private func search(immediately: Bool) {
        searchDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.run(.search) }
        searchDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (immediately ? 0 : 0.12), execute: work)
    }

    private func step(_ delta: Int) {
        searchDebounce?.cancel()
        run(.step(delta))
    }

    private func go(to index: Int) {
        run(.go(index))
    }

    private func run(_ operation: ForkFindEngine.Operation) {
        guard isShown, let tab else { return }
        let query = bar.field.stringValue
        if query.isEmpty {
            engine.clear(in: tab)
            bar.showResult(count: 0, current: 0, query: "")
            map.update(marks: [], current: nil)
            return
        }
        let colors = ForkFindEngine.Colors(resolving: bar)
        engine.run(operation, query: query, colors: colors, in: tab) { [weak self] result in
            guard let self, self.isShown, self.tab === tab, self.bar.field.stringValue == query else { return }
            guard let result else {
                self.bar.showUnavailable()
                self.map.update(marks: [], current: nil)
                return
            }
            self.bar.showResult(count: result.count, current: result.current, query: query, capped: result.capped)
            if let marks = result.marks {
                self.map.update(marks: marks, current: result.current - 1)
            } else {
                self.map.setCurrent(result.current - 1)
            }
        }
    }
}

// MARK: - Engine

/// Runs the search as a script in the page over the app's in-process
/// DevTools connection. Highlights use the CSS Custom Highlight API, so the
/// page's DOM is never changed.
@MainActor
final class ForkFindEngine {
    enum Operation {
        case search
        case step(Int)
        case go(Int)
    }

    struct Result {
        var count: Int
        /// 1-based; 0 when there are no matches.
        var current: Int
        var capped: Bool
        /// Each mark: its position down the page (0...1) and the index of the
        /// first match there. Nil when the matches didn't change.
        var marks: [(fraction: CGFloat, index: Int)]?
    }

    struct Colors {
        var all: String
        var current: String
        var ink: String

        init(resolving view: NSView) {
            let theme = ThemedColor.themeColor.resolve(in: view).usingColorSpace(.sRGB) ?? .systemBlue
            func css(_ color: NSColor, _ alpha: CGFloat) -> String {
                "rgba(\(Int(color.redComponent * 255)),\(Int(color.greenComponent * 255)),\(Int(color.blueComponent * 255)),\(alpha))"
            }
            all = css(theme, 0.32)
            current = css(theme, 1)
            let luminance = 0.2126 * theme.redComponent + 0.7152 * theme.greenComponent + 0.0722 * theme.blueComponent
            ink = luminance > 0.6 ? "#111" : "#fff"
        }
    }

    static func canSearch(_ tab: Tab) -> Bool {
        guard tab.webContentWrapper?.devToolsTargetId != nil,
              let url = tab.url.flatMap(URL.init(string:)),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "file"].contains(scheme) else { return false }
        return url.pathExtension.lowercased() != "pdf"
    }

    private var session: AppDevToolsPageSession?
    private var sessionTarget: String?
    private var tail: Task<Void, Never>?
    private var generation = 0

    func run(_ operation: Operation, query: String, colors: Colors, in tab: Tab,
             completion: @escaping (Result?) -> Void) {
        generation += 1
        let mine = generation
        let call: String = {
            let q = Self.jsonString(query)
            switch operation {
            case .search: return "api.search(\(q))"
            case .step(let delta): return "api.step(\(q), \(delta))"
            case .go(let index): return "api.go(\(q), \(index))"
            }
        }()
        let expression = """
        (() => { \(Self.script)
        const api = window.__phiFind;
        api.colors(\(Self.jsonString(colors.all)), \(Self.jsonString(colors.current)), \(Self.jsonString(colors.ink)));
        return \(call); })()
        """
        let isSearch: Bool = { if case .search = operation { return true } else { return false } }()
        enqueue { [weak self] in
            guard let self else { return }
            // Typing queues a search per key; only the latest one runs.
            if isSearch, mine != self.generation { return }
            let value = await self.evaluate(expression, in: tab)
            completion(value.flatMap(Self.result(from:)))
        }
    }

    func clear(in tab: Tab) {
        enqueue { [weak self] in
            _ = await self?.evaluate("window.__phiFind && window.__phiFind.clear()", in: tab)
        }
    }

    func close() {
        enqueue { [weak self] in
            self?.session?.close()
            self?.session = nil
            self?.sessionTarget = nil
        }
    }

    private func enqueue(_ step: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await step()
        }
    }

    private func evaluate(_ expression: String, in tab: Tab) async -> Any? {
        guard let targetId = tab.webContentWrapper?.devToolsTargetId else { return nil }
        for attempt in 0..<2 {
            if session == nil || sessionTarget != targetId {
                session?.close()
                session = try? await AppDevToolsPageSession.open(targetId: targetId, timeout: 3)
                sessionTarget = session == nil ? nil : targetId
            }
            guard let session else { return nil }
            do {
                let reply = try await session.command("Runtime.evaluate", params: [
                    "expression": expression, "returnByValue": true, "silent": true
                ], timeout: 5)
                return (reply["result"] as? [String: Any])?["value"]
            } catch {
                // A navigation can end the connection: reopen once.
                self.session?.close()
                self.session = nil
                if attempt == 1 { return nil }
            }
        }
        return nil
    }

    private static func result(from value: Any) -> Result? {
        guard let dict = value as? [String: Any],
              let count = dict["count"] as? Int,
              let current = dict["current"] as? Int else { return nil }
        let marks = (dict["marks"] as? [[Any]]).map { list in
            list.compactMap { pair -> (fraction: CGFloat, index: Int)? in
                guard pair.count == 2, let f = pair[0] as? Double, let i = pair[1] as? Int else { return nil }
                return (CGFloat(f), i)
            }
        }
        return Result(count: count, current: current, capped: dict["capped"] as? Bool ?? false, marks: marks)
    }

    private static func jsonString(_ string: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [string]),
              let array = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }

    /// Installs `window.__phiFind` once per document.
    private static let script = #"""
    if (!window.__phiFind) {
      const MAX = 2000;
      const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'TEXTAREA', 'OPTION']);
      const api = { q: null, matches: [], current: -1, sheet: null, css: '' };
      const isBlock = (el, cache) => {
        let b = cache.get(el);
        if (b === undefined) {
          const d = getComputedStyle(el).display;
          b = !(d === 'inline' || d === 'contents' || d.startsWith('inline'));
          cache.set(el, b);
        }
        return b;
      };
      const collect = () => {
        const nodes = []; let text = ''; let lastBlock = null;
        const vis = new Map(), blocks = new Map();
        const root = document.body || document.documentElement;
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        let n;
        while ((n = walker.nextNode())) {
          const p = n.parentElement;
          if (!p || SKIP.has(p.tagName) || !n.data.length) continue;
          let v = vis.get(p);
          if (v === undefined) {
            v = p.checkVisibility ? p.checkVisibility({ visibilityProperty: true }) : p.getClientRects().length > 0;
            vis.set(p, v);
          }
          if (!v) continue;
          let b = p;
          while (b && b !== root && !isBlock(b, blocks)) b = b.parentElement;
          if (lastBlock && b !== lastBlock) text += '\n';
          lastBlock = b;
          nodes.push({ node: n, start: text.length });
          text += n.data;
        }
        return { nodes, text };
      };
      const locate = (nodes, offset, isEnd) => {
        const key = isEnd ? offset - 1 : offset;
        let lo = 0, hi = nodes.length - 1;
        while (lo < hi) {
          const mid = (lo + hi + 1) >> 1;
          if (nodes[mid].start <= key) lo = mid; else hi = mid - 1;
        }
        const e = nodes[lo];
        return [e.node, Math.max(0, Math.min(offset - e.start, e.node.data.length))];
      };
      const docHeight = () => Math.max(document.documentElement.scrollHeight,
        document.body ? document.body.scrollHeight : 0, innerHeight, 1);
      api.colors = (all, cur, ink) => {
        const css = `::highlight(phi-find){background-color:${all};}` +
          `::highlight(phi-find-current){background-color:${cur};color:${ink};}`;
        if (!api.sheet) {
          api.sheet = new CSSStyleSheet();
          document.adoptedStyleSheets = [...document.adoptedStyleSheets, api.sheet];
        }
        if (css !== api.css) { api.sheet.replaceSync(css); api.css = css; }
      };
      api.paint = () => {
        if (!window.CSS || !CSS.highlights) return;
        CSS.highlights.set('phi-find', new Highlight(...api.matches.filter((_, i) => i !== api.current)));
        const cur = new Highlight();
        if (api.current >= 0) cur.add(api.matches[api.current]);
        cur.priority = 1;
        CSS.highlights.set('phi-find-current', cur);
      };
      api.reveal = () => {
        const r = api.matches[api.current];
        if (!r) return;
        let b = r.getBoundingClientRect();
        const off = b.top < 0 || b.bottom > innerHeight || b.left < 0 || b.right > innerWidth;
        if (!off) return;
        const el = r.startContainer.parentElement;
        if (el) el.scrollIntoView({ block: 'nearest', inline: 'nearest' });
        b = r.getBoundingClientRect();
        if (b.top < innerHeight * 0.15 || b.bottom > innerHeight * 0.85) {
          window.scrollBy({ top: b.top - innerHeight / 2, behavior: 'instant' });
        }
      };
      api.marks = () => {
        const h = docHeight(), seen = new Map();
        api.matches.forEach((r, i) => {
          const b = r.getBoundingClientRect();
          const f = Math.min(1, Math.max(0, (b.top + scrollY) / h));
          const k = Math.round(f * 500);
          if (!seen.has(k)) seen.set(k, [f, i]);
        });
        return [...seen.values()];
      };
      api.result = (withMarks) => ({
        count: api.matches.length, current: api.current + 1,
        capped: api.matches.length >= MAX, marks: withMarks ? api.marks() : null
      });
      api.clear = () => {
        if (window.CSS && CSS.highlights) { CSS.highlights.delete('phi-find'); CSS.highlights.delete('phi-find-current'); }
        api.matches = []; api.current = -1; api.q = null;
        return api.result(true);
      };
      api.search = (q) => {
        const prev = api.matches[api.current];
        const anchor = prev && prev.startContainer.isConnected ? prev.getBoundingClientRect().top : 0;
        api.clear();
        api.q = q;
        const pattern = q.trim().replace(/[.*+?^${}()|[\]\\]/g, '\\$&').replace(/\s+/g, '\\s+');
        if (!pattern) return api.result(true);
        const { nodes, text } = collect();
        if (!nodes.length) return api.result(true);
        const re = new RegExp(pattern, 'gi');
        let m;
        while ((m = re.exec(text)) && api.matches.length < MAX) {
          if (!m[0].length) { re.lastIndex++; continue; }
          const [sn, so] = locate(nodes, m.index, false);
          const [en, eo] = locate(nodes, m.index + m[0].length, true);
          const r = document.createRange();
          try { r.setStart(sn, so); r.setEnd(en, eo); } catch (e) { continue; }
          api.matches.push(r);
        }
        if (api.matches.length) {
          api.current = 0;
          for (let i = 0; i < api.matches.length; i++) {
            if (api.matches[i].getBoundingClientRect().top >= anchor - 1) { api.current = i; break; }
          }
        }
        api.paint(); api.reveal();
        return api.result(true);
      };
      const stale = (q) => q !== api.q || !api.matches.length ||
        !(api.matches[api.current] && api.matches[api.current].startContainer.isConnected);
      api.step = (q, d) => {
        if (stale(q)) return api.search(q);
        api.current = (api.current + d + api.matches.length) % api.matches.length;
        api.paint(); api.reveal();
        return api.result(false);
      };
      api.go = (q, i) => {
        if (stale(q)) return api.search(q);
        if (i >= 0 && i < api.matches.length) { api.current = i; api.paint(); api.reveal(); }
        return api.result(false);
      };
      window.__phiFind = api;
    }
    """#
}

// MARK: - Capsule

@MainActor
final class ForkFindBarView: NSView {
    let field = NSTextField()
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onClose: (() -> Void)?

    private let icon = NSImageView()
    private let countLabel = NSTextField(labelWithString: "")
    private let divider = NSView()
    private lazy var previousButton = makeButton("chevron.up", tip: "Previous match (⇧↩)", action: #selector(previous))
    private lazy var nextButton = makeButton("chevron.down", tip: "Next match (↩)", action: #selector(next))
    private lazy var closeButton = makeButton("xmark", tip: "Close (Esc)", action: #selector(close))
    private var themeObservation: AnyObject?
    private var hasNoMatches = false

    static let height: CGFloat = 34
    /// A rounded rectangle, not a capsule.
    static let cornerRadius: CGFloat = 9

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        shadow = {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 14
            shadow.shadowOffset = NSSize(width: 0, height: -4)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
            return shadow
        }()
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find in page")

        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        icon.contentTintColor = .secondaryLabelColor

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = "Find in page"
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byClipping
        field.setAccessibilityLabel("Find in page")

        countLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        countLabel.lineBreakMode = .byClipping

        divider.wantsLayer = true

        for view in [icon, field, countLabel, divider, previousButton, nextButton, closeButton] as [NSView] {
            addSubview(view)
        }
        themeObservation = subscribe { [weak self] _, _ in self?.applyTheme() }
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var fittingSize: NSSize { NSSize(width: 312, height: Self.height) }

    override func layout() {
        super.layout()
        let h = bounds.height
        let button: CGFloat = 24
        var x = bounds.width - 6 - button
        closeButton.frame = NSRect(x: x, y: (h - button) / 2, width: button, height: button)
        x -= button
        nextButton.frame = NSRect(x: x, y: (h - button) / 2, width: button, height: button)
        x -= button
        previousButton.frame = NSRect(x: x, y: (h - button) / 2, width: button, height: button)
        x -= 6
        divider.frame = NSRect(x: x, y: 9, width: 1, height: h - 18)
        let countWidth = max(36, ceil(countLabel.intrinsicContentSize.width) + 2)
        x -= 6 + countWidth
        countLabel.frame = NSRect(x: x, y: (h - 16) / 2, width: countWidth, height: 16)
        icon.frame = NSRect(x: 12, y: (h - 14) / 2, width: 14, height: 14)
        let fieldX: CGFloat = 32
        field.frame = NSRect(x: fieldX, y: (h - 18) / 2, width: x - fieldX - 4, height: 18)
    }

    func showResult(count: Int, current: Int, query: String, capped: Bool = false) {
        hasNoMatches = !query.isEmpty && count == 0
        if query.isEmpty {
            countLabel.stringValue = ""
        } else if count == 0 {
            countLabel.stringValue = "No matches"
        } else {
            countLabel.stringValue = "\(current)/\(count)\(capped ? "+" : "")"
        }
        previousButton.isEnabled = count > 1
        nextButton.isEnabled = count > 1
        needsLayout = true
        applyTheme()
    }

    func showUnavailable() {
        hasNoMatches = false
        countLabel.stringValue = "Unavailable"
        needsLayout = true
        applyTheme()
    }

    private func applyTheme() {
        let background = ThemedColor.forkOmniboxBackground.resolve(in: self)
        let dark = currentAppearance == .dark
        layer?.backgroundColor = background.cgColor
        layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.1)).cgColor
        divider.layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.12)).cgColor
        countLabel.textColor = hasNoMatches ? .systemRed : .secondaryLabelColor
        field.textColor = .labelColor
    }

    private func makeButton(_ symbol: String, tip: String, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        let button = NSButton(image: image ?? NSImage(), target: self, action: action)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = tip
        button.setAccessibilityLabel(tip)
        return button
    }

    @objc private func previous() { onPrevious?() }
    @objc private func next() { onNext?() }
    @objc private func close() { onClose?() }
}

// MARK: - Match map

/// Ticks along the page's right edge, one per stretch of matches, in the
/// theme colour; the current match's tick is solid and longer. Only the
/// ticks take clicks: everywhere else the page underneath gets them.
@MainActor
final class ForkFindMatchMapView: NSView {
    static let width: CGFloat = 12
    var onSelect: ((Int) -> Void)?

    private var marks: [(fraction: CGFloat, index: Int)] = []
    private var current: Int?
    private var themeObservation: AnyObject?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        themeObservation = subscribe { [weak self] _, _ in self?.needsDisplay = true }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(marks: [(fraction: CGFloat, index: Int)], current: Int?) {
        self.marks = marks
        self.current = current
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    func setCurrent(_ current: Int) {
        self.current = current
        needsDisplay = true
    }

    private var track: NSRect { bounds.insetBy(dx: 0, dy: 6) }

    private func y(for fraction: CGFloat) -> CGFloat {
        track.minY + fraction * track.height
    }

    /// The mark the current match falls under: the last one at or before it.
    private var currentMark: Int? {
        guard let current else { return nil }
        return marks.lastIndex { $0.index <= current }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !marks.isEmpty else { return }
        let theme = ThemedColor.themeColor.resolve(in: self)
        let highlighted = currentMark
        for (i, mark) in marks.enumerated() where i != highlighted {
            theme.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: NSRect(x: 4, y: y(for: mark.fraction) - 1, width: 6, height: 2),
                         xRadius: 1, yRadius: 1).fill()
        }
        if let highlighted {
            theme.setFill()
            NSBezierPath(roundedRect: NSRect(x: 1, y: y(for: marks[highlighted].fraction) - 1.5, width: 10, height: 3),
                         xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    private func mark(near point: NSPoint) -> (fraction: CGFloat, index: Int)? {
        let nearest = marks.min { abs(y(for: $0.fraction) - point.y) < abs(y(for: $1.fraction) - point.y) }
        guard let nearest, abs(y(for: nearest.fraction) - point.y) <= 4 else { return nil }
        return nearest
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, frame.contains(point) else { return nil }
        let local = convert(point, from: superview)
        return mark(near: local) == nil ? nil : self
    }

    override func resetCursorRects() {
        for mark in marks {
            addCursorRect(NSRect(x: 0, y: y(for: mark.fraction) - 4, width: bounds.width, height: 8), cursor: .pointingHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let mark = mark(near: point) else { return }
        onSelect?(mark.index)
    }
}
