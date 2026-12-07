// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import SwiftUI

/// Heroicons glyphs a folder can wear pressed into its front, like a macOS
/// folder with an emblem. A folder stores one in `folderIconName` as
/// "hero:<name>" and keeps the standard animated folder underneath, so a
/// build without the glyph shows a plain folder.
enum ForkFolderGlyph {
    private static let prefix = "hero:"

    static func storedValue(for name: String) -> String { prefix + name }

    /// The glyph a stored folder icon value names, if this build has it.
    static func name(fromStored stored: String?) -> String? {
        guard let stored, stored.hasPrefix(prefix) else { return nil }
        let name = String(stored.dropFirst(prefix.count))
        return catalog[name] == nil ? nil : name
    }

    private struct File: Decodable { let icons: [String: String] }

    /// Glyph name to SVG source (Heroicons 20 pt solid).
    private static let catalog: [String: String] = {
        guard let url = Bundle.main.url(forResource: "ForkHeroicons", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return [:] }
        return file.icons
    }()

    private static let sortedNames = catalog.keys.sorted()

    @MainActor private static var images: [String: NSImage] = [:]

    /// The glyph as a template image, for tinting.
    @MainActor static func image(_ name: String) -> NSImage? {
        if let cached = images[name] { return cached }
        guard let svg = catalog[name], let image = NSImage(data: Data(svg.utf8)) else { return nil }
        image.isTemplate = true
        images[name] = image
        return image
    }

    static func displayName(_ name: String) -> String {
        name.replacingOccurrences(of: "-", with: " ")
    }

    /// Glyphs whose name, or a word people search with, holds every term.
    static func search(_ query: String) -> [String] {
        let terms = query.lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "-" })
            .map(String.init)
        guard !terms.isEmpty else { return sortedNames }
        return sortedNames.filter { name in
            let words = name + " " + (synonyms[name] ?? "")
            return terms.allSatisfy { words.contains($0) }
        }
    }

    /// Words people search with that aren't in the glyph's own name.
    private static let synonyms: [String: String] = [
        "academic-cap": "school university study education graduate learn",
        "adjustments-horizontal": "settings sliders controls",
        "adjustments-vertical": "settings sliders controls",
        "archive-box": "storage box",
        "arrow-down-tray": "download save",
        "arrow-up-tray": "upload",
        "arrow-path": "refresh reload sync",
        "arrow-trending-up": "stocks growth graph",
        "at-symbol": "email mention",
        "banknotes": "money cash finance bank",
        "beaker": "science lab chemistry experiment",
        "bell": "notification alert",
        "bolt": "lightning power energy fast",
        "book-open": "read reading library docs",
        "briefcase": "work job business career",
        "bug-ant": "debug insect",
        "building-library": "bank museum government",
        "building-office": "work company business",
        "building-office-2": "work company business city",
        "building-storefront": "shop store",
        "cake": "birthday party celebration",
        "calculator": "math maths finance",
        "calendar": "date schedule events",
        "camera": "photo picture",
        "chart-bar": "stats graph analytics",
        "chart-pie": "stats graph analytics",
        "chat-bubble-left-right": "messages conversation talk",
        "chat-bubble-oval-left": "message talk",
        "circle-stack": "database",
        "clock": "time history",
        "cloud": "weather storage",
        "code-bracket": "code programming dev developer",
        "code-bracket-square": "code programming dev developer",
        "cog-6-tooth": "settings gear preferences",
        "cog-8-tooth": "settings gear preferences",
        "cog": "settings gear preferences",
        "command-line": "terminal shell code dev",
        "computer-desktop": "computer monitor pc mac",
        "cpu-chip": "hardware processor tech",
        "credit-card": "payment money card bank",
        "cube": "3d box",
        "currency-dollar": "money finance",
        "currency-euro": "money finance",
        "currency-pound": "money finance",
        "currency-yen": "money finance",
        "currency-rupee": "money finance",
        "device-phone-mobile": "phone iphone android mobile",
        "device-tablet": "ipad",
        "document-text": "file doc notes",
        "envelope": "email mail inbox",
        "envelope-open": "email mail",
        "eye": "watch view",
        "face-smile": "happy emoji",
        "face-frown": "sad emoji",
        "film": "movie video cinema",
        "finger-print": "security identity",
        "fire": "hot trending flame",
        "flag": "country report",
        "gift": "present birthday",
        "gift-top": "present birthday",
        "globe-alt": "world web internet",
        "globe-americas": "world travel earth",
        "globe-asia-australia": "world travel earth",
        "globe-europe-africa": "world travel earth",
        "hand-thumb-up": "like approve",
        "hand-thumb-down": "dislike",
        "heart": "love favourite favorite",
        "home": "house",
        "home-modern": "house",
        "identification": "id card",
        "key": "password security",
        "language": "translate",
        "light-bulb": "idea ideas",
        "lock-closed": "security private password",
        "magnifying-glass": "search find",
        "map": "travel directions",
        "map-pin": "location place travel",
        "megaphone": "announcement marketing",
        "microphone": "podcast audio record",
        "moon": "night dark sleep",
        "musical-note": "music song audio",
        "newspaper": "news article blog",
        "paint-brush": "art design creative",
        "paper-airplane": "send travel",
        "pencil": "edit write",
        "phone": "call",
        "photo": "image picture gallery",
        "play": "video media",
        "presentation-chart-bar": "slides presentation",
        "printer": "print",
        "puzzle-piece": "game games extension",
        "radio": "music audio",
        "rocket-launch": "launch startup space",
        "rss": "feed blog news",
        "scale": "law legal balance",
        "server": "hosting database",
        "shield-check": "security safe",
        "shopping-bag": "shop store buy clothes",
        "shopping-cart": "shop store buy groceries",
        "sparkles": "ai magic new",
        "speaker-wave": "sound audio volume",
        "squares-2x2": "apps grid",
        "star": "favourite favorite rating",
        "sun": "weather day light",
        "swatch": "colour color palette design",
        "table-cells": "spreadsheet grid",
        "tag": "label price",
        "ticket": "event tickets",
        "trophy": "award win sport",
        "truck": "delivery shipping",
        "tv": "television streaming",
        "user": "person profile account",
        "user-group": "people team group",
        "users": "people team friends",
        "video-camera": "video film record",
        "wallet": "money finance",
        "wrench": "tools fix repair",
        "wrench-screwdriver": "tools fix repair settings",
    ]
}

