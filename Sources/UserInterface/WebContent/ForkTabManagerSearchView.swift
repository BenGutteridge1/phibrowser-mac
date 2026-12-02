// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit

/// Fork: the Floating Tabs panel's tab search (`ForkTabManager`), in the top
/// row where the top bar keeps its tabs.
///
/// Typing filters the panel's columns as it goes; it never opens the
/// address bar. Part of a folder's or a tab group's name is offered as a
/// scope, and Tab takes it into a pill, as site search does in the floating
/// address bar: the search then covers only that folder (and the folders in
/// it) or that group. Backspace in an empty field drops the pill.
final class ForkTabManagerSearchView: HoverableView, NSTextFieldDelegate {
    /// A folder or tab group the search can be narrowed to.
    struct Scope: Equatable {
        enum Kind: Equatable { case folder(String), group(String) }
        let kind: Kind
        let name: String
        let color: NSColor
    }

    var onChange: ((_ query: String, _ scope: Scope?) -> Void)?
    /// Return: open the first match.
    var onSubmit: (() -> Void)?
    /// Escape with nothing typed.
    var onCancel: (() -> Void)?
    /// Arrow keys move the highlighted match.
    var onMove: ((_ by: Int) -> Void)?
    /// The scopes on offer, asked for as the user types.
    var scopes: (() -> [Scope])?

    private(set) var scope: Scope?
    var query: String { textField.stringValue }

    let textField = NSTextField()
    private let icon = NSImageView()
    private let pill = NSView()
    private let pillDot = NSView()
    private let pillLabel = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private var suggestion: Scope?

    init() {
        super.init(frame: .zero, clickAction: nil)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        // The address field's own wash in the top bar.
        backgroundColor = .topBarControlFill
        hoveredColor = .topBarControlFillHovered

        icon.image = NSImage(systemSymbolName: "magnifyingglass",
                             accessibilityDescription: NSLocalizedString("tabManager.search.icon", value: "Search tabs",
                                 comment: "Floating Tabs panel - accessibility description of the tab search icon"))
        icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor

        pill.wantsLayer = true
        pill.layer?.cornerRadius = 6
        pill.isHidden = true
        pillDot.wantsLayer = true
        pillDot.layer?.cornerRadius = 4
        pillLabel.font = .systemFont(ofSize: 12, weight: .medium)
        pillLabel.lineBreakMode = .byTruncatingTail
        pill.addSubview(pillDot)
        pill.addSubview(pillLabel)

        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = .systemFont(ofSize: 13)
        textField.cell?.usesSingleLineMode = true
        textField.cell?.lineBreakMode = .byTruncatingTail
        textField.delegate = self
        setPlaceholder(nil)

        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.isHidden = true
        hint.lineBreakMode = .byTruncatingTail

        for view in [icon, pill, textField, hint] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        for view in [pillDot, pillLabel] { view.translatesAutoresizingMaskIntoConstraints = false }
        let pillLeading = textField.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6)
        pillLeading.priority = .defaultHigh
        textFieldAfterPill = textField.leadingAnchor.constraint(equalTo: pill.trailingAnchor, constant: 6)
        textFieldAfterIcon = pillLeading
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: TopBarAddressField.height),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 14),
            pill.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            pill.centerYAnchor.constraint(equalTo: centerYAnchor),
            pill.heightAnchor.constraint(equalToConstant: 20),
            pill.widthAnchor.constraint(lessThanOrEqualToConstant: 160),
            pillDot.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 7),
            pillDot.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            pillDot.widthAnchor.constraint(equalToConstant: 8),
            pillDot.heightAnchor.constraint(equalToConstant: 8),
            pillLabel.leadingAnchor.constraint(equalTo: pillDot.trailingAnchor, constant: 5),
            pillLabel.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -7),
            pillLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            textFieldAfterIcon,
            textField.centerYAnchor.constraint(equalTo: centerYAnchor),
            hint.leadingAnchor.constraint(greaterThanOrEqualTo: textField.trailingAnchor, constant: 6),
            hint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            hint.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        updatePillColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var textFieldAfterPill: NSLayoutConstraint!
    private var textFieldAfterIcon: NSLayoutConstraint!

    /// A click anywhere in the field puts the cursor in it.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(textField)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePillColors()
    }

    /// Empties the field and drops the pill, as the panel opens.
    func reset() {
        textField.stringValue = ""
        setScope(nil)
        refreshSuggestion()
    }

    func focus() {
        window?.makeFirstResponder(textField)
    }

    // MARK: Scope

    private func setScope(_ newScope: Scope?) {
        scope = newScope
        pill.isHidden = newScope == nil
        pillLabel.stringValue = newScope?.name ?? ""
        textFieldAfterIcon.isActive = newScope == nil
        textFieldAfterPill.isActive = newScope != nil
        updatePillColors()
        setPlaceholder(newScope)
    }

    private func setPlaceholder(_ scope: Scope?) {
        let text = scope.map {
            String(format: NSLocalizedString("tabManager.search.scopedPlaceholder", value: "Search %@",
                comment: "Floating Tabs panel - tab search placeholder while it is narrowed to a folder or tab group; %@ is its name"), $0.name)
        } ?? NSLocalizedString("tabManager.search.placeholder", value: "Search tabs",
            comment: "Floating Tabs panel - tab search placeholder")
        textField.placeholderAttributedString = NSAttributedString(string: text, attributes: [
            .foregroundColor: NSColor.placeholderTextColor, .font: NSFont.systemFont(ofSize: 13),
        ])
    }

    private func updatePillColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let tint = scope?.color ?? .controlAccentColor
            pill.layer?.backgroundColor = tint.withAlphaComponent(0.2).cgColor
            pillDot.layer?.backgroundColor = tint.cgColor
            pillLabel.textColor = .labelColor
        }
    }

    /// Offers the folder or group whose name starts with, or else contains,
    /// what is typed.
    private func refreshSuggestion() {
        let typed = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard scope == nil, !typed.isEmpty, let scopes = scopes?() else {
            suggestion = nil
            hint.isHidden = true
            return
        }
        suggestion = scopes.first { $0.name.lowercased().hasPrefix(typed) }
            ?? (typed.count >= 2 ? scopes.first { $0.name.lowercased().contains(typed) } : nil)
        hint.isHidden = suggestion == nil
        if let suggestion {
            hint.stringValue = String(format: NSLocalizedString("tabManager.search.scopeHint", value: "⇥ Search in %@",
                comment: "Floating Tabs panel - hint that pressing Tab narrows the search to a folder or tab group; %@ is its name"),
                suggestion.name)
        }
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        refreshSuggestion()
        onChange?(query, scope)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertTab(_:)):
            guard let suggestion else { return true }
            textField.stringValue = ""
            setScope(suggestion)
            refreshSuggestion()
            onChange?(query, scope)
            return true
        case #selector(NSResponder.deleteBackward(_:)):
            guard query.isEmpty, scope != nil else { return false }
            setScope(nil)
            onChange?(query, scope)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            onSubmit?()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if !query.isEmpty || scope != nil {
                reset()
                onChange?(query, scope)
            } else {
                onCancel?()
            }
            return true
        case #selector(NSResponder.moveDown(_:)):
            onMove?(1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            onMove?(-1)
            return true
        default:
            return false
        }
    }
}
