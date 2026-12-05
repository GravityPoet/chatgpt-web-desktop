import AppKit
import ChatGPTSwiftWebCore

struct AppSettingsState {
    let appVersion: String
    let currentProfileName: String
    let startupProfileName: String
    let homepage: String
    let promptDraftRestoreEnabled: Bool
    let promptDraftSummary: String
    let backgroundCompletionNotificationsEnabled: Bool
    let notificationPermissionStatus: String
    let profileIsolation: String
    let fingerprintName: String
    let enhancedPrivacyEnabled: Bool
    let webRTCProtectionEnabled: Bool
    let rejectNonEssentialCookiesEnabled: Bool
    let keepThirdPartyLinksInApp: Bool
    let windowTitleDisplayMode: WindowTitleDisplayMode
    let notesAutomationStatus: String
    let updateStatus: String
    let distributionStatus: String
    var autoOpenFinderAfterDownload: Bool = false
    var networkStatus: String = "未检查"
    var quickWindowEnabled: Bool = false
    var quickWindowShortcut: String = "⇧⌘空格"
    var conversationNavigatorEnabled: Bool = true
    var hasCurrentDrafts: Bool = false
    var notificationSettingsActionNeeded: Bool = false
    var hasCustomHomepage: Bool = false
}

struct AppSettingsCallbacks {
    let setPromptDraftRestore: (Bool) -> Void
    let setBackgroundCompletionNotifications: (Bool) -> Void
    let setWebRTCProtection: (Bool) -> Void
    let setRejectNonEssentialCookies: (Bool) -> Void
    let setThirdPartyLinksInApp: (Bool) -> Void
    let setWindowTitleDisplayMode: (WindowTitleDisplayMode) -> Void
    let setEnhancedPrivacy: (Bool) -> Void
    let openNotesAutomationPrivacy: () -> Void
    let showDiagnostics: () -> Void
    let checkForUpdates: () -> Void
    let openReleasePage: () -> Void
    var setAutoOpenFinderAfterDownload: (Bool) -> Void = { _ in }
    var clearCurrentDraft: () -> Void = {}
    var setQuickWindowEnabled: (Bool) -> Void = { _ in }
    var setQuickWindowShortcut: (QuickWindowShortcut) -> Void = { _ in }
    var showDownloads: @MainActor () -> Void = {}
    var setConversationNavigatorEnabled: (Bool) -> Void = { _ in }
    var openNotificationSettings: () -> Void = {}
    var setCustomHomepage: () -> Void = {}
    var resetHomepage: () -> Void = {}
}

final class AppSettingsWindowController: NSWindowController {
    private enum Section: Int, CaseIterable {
        case general
        case quickWindow
        case privacy
        case notes
        case distribution

        var title: String {
            switch self {
            case .general:
                return "通用"
            case .quickWindow:
                return "快速窗口"
            case .privacy:
                return "隐私"
            case .notes:
                return "备忘录"
            case .distribution:
                return "更新与分发"
            }
        }

        var symbolName: String {
            switch self {
            case .general:
                return "gearshape"
            case .quickWindow:
                return "bolt.horizontal.circle"
            case .privacy:
                return "hand.raised"
            case .notes:
                return "note.text"
            case .distribution:
                return "arrow.down.circle"
            }
        }
    }

    private var state: AppSettingsState
    private let callbacks: AppSettingsCallbacks
    private var selectedSection = Section.general
    private let sidebarStack = NSStackView()
    private let contentStack = NSStackView()
    let contentScrollView = NSScrollView()
    private var sectionButtons: [NSButton] = []
    private var shortcutRecorderButton: ShortcutRecorderButton?

    init(state: AppSettingsState, callbacks: AppSettingsCallbacks) {
        self.state = state
        self.callbacks = callbacks

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "设置"
        window.minSize = NSSize(width: 680, height: 500)
        window.isReleasedWhenClosed = false
        if #available(macOS 11.0, *) {
            window.toolbarStyle = .unifiedCompact
        }

        super.init(window: window)
        setupContent()
        render(preserveScroll: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(state: AppSettingsState) {
        self.state = state
        // Never tear down the shortcut recorder while the user is actively recording a keystroke.
        if selectedSection == .quickWindow, shortcutRecorderButton?.isRecording == true {
            return
        }
        render(preserveScroll: true)
    }

    override func showWindow(_ sender: Any?) {
        window?.centerSettingsWindowBeforeFirstShow()
        super.showWindow(sender)
    }

    private func setupContent() {
        guard let contentView = window?.contentView else {
            return
        }

        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)

        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.state = .active
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sidebar)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(divider)