/// A glyph pressed into the front of the folder animation, like an emblem
/// on a macOS folder: a darker tone of the panel with a thin light edge
/// under it. It sits over the Lottie folder and follows the front panel as
/// the folder opens and closes.
final class ForkFolderGlyphView: NSView {
    // Geometry of the folder animation (BookmarkFolderIcons/*.json), in its
    // 80-unit canvas with y down. The front panel spans x 6.1...73.9 and
    // y 22.0...69.9 closed; opening scales the whole folder to 89 %, squashes
    // the panel to 95 % from its bottom edge, shifts it right and skews it 10°.
    private static let canvas: CGFloat = 80
    private static let closedCenter = CGPoint(x: 40, y: 45.93)
    private static let openCenter = CGPoint(x: 43.28, y: 46.34)
    private static let glyphSize: CGFloat = 34
    private static let highlightOffset: CGFloat = 2
    private static let openScale = CGSize(width: 0.89, height: 0.89 * 0.95)
    private static let openSkew: CGFloat = 0.89 * tan(10 * .pi / 180)
    /// The animation's open and close stroke: frames 0...5 at 30 fps.
    private static let strokeDuration: CFTimeInterval = 5.0 / 30.0
    private static let strokeTiming = CAMediaTimingFunction(controlPoints: 0.8, 0, 0.2, 1)

    private let edgeLayer = CALayer()
    private let inkLayer = CALayer()
    private var isOpen = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for sublayer in [edgeLayer, inkLayer] {
            sublayer.contentsGravity = .resizeAspect
            layer?.addSublayer(sublayer)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ name: String, ink: NSColor, highlight: NSColor) {
        guard let image = ForkFolderGlyph.image(name) else { return }
        inkLayer.contents = Self.tinted(image, ink)
        edgeLayer.contents = Self.tinted(image, highlight)
        place(animated: false)
    }

    func setOpen(_ open: Bool, animated: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        place(animated: animated)
    }

    override func layout() {
        super.layout()
        place(animated: false)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        place(animated: false)
    }

    private func place(animated: Bool) {
        // Lottie fits its square canvas into the view, centred.
        let unit = min(bounds.width, bounds.height) / Self.canvas
        let canvasOrigin = CGPoint(x: bounds.midX - Self.canvas / 2 * unit,
                                   y: bounds.midY - Self.canvas / 2 * unit)
        let center = isOpen ? Self.openCenter : Self.closedCenter
        let position = CGPoint(x: canvasOrigin.x + center.x * unit,
                               y: canvasOrigin.y + (Self.canvas - center.y) * unit)
        let transform = isOpen
            ? CGAffineTransform(a: Self.openScale.width, b: 0, c: Self.openSkew,
                                d: Self.openScale.height, tx: 0, ty: 0)
            : .identity
        let size = Self.glyphSize * unit

        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(Self.strokeDuration)
            CATransaction.setAnimationTimingFunction(Self.strokeTiming)
        } else {
            CATransaction.setDisableActions(true)
        }
        for (sublayer, drop) in [(edgeLayer, Self.highlightOffset * unit), (inkLayer, 0)] {
            sublayer.contentsScale = window?.backingScaleFactor ?? 2
            sublayer.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            sublayer.position = CGPoint(x: position.x, y: position.y - drop)
            sublayer.setAffineTransform(transform)
        }
        CATransaction.commit()
    }

    private static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            color.setFill()
            rect.fill()
            image.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1)
            return true
        }
    }
}

