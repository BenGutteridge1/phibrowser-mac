// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import Combine

/// One history row for the fork's floating history panel.
struct ForkHistoryEntry: Identifiable, Equatable {
    let url: String
    let title: String
    let domain: String
    let time: Date
    /// Chromium's localized time of day ("4:53 PM").
    let timeOfDay: String
    /// The letter Chromium draws when a page has no favicon.
    let fallbackLetter: String
    /// Every visit this row stands for, by URL (Chromium merges repeat
    /// visits to a page): what removing the row deletes.
    var visits: [String: [Double]] = [:]

    var id: String { "\(url)|\(time.timeIntervalSince1970)" }
}

/// Fork: reads the profile's browsing history for the floating history panel.
///
/// Phi Framework publishes no history query, and the History SQLite file is
/// held under an exclusive lock while the browser runs. So this keeps one
/// hidden, detached `chrome://history` WebContents (never in a tab strip) and
/// asks that page's own history handler over the app's in-process CDP session
/// (`AppDevToolsPageSession`): no port, no listener, nothing reachable from
/// outside. Queries are serialized, because a session runs one command at a
/// time. Favicons come from the profile's favicon database over the bridge.
///
/// One instance per browser window (the window's profile), from
/// `service(windowId:profileId:)`. It stays warm between panel openings, so
/// reopening (also after switching apps) is instant, and releases its hidden
/// page after `idleRelease` without use, or at once when the window closes.
@MainActor
final class ForkHistoryService {
    private static var services: [Int64: ForkHistoryService] = [:]
    private static let idleRelease: TimeInterval = 600

    static func service(windowId: Int64, profileId: String) -> ForkHistoryService {
        if let existing = services[windowId], existing.profileId == profileId {
            existing.releaseWork?.cancel()
            existing.releaseWork = nil
            return existing
        }
        services[windowId]?.close()
        let service = ForkHistoryService(windowId: windowId, profileId: profileId)
        services[windowId] = service
        return service
    }

    /// Releases the window's service now (the window closed).
    static func release(windowId: Int64) {
        services.removeValue(forKey: windowId)?.close()
    }

