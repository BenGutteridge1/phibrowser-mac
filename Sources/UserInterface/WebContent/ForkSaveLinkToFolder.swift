// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import SwiftUI

/// Fork: "Save Link to Folder…" in the web page's right-click menu on a link.
///
/// The row is one of Chromium's page-action rows (`setPageActionContextMenu:`),
/// registered under a channel of Phi+'s own, so a click comes back through
/// `pageActionInvoked` with the link. It opens a picker at the pointer: a
/// search field over the Space's folders, the ones used lately first, so a
/// Space with many folders stays one or two keystrokes away. A search with no
/// matching folder offers to make one. The bookmark is named after the link's
/// own text on the page (read through the tab's DevTools target), or its site.
@MainActor
enum ForkSaveLinkToFolder {
    static let channelId = "phiplus.fork"
    static let actionId = "saveLinkToFolder"

    static var title: String {
        NSLocalizedString("saveLinkToFolder.menuItem", value: "Save Link to Folder…",
            comment: "Web page right-click menu on a link - opens a picker to save the link as a bookmark in one of the Space's folders")
    }

    /// The row as Chromium takes it, appended to the companion apps' rows.
    nonisolated static var contextMenuEntry: [String: Any] {
        [
            "channelId": channelId,
            "actionId": actionId,
            "title": NSLocalizedString("saveLinkToFolder.menuItem", value: "Save Link to Folder…",
                comment: "Web page right-click menu on a link - opens a picker to save the link as a bookmark in one of the Space's folders"),
            "contexts": ["link"],
            "documentUrlPatterns": [String](),
            "incognito": NSNumber(value: false),
        ]
    }

    private static var popover: NSPopover?

    /// The row was chosen: opens the picker in the window it was chosen in.
    static func present(info: [String: Any]) {
        guard let link = info["linkUrl"] as? String, link.hasPrefix("http://") || link.hasPrefix("https://"),
              let windowId = (info["windowId"] as? NSNumber)?.intValue,
              let controller = SpaceSessionControllersManager.shared.controller(for: windowId),
              let window = controller.window, let content = window.contentView else { return }
        let state = controller.browserState
        guard !state.isIncognito else { return }
        popover?.performClose(nil)

        // Start reading the link's text now; it is wanted only on saving.
        let tabId = (info["tabId"] as? NSNumber)?.intValue
        let wrapper = state.tabs.first { $0.guid == tabId }?.webContentWrapper
        let namer = LinkNamer(url: link, targetId: wrapper?.devToolsTargetId)

        let point = content.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let anchor = ForkSendToPhoneAnchor(frame: NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2))
        content.addSubview(anchor)

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = anchor.themeStateProvider.currentAppearance.nsAppearance
        let host = ThemedHostingController(
            rootView: ForkSaveLinkToFolderView(state: state, url: link, namer: namer) { [weak popover] in
                popover?.performClose(nil)
            },
            themeSource: anchor.themeStateProvider)
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        self.popover = popover
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: popover, queue: .main) { _ in
            MainActor.assumeIsolated {
                anchor.removeFromSuperview()
                namer.cancel()
                if let token { NotificationCenter.default.removeObserver(token) }
            }
        }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    // MARK: Recently used

    private static func recentKey(_ state: BrowserState) -> String {
        "fork.saveLinkToFolder.recent.\(state.spaceId)"
    }

    static func recentFolderGuids(_ state: BrowserState) -> [String] {
        UserDefaults.standard.stringArray(forKey: recentKey(state)) ?? []
    }

    static func noteUsed(_ guid: String, in state: BrowserState) {
        var recent = recentFolderGuids(state).filter { $0 != guid }
        recent.insert(guid, at: 0)
        UserDefaults.standard.set(Array(recent.prefix(5)), forKey: recentKey(state))
    }
}

/// Reads the link's own text from the page it was right-clicked in: the
/// longest of each matching anchor's title, first line of text, label or
/// image description. Falls back to the site and path.
@MainActor
final class LinkNamer {
    private let url: String
    private var task: Task<String?, Never>?