/// The folder icon picker opened from a folder's right-click menu where
/// there is no sidebar row to hang it from (Floating Tabs, the tab manager,
/// the bookmarks bar): it opens where the menu was opened.
@MainActor
enum ForkFolderIconPickerPopover {
    private static var popover: NSPopover?

    static func show(for folder: Bookmark, state: BrowserState, atScreenPoint screenPoint: NSPoint) {
        guard folder.isFolder, let window = state.windowController?.window,
              let content = window.contentView else { return }
        popover?.performClose(nil)

        let point = content.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        let anchor = NSView(frame: NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2))
        content.addSubview(anchor)

        let host = NSHostingController(rootView: BookmarkFolderIconPicker(selectedName: folder.folderIconName) { _ in })
        host.sizingOptions = .preferredContentSize
        host.rootView = picker(for: folder, state: state) { [weak host] in host }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = host
        self.popover = popover
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(
            forName: NSPopover.didCloseNotification, object: popover, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                anchor.removeFromSuperview()
                if let token { NotificationCenter.default.removeObserver(token) }
            }
        }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    /// The picker, showing the folder's icon; a choice is saved and marked.
    private static func picker(
        for folder: Bookmark, state: BrowserState,
        host: @escaping () -> NSHostingController<BookmarkFolderIconPicker>?
    ) -> BookmarkFolderIconPicker {
        BookmarkFolderIconPicker(selectedName: folder.folderIconName) { [weak folder, weak state] name in
            guard let folder, let state else { return }
            state.bookmarkManager.updateFolderIcon(guid: folder.guid, iconName: name)
            host()?.rootView = picker(for: folder, state: state, host: host)
        }
    }
}

/// The folder icon picker's searchable grid of every glyph.
struct ForkFolderGlyphGrid: View {
    let selectedName: String
    let width: CGFloat
    let onSelect: (String) -> Void

    @State private var query = ""

    private static let itemSize: CGFloat = 26
    private static let columnCount = 7

    private var columns: [GridItem] {
        let spacing = (width - Self.itemSize * CGFloat(Self.columnCount)) / CGFloat(Self.columnCount - 1)
        return Array(repeating: GridItem(.fixed(Self.itemSize), spacing: spacing), count: Self.columnCount)
    }

    var body: some View {
        let names = ForkFolderGlyph.search(query)
        let selectedGlyph = ForkFolderGlyph.name(fromStored: selectedName)
        VStack(spacing: 8) {
            Divider()
            TextField(
                NSLocalizedString("fork.folderGlyph.searchPlaceholder", value: "Search icons",
                                  comment: "Folder icon picker - Placeholder of the field that searches the icon library"),
                text: $query
            )
            .textFieldStyle(.roundedBorder)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 4) {
                        ForEach(names, id: \.self) { name in
                            ForkFolderGlyphButton(name: name, isSelected: name == selectedGlyph) {
                                onSelect(ForkFolderGlyph.storedValue(for: name))
                            }
                            .id(name)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(height: 196)
                .overlay {
                    if names.isEmpty {
                        Text(NSLocalizedString("fork.folderGlyph.noMatches", value: "No icons match",
                                               comment: "Folder icon picker - Shown when no icon matches the search"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .onAppear {
                    if let selectedGlyph { reader.scrollTo(selectedGlyph, anchor: .center) }
                }
            }
        }
        .frame(width: width)
    }
}

private struct ForkFolderGlyphButton: View {
    let name: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if let image = ForkFolderGlyph.image(name) {
                    Image(nsImage: image)
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .foregroundStyle(Color.primary.opacity(0.75))
                }
            }
            .frame(width: 16, height: 16)
            .frame(width: 26, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected
                          ? Color.sidebarTabSelected
                          : (isHovering ? Color.primary.opacity(0.08) : Color.clear))
                    .shadow(color: .black.opacity(isSelected ? 0.15 : 0), radius: 1, x: 0, y: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(ForkFolderGlyph.displayName(name))
        .onHover { isHovering = $0 }
        .accessibilityLabel(Text(verbatim: ForkFolderGlyph.displayName(name)))
        .accessibilityIdentifier("bookmarkFolderGlyph.\(name)")
    }
}
