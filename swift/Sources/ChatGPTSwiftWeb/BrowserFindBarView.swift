import AppKit

/// Native AppKit page-find bar anchored below the window titlebar safe area.
@MainActor
final class BrowserFindBarView: NSVisualEffectView, NSSearchFieldDelegate {
    var onQueryChanged: ((String) -> Void)?
    var onFindNext: ((String) -> Void)?
    var onFindPrevious: ((String) -> Void)?
    var onClose: (() -> Void)?

    private let searchField = NSSearchField()
    private let statusLabel = NSTextField(labelWithString: "")
    private let previousButton = NSButton()
    private let nextButton = NSButton()
    private let closeButton = NSButton()

    var query: String {
        searchField.stringValue
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .headerView
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true

        searchField.placeholderString = "在页面中查找…"
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        searchField.controlSize = .small
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setAccessibilityLabel("在页面中查找")

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        configureIconButton(previousButton, symbol: "chevron.up", label: "查找上一个", action: #selector(findPreviousPressed))
        configureIconButton(nextButton, symbol: "chevron.down", label: "查找下一个", action: #selector(findNextPressed))
        configureIconButton(closeButton, symbol: "xmark", label: "关闭查找栏", action: #selector(closePressed))

        let stack = NSStackView(views: [searchField, statusLabel, previousButton, nextButton, closeButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            searchField.widthAnchor.constraint(equalToConstant: 210),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func activate(in window: NSWindow?) {
        isHidden = false
        window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }

    func deactivate() {
        isHidden = true
        statusLabel.stringValue = ""
    }

    func updateMatchStatus(found: Bool, hasQuery: Bool) {
        if !hasQuery {
            statusLabel.stringValue = ""
            statusLabel.textColor = .secondaryLabelColor
        } else if found {
            statusLabel.stringValue = "已找到"
            statusLabel.textColor = .secondaryLabelColor
        } else {
            statusLabel.stringValue = "未找到"
            statusLabel.textColor = .systemRed
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        let current = searchField.stringValue
        if current.isEmpty {
            statusLabel.stringValue = ""
        }
        onQueryChanged?(current)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onClose?()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let shifted = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            if shifted {
                onFindPrevious?(searchField.stringValue)
            } else {
                onFindNext?(searchField.stringValue)
            }
            return true
        }
        return false
    }

    private func configureIconButton(_ button: NSButton, symbol: String, label: String, action: Selector) {
        button.bezelStyle = .texturedRounded
        button.isBordered = true
        button.showsBorderOnlyWhileMouseInside = true
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        button.imagePosition = .imageOnly
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 24),
            button.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    @objc private func findPreviousPressed() {
        onFindPrevious?(searchField.stringValue)
    }

    @objc private func findNextPressed() {
        onFindNext?(searchField.stringValue)
    }

    @objc private func closePressed() {
        onClose?()
    }
}
