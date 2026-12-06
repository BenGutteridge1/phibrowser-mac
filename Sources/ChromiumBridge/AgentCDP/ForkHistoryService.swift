// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit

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