    init(url: String, targetId: String?) {
        self.url = url
        guard let targetId else { return }
        let script = Self.script(for: url)
        task = Task { @MainActor in
            guard let session = try? await AppDevToolsPageSession.open(targetId: targetId, timeout: 3) else { return nil }
            defer { session.close() }
            let reply = try? await session.command("Runtime.evaluate",
                params: ["expression": script, "returnByValue": true], timeout: 3)
            let value = (reply?["result"] as? [String: Any])?["value"] as? String
            return value.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// The name to save under, waiting at most a moment for the page.
    func name() async -> String {
        if let task {
            let found = await withTaskGroup(of: String?.self) { group in
                group.addTask { await task.value }
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(1500))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            if let found { return found }
        }
        return Self.fallbackName(url)
    }

    func cancel() {
        task?.cancel()
    }

    static func fallbackName(_ url: String) -> String {
        guard let components = URLComponents(string: url), var host = components.host else { return url }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return path.isEmpty ? host : "\(host)/\(path)"
    }

    private static func script(for url: String) -> String {
        let literal = (try? JSONSerialization.data(withJSONObject: [url]))
            .flatMap { String(data: $0, encoding: .utf8) }
            .map { String($0.dropFirst().dropLast()) } ?? "\"\""
        return """
        (() => {
          const target = \(literal);
          const tidy = (t) => (t || '').replace(/\\s+/g, ' ').trim();
          let best = '';
          for (const a of document.querySelectorAll('a[href]')) {
            if (a.href !== target) continue;
            const firstLine = (a.innerText || '').split('\\n').map(tidy).find((l) => l.length > 1);
            const img = a.querySelector('img[alt]');
            const name = [a.getAttribute('title'), firstLine, a.getAttribute('aria-label'), img && img.alt]
              .map(tidy).find((t) => t.length > 1 && t.length <= 200) || '';
            if (name.length > best.length) best = name;
          }
          return best;
        })()
        """
    }
}

/// One folder as the picker lists it.
private struct ForkFolderChoice: Identifiable, Equatable {
    let id: String
    let title: String
    let path: String
    let depth: Int
    let folder: Bookmark

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

private struct ForkSaveLinkToFolderView: View {
    let state: BrowserState
    let url: String
    let namer: LinkNamer
    let close: () -> Void

    @State private var query = ""
    @State private var highlighted = 0
    @State private var saved: String?
    @State private var saving = false
    @FocusState private var searchFocused: Bool

    private static let rowHeight: CGFloat = 28
    private static let listMaxHeight: CGFloat = 300

    /// Every folder in the Space, in sidebar order, nested ones indented.
    private var allFolders: [ForkFolderChoice] {
        var out: [ForkFolderChoice] = []
        func walk(_ items: [Bookmark], depth: Int, path: String) {
            for item in items where item.isFolder {
                let name = item.title.isEmpty ? Self.untitled : item.title
                out.append(ForkFolderChoice(id: item.guid, title: name, path: path, depth: depth, folder: item))
                walk(item.children, depth: depth + 1, path: path.isEmpty ? name : "\(path) › \(name)")
            }
        }
        walk(state.bookmarkManager.rootFolder.children, depth: 0, path: "")
        return out
    }

    private static var untitled: String {
        NSLocalizedString("saveLinkToFolder.untitledFolder", value: "Untitled Folder",
            comment: "Save Link to Folder picker - name shown for a folder that has none")
    }

    private struct Section {
        let title: String?
        let rows: [ForkFolderChoice]
        /// Rows shown flat, with their path, rather than as a tree.
        let flat: Bool
    }

    private var sections: [Section] {
        let all = allFolders
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            let matches = all.filter {
                $0.title.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            // Names that start with the search come first.
            let sorted = matches.sorted { lhs, rhs in
                let l = lhs.title.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
                let r = rhs.title.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
                return l && !r
            }
            return [Section(title: nil, rows: sorted, flat: true)]
        }
        let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let recent = ForkSaveLinkToFolder.recentFolderGuids(state).compactMap { byId[$0] }
        // A short Space needs no Recent list: everything is in view anyway.
        guard !recent.isEmpty, all.count > 6 else { return [Section(title: nil, rows: all, flat: false)] }
        return [
            Section(title: NSLocalizedString("saveLinkToFolder.recent", value: "Recent",
                comment: "Save Link to Folder picker - heading over the folders used lately"), rows: Array(recent.prefix(3)), flat: true),
            Section(title: NSLocalizedString("saveLinkToFolder.allFolders", value: "All Folders",
                comment: "Save Link to Folder picker - heading over every folder in the Space"), rows: all, flat: false),
        ]
    }

    /// The rows in the order the arrow keys walk them.
    private var orderedRows: [ForkFolderChoice] { sections.flatMap(\.rows) }

    private var newFolderName: String? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let exists = allFolders.contains { $0.title.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        return exists ? nil : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let saved {
                Label(String(format: NSLocalizedString("saveLinkToFolder.saved", value: "Saved to %@",
                    comment: "Save Link to Folder picker - confirmation; %@ is the folder's name"), saved),
                      systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .themedForeground(.themeColor)
                    .padding(14)
                    .transition(.opacity)
            } else {
                picker
            }
        }
        .frame(width: 290)
        .animation(.easeInOut(duration: 0.15), value: saved)
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .themedForeground(.textTertiary)
                TextField(NSLocalizedString("saveLinkToFolder.search", value: "Save to folder…",
                    comment: "Save Link to Folder picker - placeholder of the field that finds a folder by name"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .themedForeground(.textPrimary)
                    .focused($searchFocused)
                    .onSubmit(saveHighlighted)
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).themedFill(.hover))
            .onChange(of: query) { highlighted = 0 }

            folderList

            Text(LinkNamer.fallbackName(url))
                .font(.system(size: 10))
                .themedForeground(.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 4)
        }
        .padding(10)
        .onAppear { searchFocused = true }
    }

    /// A row as drawn: its place in arrow-key order, and how it is shown.
    private struct PlacedRow: Identifiable {
        let id: Int
        let choice: ForkFolderChoice
        let flat: Bool
    }

    private struct PlacedSection: Identifiable {
        let id: Int
        let title: String?
        let rows: [PlacedRow]
    }

    private func placed(_ sections: [Section]) -> [PlacedSection] {
        var position = 0
        return sections.enumerated().map { offset, section in
            let rows = section.rows.map { choice -> PlacedRow in
                defer { position += 1 }
                return PlacedRow(id: position, choice: choice, flat: section.flat)
            }
            return PlacedSection(id: offset, title: section.title, rows: rows)
        }
    }

    @ViewBuilder
    private var folderList: some View {
        let layout = placed(sections)
        let rowCount = layout.reduce(0) { $0 + $1.rows.count }
        let newName = newFolderName
        let headings = layout.filter { $0.title != nil }.count
        let count = rowCount + (newName == nil ? 0 : 1)
        if count == 0 {
            Text(NSLocalizedString("saveLinkToFolder.noFolders", value: "No folders in this Space yet. Type a name to make one.",
                comment: "Save Link to Folder picker - the Space has no folders"))
                .font(.system(size: 11))
                .themedForeground(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
                .padding(.vertical, 6)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(layout) { section in
                            if let title = section.title {
                                Text(title)
                                    .font(.system(size: 10, weight: .semibold))
                                    .themedForeground(.textTertiary)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22, alignment: .bottom)
                            }
                            ForEach(section.rows) { row in
                                ForkFolderRow(title: row.choice.title,
                                              subtitle: row.flat && !row.choice.path.isEmpty ? row.choice.path : nil,
                                              depth: row.flat ? 0 : row.choice.depth,
                                              symbol: "folder",
                                              highlighted: highlighted == row.id,
                                              height: Self.rowHeight) { save(to: row.choice) }
                                    .id(row.id)
                                    .onHover { if $0 { highlighted = row.id } }
                            }
                        }
                        if let newName {
                            ForkFolderRow(title: String(format: NSLocalizedString("saveLinkToFolder.newFolder", value: "New Folder “%@”",
                                comment: "Save Link to Folder picker - makes a folder with the searched name and saves the link in it; %@ is the name"), newName),
                                          subtitle: nil, depth: 0, symbol: "folder.badge.plus",
                                          highlighted: highlighted == rowCount, height: Self.rowHeight) { saveToNewFolder(newName) }
                                .id(rowCount)
                                .onHover { if $0 { highlighted = rowCount } }
                        }
                    }
                }
                .frame(height: min(CGFloat(count) * Self.rowHeight + CGFloat(headings) * 22, Self.listMaxHeight))
                .onChange(of: highlighted) { proxy.scrollTo(highlighted) }
            }
        }
    }

    private func move(_ step: Int) {
        let count = orderedRows.count + (newFolderName == nil ? 0 : 1)
        guard count > 0 else { return }
        highlighted = (highlighted + step + count) % count
    }

    private func saveHighlighted() {
        let rows = orderedRows
        if highlighted < rows.count {
            save(to: rows[highlighted])
        } else if let name = newFolderName {
            saveToNewFolder(name)
        }
    }

    private func save(to choice: ForkFolderChoice) {
        guard !saving else { return }
        saving = true
        let state = state, url = url, namer = namer
        Task { @MainActor in
            let name = await namer.name()
            state.bookmarkManager.addBookmark(title: name, url: url, to: choice.folder)
            ForkSaveLinkToFolder.noteUsed(choice.id, in: state)
            finish(choice.title)
        }
    }

    private func saveToNewFolder(_ folderName: String) {
        guard !saving else { return }
        saving = true
        let state = state, url = url, namer = namer
        Task { @MainActor in
            let name = await namer.name()
            state.bookmarkManager.addFolderFromTabStrip(title: folderName, to: nil, bookmarkTitle: name,
                                                       bookmarkURL: url, bookmarkFaviconData: nil) { ok, folderGuid in
                if ok { ForkSaveLinkToFolder.noteUsed(folderGuid, in: state) }
            }
            finish(folderName)
        }
    }

    private func finish(_ folderName: String) {
        saved = folderName
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { close() }
    }
}

private struct ForkFolderRow: View {
    let title: String
    let subtitle: String?
    let depth: Int
    let symbol: String
    let highlighted: Bool
    let height: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 12))
                    .themedForeground(highlighted ? .themeColor : .textSecondary)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12.5))
                    .themedForeground(.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .themedForeground(.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 8 + CGFloat(min(depth, 6)) * 14)
            .padding(.trailing, 8)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).themedFill(.hover).opacity(highlighted ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