        sidebarStack.orientation = .vertical
        sidebarStack.alignment = .leading
        sidebarStack.spacing = 4
        sidebarStack.edgeInsets = NSEdgeInsets(top: 14, left: 10, bottom: 14, right: 10)
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarStack)

        for section in Section.allCases {
            let button = NSButton(title: " " + section.title, target: self, action: #selector(selectSection(_:)))
            button.tag = section.rawValue
            button.isBordered = false
            button.alignment = .left
            button.imagePosition = .imageLeading
            button.image = NSImage(systemSymbolName: section.symbolName, accessibilityDescription: section.title)
            button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            button.setButtonType(.momentaryChange)
            button.wantsLayer = true
            button.layer?.cornerRadius = 6
            button.translatesAutoresizingMaskIntoConstraints = false
            button.heightAnchor.constraint(equalToConstant: 30).isActive = true
            button.widthAnchor.constraint(equalToConstant: 140).isActive = true
            sidebarStack.addArrangedSubview(button)
            sectionButtons.append(button)
        }

        let contentArea = NSView()
        contentArea.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(contentArea)

        contentScrollView.borderType = .noBorder
        contentScrollView.drawsBackground = false
        contentScrollView.hasVerticalScroller = true
        contentScrollView.autohidesScrollers = true
        contentScrollView.translatesAutoresizingMaskIntoConstraints = false
        contentArea.addSubview(contentScrollView)

        let contentDocument = FlippedDocumentView()
        contentDocument.translatesAutoresizingMaskIntoConstraints = false
        contentScrollView.documentView = contentDocument

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 12
        contentStack.edgeInsets = NSEdgeInsets(top: 22, left: 28, bottom: 24, right: 28)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentDocument.addSubview(contentStack)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            root.topAnchor.constraint(equalTo: contentView.topAnchor),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 162),

            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            sidebarStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarStack.topAnchor.constraint(equalTo: sidebar.topAnchor),

            contentArea.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            contentArea.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentArea.topAnchor.constraint(equalTo: root.topAnchor),
            contentArea.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            contentScrollView.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor),
            contentScrollView.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor),
            contentScrollView.topAnchor.constraint(equalTo: contentArea.topAnchor),
            contentScrollView.bottomAnchor.constraint(equalTo: contentArea.bottomAnchor),

            contentDocument.leadingAnchor.constraint(equalTo: contentScrollView.contentView.leadingAnchor),
            contentDocument.trailingAnchor.constraint(equalTo: contentScrollView.contentView.trailingAnchor),
            contentDocument.topAnchor.constraint(equalTo: contentScrollView.contentView.topAnchor),
            contentDocument.widthAnchor.constraint(equalTo: contentScrollView.contentView.widthAnchor),

            contentStack.leadingAnchor.constraint(equalTo: contentDocument.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: contentDocument.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: contentDocument.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: contentDocument.bottomAnchor)
        ])
    }

    @objc private func selectSection(_ sender: NSButton) {
        guard let section = Section(rawValue: sender.tag) else {
            return
        }
        selectedSection = section
        render(preserveScroll: false)
    }

    private func render(preserveScroll: Bool) {
        let savedOrigin = preserveScroll ? contentScrollView.contentView.bounds.origin : .zero

        for (index, button) in sectionButtons.enumerated() {
            let section = Section(rawValue: index)
            let isSelected = section == selectedSection
            button.title = "  \(section?.title ?? "")"
            button.font = .systemFont(ofSize: 13, weight: isSelected ? .semibold : .regular)
            button.contentTintColor = isSelected ? .controlAccentColor : .secondaryLabelColor
            button.layer?.backgroundColor = isSelected
                ? NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
                : NSColor.clear.cgColor
            button.setAccessibilityValue(isSelected ? "已选中" : "未选中")
        }

        shortcutRecorderButton = nil
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        switch selectedSection {
        case .general:
            renderGeneral()
        case .quickWindow:
            renderQuickWindow()
        case .privacy:
            renderPrivacy()
        case .notes:
            renderNotes()
        case .distribution:
            renderDistribution()
        }

        if preserveScroll {
            contentScrollView.documentView?.layoutSubtreeIfNeeded()
            contentScrollView.contentView.scroll(to: savedOrigin)
            contentScrollView.reflectScrolledClipView(contentScrollView.contentView)
        } else {
            contentScrollView.contentView.scroll(to: .zero)
            contentScrollView.reflectScrolledClipView(contentScrollView.contentView)
        }
    }

    private func renderGeneral() {
        addHeader("通用", "主窗口加载 chatgpt.com，原生层负责多账号空间隔离、草稿保护、下载、查找与系统集成。")
        addKeyValue("版本", state.appVersion)
        addKeyValue("当前账号空间", state.currentProfileName)
        addKeyValue("启动默认空间", state.startupProfileName)
        addKeyValue("当前空间首页", state.homepage)

        let homepageRow = makeHorizontalRow([
            makeButton("自定义首页…", action: #selector(setCustomHomepage(_:))),
            makeButton("恢复默认首页", action: #selector(resetHomepage(_:)), enabled: state.hasCustomHomepage),
        ])
        contentStack.addArrangedSubview(homepageRow)

        addToggle(
            "在本机保留输入草稿",
            detail: "仅在普通聊天和工作模式按会话保存到本机私有文件（保留最近 30 条 / 30 天），临时聊天和无痕窗口不保存草稿。",
            state: state.promptDraftRestoreEnabled,
            action: #selector(togglePromptDraftRestore(_:))
        )
        addKeyValue("当前草稿", state.promptDraftSummary)
        contentStack.addArrangedSubview(
            makeButton("清除当前空间草稿", action: #selector(clearCurrentDraft(_:)), enabled: state.hasCurrentDrafts)
        )
        addToggle(
            "显示左侧对话问题导航",
            detail: "在长对话左侧显示问题索引刻度，悬停预览、点击快速跳转；关闭后立即隐藏且不读取额外历史分页。",
            state: state.conversationNavigatorEnabled,
            action: #selector(toggleConversationNavigator(_:))
        )
        addToggle(
            "后台完成通知",
            detail: "窗口不在前台时，如果网页状态显示 ChatGPT 回复完成，则发送 macOS 通知；点击通知可直接回到窗口。",
            state: state.backgroundCompletionNotificationsEnabled,
            action: #selector(toggleBackgroundCompletionNotifications(_:))
        )
        addKeyValue("通知权限", state.notificationPermissionStatus)
        if state.notificationSettingsActionNeeded {
            addActionButton("打开系统通知设置", action: #selector(openNotificationSettings(_:)))
        }
        addToggle(
            "下载完成后自动打开 Finder",
            detail: "默认关闭。完成后仅显示应用内提示，可在下载中心随时打开或定位文件。",
            state: state.autoOpenFinderAfterDownload,
            action: #selector(toggleAutoOpenFinder(_:))
        )
        addKeyValue("网络状态", state.networkStatus)
        addKeyValue("数据隔离", state.profileIsolation)
        contentStack.addArrangedSubview(makeHorizontalRow([
            makeButton("打开诊断", action: #selector(showDiagnostics(_:))),
            makeButton("打开下载中心", action: #selector(showDownloads(_:))),
        ]))
    }

    private func renderQuickWindow() {
        addHeader("快速窗口", "默认关闭。启用后可用全局快捷键呼出或收起悬浮轻量窗口，直接输入、发送并阅读回复。")
        addToggle(
            "启用快速窗口",
            detail: "首次使用时加载页面，沿用当前账号空间；再次按下快捷键可快速收起，按 Esc 也可关闭窗口。",
            state: state.quickWindowEnabled,
            action: #selector(toggleQuickWindow(_:))
        )
        let recorder = ShortcutRecorderButton(shortcut: QuickWindowPreferences.shortcut) { [weak self] shortcut in
            self?.callbacks.setQuickWindowShortcut(shortcut)
        }
        recorder.isEnabled = state.quickWindowEnabled
        shortcutRecorderButton = recorder
        contentStack.addArrangedSubview(recorder)
        addKeyValue("当前快捷键", state.quickWindowShortcut)
        addKeyValue("快捷键状态", QuickWindowHotKey.shared.statusText)
    }

    private func renderPrivacy() {
        addHeader("隐私", "这些设置会立即写入本机偏好，并应用到窗口标题、工具栏或当前空间的隐私策略。")
        addWindowTitleDisplayOptions()
        addToggle(
            "WebRTC 防护",
            detail: "关闭 WebRTC 构造器暴露；会重建当前 WebView 才能完整生效。",
            state: state.webRTCProtectionEnabled,
            action: #selector(toggleWebRTC(_:))
        )
        addToggle(
            "默认拒绝 ChatGPT 非必要 Cookie",
            detail: "默认开启。为每个隔离空间预置 ChatGPT 官方 Consent Cookie 的拒绝值，保留登录、安全和功能所需 Cookie；关闭时只清理本 App 预置的四个 Consent Cookie。",
            state: state.rejectNonEssentialCookiesEnabled,
            action: #selector(toggleRejectNonEssentialCookies(_:))
        )
        addToggle(
            "第三方链接在 App 内打开",
            detail: "关闭后，用户点击的非 OpenAI 链接会交给系统浏览器。",
            state: state.keepThirdPartyLinksInApp,
            action: #selector(toggleThirdPartyLinks(_:))
        )
        addToggle(
            "增强隐私模式（当前空间）",
            detail: "开启 GPC、追踪参数清理、Referrer 降级等当前空间策略。",
            state: state.enhancedPrivacyEnabled,
            action: #selector(toggleEnhancedPrivacy(_:))
        )
        addKeyValue("指纹预设", state.fingerprintName)
    }

    private func addWindowTitleDisplayOptions() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: "账号标识显示（工具栏与窗口标题）")
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor
        stack.addArrangedSubview(titleLabel)

        for (index, mode) in WindowTitleDisplayMode.allCases.enumerated() {
            let button = NSButton(
                radioButtonWithTitle: Self.windowTitleOptionLabel(mode),
                target: self,
                action: #selector(selectWindowTitleDisplayMode(_:))
            )
            button.tag = index
            button.state = state.windowTitleDisplayMode == mode ? .on : .off
            button.font = .systemFont(ofSize: 13, weight: .regular)
            stack.addArrangedSubview(button)
        }

        let detailLabel = wrappingLabel(
            "默认不显示账号信息。账号名称模式会把纯邮箱自动缩短为 @ 前面的部分，但该部分仍可能包含姓名或手机号。",
            color: .secondaryLabelColor
        )
        detailLabel.font = .systemFont(ofSize: 12, weight: .regular)
        stack.addArrangedSubview(detailLabel)
        contentStack.addArrangedSubview(stack)
    }

    private static func windowTitleOptionLabel(_ mode: WindowTitleDisplayMode) -> String {
        switch mode {
        case .appNameOnly:
            return "仅显示 ChatGPT Swift"
        case .profileName:
            return "显示账号空间名称"
        case .fullProfileName:
            return "显示完整邮箱"
        }
    }

    private func renderNotes() {
        addHeader("备忘录", "使用 ⌘⌥N 读取 Apple Notes 列表中当前选中的第一条备忘录标题和正文（超长内容会截断），并插入网页输入框；不会自动发送，也不读取 IDE、Terminal 或代码工程。")
        addKeyValue("自动化权限", state.notesAutomationStatus)
        addActionButton("打开系统自动化设置", action: #selector(openNotesAutomationPrivacy(_:)))
    }

    private func renderDistribution() {
        addHeader("更新与分发", "当前版本采用本机统一自签名，可通过 GitHub Releases 一键检查 ChatGPT Swift 新版本；如需全自动后台更新，需另行配置 Developer ID 签名与 Sparkle Appcast。")
        addKeyValue("更新状态", state.updateStatus)
        addKeyValue("签名策略", state.distributionStatus)
        let buttonRow = makeHorizontalRow([
            makeButton("检查更新", action: #selector(checkForUpdates(_:))),
            makeButton("打开发行页", action: #selector(openReleasePage(_:))),
        ])
        contentStack.addArrangedSubview(buttonRow)
    }

    private func addHeader(_ title: String, _ detail: String) {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(titleLabel)

        let detailLabel = wrappingLabel(detail, color: .secondaryLabelColor)
        contentStack.addArrangedSubview(detailLabel)

        addSpacer(height: 4)
    }

    private func addKeyValue(_ key: String, _ value: String) {
        let row = NSStackView()
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 3
        row.translatesAutoresizingMaskIntoConstraints = false

        let keyLabel = NSTextField(labelWithString: key)
        keyLabel.font = .systemFont(ofSize: 12, weight: .medium)
        keyLabel.textColor = .secondaryLabelColor

        let valueLabel = wrappingLabel(value, color: .labelColor)
        valueLabel.font = .systemFont(ofSize: 13, weight: .regular)

        row.addArrangedSubview(keyLabel)
        row.addArrangedSubview(valueLabel)
        contentStack.addArrangedSubview(row)
    }

    private func addToggle(_ title: String, detail: String, state: Bool, action: Selector) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        let button = NSButton(checkboxWithTitle: title, target: self, action: action)
        button.state = state ? .on : .off
        button.font = .systemFont(ofSize: 13, weight: .regular)
        button.translatesAutoresizingMaskIntoConstraints = false

        let detailLabel = wrappingLabel(detail, color: .secondaryLabelColor)
        detailLabel.font = .systemFont(ofSize: 12, weight: .regular)

        stack.addArrangedSubview(button)
        stack.addArrangedSubview(detailLabel)
        contentStack.addArrangedSubview(stack)
    }

    private func addActionButton(_ title: String, action: Selector) {
        contentStack.addArrangedSubview(makeButton(title, action: action))
    }

    private func makeHorizontalRow(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func makeButton(_ title: String, action: Selector, enabled: Bool = true) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.isEnabled = enabled
        return button
    }

    private func wrappingLabel(_ text: String, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.textColor = color
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byWordWrapping
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func addSpacer(height: CGFloat) {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.heightAnchor.constraint(equalToConstant: height).isActive = true
        contentStack.addArrangedSubview(spacer)
    }

    @objc private func toggleAutoOpenFinder(_ sender: NSButton) { callbacks.setAutoOpenFinderAfterDownload(sender.state == .on) }

    @objc private func clearCurrentDraft(_ sender: Any?) { callbacks.clearCurrentDraft() }

    @objc private func toggleQuickWindow(_ sender: NSButton) { callbacks.setQuickWindowEnabled(sender.state == .on) }

    @objc private func toggleConversationNavigator(_ sender: NSButton) { callbacks.setConversationNavigatorEnabled(sender.state == .on) }

    @objc private func openNotificationSettings(_ sender: Any?) { callbacks.openNotificationSettings() }

    @objc private func setCustomHomepage(_ sender: Any?) { callbacks.setCustomHomepage() }

    @objc private func resetHomepage(_ sender: Any?) { callbacks.resetHomepage() }

    @objc private func showDownloads(_ sender: Any?) { callbacks.showDownloads() }

    @objc private func toggleWebRTC(_ sender: NSButton) {
        callbacks.setWebRTCProtection(sender.state == .on)
    }

    @objc private func toggleRejectNonEssentialCookies(_ sender: NSButton) {
        callbacks.setRejectNonEssentialCookies(sender.state == .on)
    }

    @objc private func togglePromptDraftRestore(_ sender: NSButton) {
        callbacks.setPromptDraftRestore(sender.state == .on)
    }

    @objc private func toggleBackgroundCompletionNotifications(_ sender: NSButton) {
        callbacks.setBackgroundCompletionNotifications(sender.state == .on)
    }

    @objc private func toggleThirdPartyLinks(_ sender: NSButton) {
        callbacks.setThirdPartyLinksInApp(sender.state == .on)
    }

    @objc private func selectWindowTitleDisplayMode(_ sender: NSButton) {
        guard WindowTitleDisplayMode.allCases.indices.contains(sender.tag) else {
            return
        }
        callbacks.setWindowTitleDisplayMode(WindowTitleDisplayMode.allCases[sender.tag])
    }

    @objc private func toggleEnhancedPrivacy(_ sender: NSButton) {
        callbacks.setEnhancedPrivacy(sender.state == .on)
    }

    @objc private func openNotesAutomationPrivacy(_ sender: Any?) {
        callbacks.openNotesAutomationPrivacy()
    }

    @objc private func showDiagnostics(_ sender: Any?) {
        callbacks.showDiagnostics()
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        callbacks.checkForUpdates()
    }

    @objc private func openReleasePage(_ sender: Any?) {
        callbacks.openReleasePage()
    }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private extension NSWindow {
    func centerSettingsWindowBeforeFirstShow() {
        guard !isVisible else {
            return
        }
        center()
    }
}