    /// Keeps the service for `idleRelease`, then releases its hidden page.
    func scheduleRelease() {
        releaseWork?.cancel()
        let work = DispatchWorkItem { [windowId] in
            MainActor.assumeIsolated { Self.release(windowId: windowId) }
        }
        releaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleRelease, execute: work)
    }

    private var releaseWork: DispatchWorkItem?
    /// The panel's opening view (no search, its default range) from the last
    /// time it was shown, painted at once on the next open while it refreshes.
    var lastOpeningResults: [ForkHistoryEntry]?

    private let windowId: Int64
    private let profileId: String
    private var wrapper: (any WebContentWrapper)?
    private var session: AppDevToolsPageSession?
    private var tail: Task<Void, Never>?
    private let favicons = NSCache<NSString, NSImage>()
    private var faviconWaiters: [String: [(NSImage?) -> Void]] = [:]

    private init(windowId: Int64, profileId: String) {
        self.windowId = windowId
        self.profileId = profileId
        favicons.countLimit = 600
    }

    func close() {
        session?.close()
        session = nil
        wrapper?.close()
        wrapper = nil
    }

    // MARK: History

    /// History matching `text` (all history when empty), newest first,
    /// optionally only visits since `since`. `limit` counts Chromium's raw
    /// visits, before it merges repeat visits to a page, so fewer rows come
    /// back; `finished` says whether history has more beyond them.
    func query(_ text: String, since: Date?, limit: Int) async -> (entries: [ForkHistoryEntry], finished: Bool) {
        await serialized { [weak self] in
            guard let self else { return ([], true) }
            for attempt in 0..<2 {
                guard let session = await self.openSessionIfNeeded() else { return ([], true) }
                do {
                    return try await self.runQuery(text, since: since, limit: limit, on: session)
                } catch {
                    AppLogWarn("[ForkHistory] query failed (attempt \(attempt + 1)): \(error)")
                    // The hidden page or its session went away; start over once.
                    self.close()
                }
            }
            return ([], true)
        }
    }

    /// The next page of the last `query`, as Chromium's history page loads
    /// more on scroll: only the new rows are read, so every page costs about
    /// the same however far the list has been scrolled.
    func continueQuery(since: Date?) async -> (entries: [ForkHistoryEntry], finished: Bool) {
        await serialized { [weak self] in
            guard let self, let session = self.session else { return ([], true) }
            do {
                return try await self.fetch("h.queryHistoryContinuation()", since: since, on: session)
            } catch {
                AppLogWarn("[ForkHistory] continuation failed: \(error)")
                return ([], true)
            }
        }
    }

    private func runQuery(_ text: String, since: Date?, limit: Int,
                          on session: AppDevToolsPageSession) async throws -> (entries: [ForkHistoryEntry], finished: Bool) {
        let textLiteral = String(data: try JSONSerialization.data(withJSONObject: [text]), encoding: .utf8)
            .map { String($0.dropFirst().dropLast()) } ?? "\"\""
        let begin = since.map { String(format: "%.0f", $0.timeIntervalSince1970 * 1000) } ?? "null"
        // The last argument, the synced devices to show (2.19's framework),
        // is empty for all of them, as the history page's own default.
        return try await fetch("h.queryHistory(\(textLiteral),\(max(1, limit)),\(begin),true,true,[])", since: since, on: session)
    }

    /// Runs `call` against the history page's handler (`h`) and reads its
    /// rows and Chromium's `finished` flag.
    private func fetch(_ call: String, since: Date?,
                       on session: AppDevToolsPageSession) async throws -> (entries: [ForkHistoryEntry], finished: Bool) {
        let script = """
        (async()=>{const h=window.__phiHistoryHandler||(window.__phiHistoryHandler=\
        (await import('chrome://history/history.js')).BrowserProxyImpl.getInstance().handler);\
        const r=await \(call);\
        return {rows:r.results.value.map(e=>[e.url,e.title,e.domain,e.time,e.dateTimeOfDay,e.fallbackFaviconText,\
        e.allTimestamps instanceof Map?[...e.allTimestamps]:Object.entries(e.allTimestamps||{})]),\
        finished:!!(r.results.info&&r.results.info.finished)};})()
        """
        let reply = try await session.command("Runtime.evaluate", params: [
            "expression": script, "awaitPromise": true, "returnByValue": true
        ], timeout: 10)
        if let exception = reply["exceptionDetails"] {
            throw AppDevToolsPageSession.SessionError.commandFailed("\(exception)")
        }
        guard let value = (reply["result"] as? [String: Any])?["value"] as? [String: Any],
              let rows = value["rows"] as? [[Any]] else { return ([], true) }
        let finished = value["finished"] as? Bool ?? true
        let cutoff = since ?? .distantPast
        let entries: [ForkHistoryEntry] = rows.compactMap { row -> ForkHistoryEntry? in
            guard row.count >= 7, let url = row[0] as? String,
                  let millis = (row[3] as? NSNumber)?.doubleValue else { return nil }
            let time = Date(timeIntervalSince1970: millis / 1000)
            guard time >= cutoff else { return nil }
            let title = (row[1] as? String) ?? ""
            return ForkHistoryEntry(
                url: url,
                title: title.isEmpty ? url : title,
                domain: (row[2] as? String) ?? "",
                time: time,
                timeOfDay: (row[4] as? String) ?? "",
                fallbackLetter: (row[5] as? String) ?? "",
                visits: Self.visits(from: row[6])
            )
        }
        return (entries, finished)
    }

    private static func visits(from value: Any) -> [String: [Double]] {
        var visits: [String: [Double]] = [:]
        for pair in value as? [[Any]] ?? [] {
            guard pair.count == 2, let url = pair[0] as? String,
                  let times = pair[1] as? [NSNumber] else { continue }
            visits[url, default: []] += times.map(\.doubleValue)
        }
        return visits
    }

    /// Deletes every visit `entries` stand for, as the history page's own
    /// "Remove from history" does. Returns whether Chromium took it.
    func remove(_ entries: [ForkHistoryEntry]) async -> Bool {
        let items = entries.flatMap { entry in
            (entry.visits.isEmpty ? [entry.url: [entry.time.timeIntervalSince1970 * 1000]] : entry.visits)
                .map { ["url": $0.key, "timestamps": $0.value] as [String: Any] }
        }
        guard !items.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: items),
              let list = String(data: data, encoding: .utf8) else { return false }
        return await serialized { [weak self] in
            guard let self, let session = await self.openSessionIfNeeded() else { return false }
            let script = """
            (async()=>{const h=window.__phiHistoryHandler||(window.__phiHistoryHandler=\
            (await import('chrome://history/history.js')).BrowserProxyImpl.getInstance().handler);\
            await h.removeVisits(\(list));return true;})()
            """
            do {
                let reply = try await session.command("Runtime.evaluate", params: [
                    "expression": script, "awaitPromise": true, "returnByValue": true
                ], timeout: 10)
                if let exception = reply["exceptionDetails"] {
                    AppLogWarn("[ForkHistory] remove failed: \(exception)")
                    return false
                }
                return true
            } catch {
                AppLogWarn("[ForkHistory] remove failed: \(error)")
                return false
            }
        }
    }

    private func openSessionIfNeeded() async -> AppDevToolsPageSession? {
        if let session { return session }
        if wrapper == nil {
            wrapper = ChromiumLauncher.sharedInstance().bridge?
                .newWebContents(forUrl: "chrome://history/", windowId: windowId)
        }
        guard let wrapper else { return nil }
        // The target id appears with the page; a fresh contents takes a few
        // hundred milliseconds.
        for _ in 0..<60 where wrapper.devToolsTargetId == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let targetId = wrapper.devToolsTargetId,
              let session = try? await AppDevToolsPageSession.open(targetId: targetId) else {
            AppLogWarn("[ForkHistory] could not open a session on the history page")
            return nil
        }
        self.session = session
        return session
    }

    /// Runs `operation` after every operation queued before it.
    private func serialized<T>(_ operation: @escaping @MainActor () async -> T) async -> T {
        let previous = tail
        let task = Task { @MainActor () -> T in
            await previous?.value
            return await operation()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }

    // MARK: Favicons

    func cachedFavicon(for url: String) -> NSImage? {
        favicons.object(forKey: url as NSString)
    }

    /// Calls back on the main thread, at most once, with the page's favicon.
    /// The bridge may drop a request when the profile shuts down; then the
    /// callback never runs, which only leaves the fallback letter showing.
    func loadFavicon(for url: String, completion: @escaping (NSImage?) -> Void) {
        if let image = favicons.object(forKey: url as NSString) {
            completion(image)
            return
        }
        if faviconWaiters[url] != nil {
            faviconWaiters[url]?.append(completion)
            return
        }
        faviconWaiters[url] = [completion]
        ChromiumLauncher.sharedInstance().bridge?.getFaviconForURL(url, profileId: profileId) { [weak self] data in
            DispatchQueue.main.async {
                guard let self else { return }
                let image = data.flatMap(NSImage.init(data:))
                if let image { self.favicons.setObject(image, forKey: url as NSString) }
                let waiters = self.faviconWaiters.removeValue(forKey: url) ?? []
                waiters.forEach { $0(image) }
            }
        }
    }
}

// MARK: - Unrecorded browsing

/// Fork: the docked search bar's "don't save history". Chromium keeps no
/// off-the-record tabs in an ordinary window, so a search made with it on
/// learns nothing in the omnibox, and the tab it opens (or the tab it
/// navigates) is watched: every page that tab visits is taken back out of
/// history a moment after Chromium records it, and once more when the tab
/// closes. Removing a page's visits also drops the search terms and omnibox
/// shortcuts Chromium keeps for it.
///
/// Pages are matched by host over the watch's lifetime, which also catches
/// the redirects a search passes through; a visit to the same site from
/// another tab in that time goes too.
@MainActor
enum ForkUnrecordedBrowsing {
    private final class Watch {
        weak var tab: Tab?
        weak var state: BrowserState?
        let since: Date
        var hosts: Set<String> = []
        var cancellables = Set<AnyCancellable>()
        var scrubWork: DispatchWorkItem?

        init(tab: Tab, state: BrowserState, since: Date) {
            self.tab = tab
            self.state = state
            self.since = since
        }
    }

    private static var watches: [Int: Watch] = [:]
    private static var pendingArms: [ObjectIdentifier: AnyCancellable] = [:]
    private static var learningPausedUntil: [ObjectIdentifier: Date] = [:]

    /// Whether `tab`'s pages are being kept out of history.
    static func isUnrecorded(_ tab: Tab) -> Bool { watches[tab.guid] != nil }

    // MARK: Omnibox learning

    /// While paused, the omnibox records nothing it learns from choices in
    /// `state`'s window. Unpausing leaves a short grace for a submission
    /// still on its way.
    static func setLearningPaused(_ paused: Bool, for state: BrowserState) {
        let id = ObjectIdentifier(state)
        if paused {
            learningPausedUntil[id] = .distantFuture
        } else if learningPausedUntil[id] != nil {
            learningPausedUntil[id] = Date().addingTimeInterval(5)
        }
    }

    static func isLearningPaused(for state: BrowserState) -> Bool {
        (learningPausedUntil[ObjectIdentifier(state)] ?? .distantPast) > Date()
    }

    // MARK: Watching tabs

    /// After a submission with history off: watches the tab it opens, or,
    /// when it opened none, the focused tab if the submission navigated it.
    /// Switching to an existing tab watches nothing.
    static func armAfterSubmission(in state: BrowserState) {
        let since = Date().addingTimeInterval(-2)
        let before = Set(state.tabs.map(\.guid))
        let focused = state.focusingTab
        let focusedURL = focused?.url
        let id = ObjectIdentifier(state)
        let deadline = Date().addingTimeInterval(8)

        let newTab = state.$tabs
            .map { tabs in tabs.first { !before.contains($0.guid) } }
            .compactMap { $0 }
            .map { Optional($0) }
        let urls: AnyPublisher<String?, Never> = focused?.$url.eraseToAnyPublisher()
            ?? Empty<String?, Never>().eraseToAnyPublisher()
        let navigated = urls
            .filter { $0 != nil && $0 != focusedURL }
            .map { _ in focused }
        pendingArms[id] = newTab.merge(with: navigated)
            .compactMap { $0 }
            .first()
            .receive(on: DispatchQueue.main)
            .sink { [weak state] tab in
                pendingArms[id] = nil
                guard let state, Date() < deadline else { return }
                watch(tab, in: state, since: since)
            }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            pendingArms[id] = nil
        }
    }

    private static func watch(_ tab: Tab, in state: BrowserState, since: Date) {
        if let existing = watches[tab.guid] {
            existing.scrubWork?.cancel()
        }
        let watch = Watch(tab: tab, state: state, since: since)
        watches[tab.guid] = watch
        let guid = tab.guid
        tab.$url
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { url in
                if let host = URL(string: url)?.host?.lowercased(), !host.isEmpty {
                    watch.hosts.insert(host)
                }
                scheduleScrub(watch, after: 3)
            }
            .store(in: &watch.cancellables)
        tab.$isLoading
            .removeDuplicates()
            .filter { !$0 }
            .receive(on: DispatchQueue.main)
            .sink { _ in scheduleScrub(watch, after: 1.5) }
            .store(in: &watch.cancellables)
        state.$tabs
            .map { $0.contains { $0.guid == guid } }
            .removeDuplicates()
            .filter { !$0 }
            .receive(on: DispatchQueue.main)
            .sink { _ in
                // Closed: a last pass, then stop watching.
                watch.cancellables.removeAll()
                scheduleScrub(watch, after: 0.5)
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                    scrub(watch)
                    if watches[guid] === watch { watches[guid] = nil }
                }
            }
            .store(in: &watch.cancellables)
    }

    private static func scheduleScrub(_ watch: Watch, after delay: TimeInterval) {
        watch.scrubWork?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { scrub(watch) } }
        watch.scrubWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private static func scrub(_ watch: Watch) {
        guard let state = watch.state, !watch.hosts.isEmpty else { return }
        let hosts = watch.hosts
        let since = watch.since
        let service = ForkHistoryService.service(windowId: Int64(state.windowId), profileId: state.profileId)
        Task { @MainActor in
            let (entries, _) = await service.query("", since: since, limit: 400)
            let matches = entries.filter { entry in
                guard let host = URL(string: entry.url)?.host?.lowercased() else { return false }
                return hosts.contains(host)
            }
            if !matches.isEmpty {
                let removed = await service.remove(matches)
                AppLogDebug("[ForkHistory] unrecorded tab: removed \(matches.count) page(s) ok=\(removed)")
            }
            service.scheduleRelease()
        }
    }
}
