import AppKit

@MainActor
final class DownloadCenterWindowController: NSWindowController {
    private let center: DownloadCenter
    private var profileID: String
    private let rows = NSStackView()
    private let clearButton = NSButton(title: "清除已结束的记录", target: nil, action: nil)
    private var observer: NSObjectProtocol?

    init(center: DownloadCenter, profileID: String) {
        self.center = center
        self.profileID = profileID
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 570, height: 440),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "下载中心"
        window.minSize = NSSize(width: 450, height: 300)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let document = DownloadListDocument()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 14
        rows.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 18, right: 18)
        rows.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(rows)
        clearButton.target = self
        clearButton.action = #selector(clearHistory)
        clearButton.bezelStyle = .rounded
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        guard let content = window.contentView else { return }
        content.addSubview(scroll)
        content.addSubview(clearButton)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor), scroll.bottomAnchor.constraint(equalTo: clearButton.topAnchor, constant: -10),
            clearButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18), clearButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            rows.leadingAnchor.constraint(equalTo: document.leadingAnchor), rows.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            rows.topAnchor.constraint(equalTo: document.topAnchor), rows.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        observer = NotificationCenter.default.addObserver(forName: .chatGPTSwiftDownloadCenterDidChange, object: center, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.render() }
        }
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func updateProfileID(_ profileID: String) {
        guard self.profileID != profileID else { return }
        self.profileID = profileID
        render()
    }

    func render() {
        let records = center.records.filter { $0.profileID == profileID }
        clearButton.isEnabled = records.contains { $0.state != .downloading }
        // Keep existing controls/focus while progress changes. Rebuild only when the row identities change.
        let existing = rows.arrangedSubviews.compactMap { $0 as? DownloadRow }
        if !records.isEmpty, existing.map(\.id) == records.map(\.id) {
            zip(existing, records).forEach { $0.0.update($0.1) }
            return
        }
        rows.arrangedSubviews.forEach { rows.removeArrangedSubview($0); $0.removeFromSuperview() }
        if records.isEmpty {
            let emptyLabel = NSTextField(wrappingLabelWithString: "暂无下载。完成的文件保存在“下载”文件夹，最近 20 项记录会显示在这里。")
            emptyLabel.textColor = .secondaryLabelColor
            rows.addArrangedSubview(emptyLabel)
        }
        for record in records {
            let row = DownloadRow(record: record, center: center)
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -36).isActive = true
        }
    }

    @objc private func clearHistory() { center.clearFinished(profileID: profileID) }
}

private final class DownloadListDocument: NSView { override var isFlipped: Bool { true } }

@MainActor
private final class DownloadRow: NSStackView {
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    let id: UUID
    private var record: DownloadRecord
    private let center: DownloadCenter
    private let title = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let openButton = NSButton(title: "打开", target: nil, action: nil)
    private let reveal = NSButton(title: "在 Finder 中显示", target: nil, action: nil)
    private let copy = NSButton(title: "复制路径", target: nil, action: nil)
    private let retry = NSButton(title: "重试", target: nil, action: nil)
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)
    private var copyFeedbackWorkItem: DispatchWorkItem?

    init(record: DownloadRecord, center: DownloadCenter) {
        id = record.id
        self.record = record
        self.center = center
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        progress.style = .bar
        progress.minValue = 0
        progress.maxValue = 1
        progress.controlSize = .small
        addArrangedSubview(title)
        addArrangedSubview(status)
        addArrangedSubview(progress)
        let actions = NSStackView(views: [openButton, reveal, copy, retry, cancelButton])
        actions.spacing = 8
        addArrangedSubview(actions)
        for (button, selector) in [
            (openButton, #selector(openFile)),
            (reveal, #selector(revealFile)),
            (copy, #selector(copyPath)),
            (retry, #selector(retryDownload)),
            (cancelButton, #selector(cancelDownload)),
        ] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = selector
        }
        title.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        status.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        progress.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        update(record)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ record: DownloadRecord) {
        self.record = record
        title.stringValue = record.filename
        let timeText = Self.timeFormatter.string(from: record.completedAt ?? record.createdAt)
        let sizeText = Self.formattedSize(received: record.receivedBytes, expected: record.expectedBytes, state: record.state)
        switch record.state {
        case .downloading:
            let base = record.progress.map { "正在下载 \(Int($0 * 100))%" } ?? "正在下载…"
            status.stringValue = [base, sizeText].compactMap { $0 }.joined(separator: " · ")
        case .completed:
            status.stringValue = ["已完成", sizeText, timeText].compactMap { $0 }.joined(separator: " · ")
        case .failed:
            status.stringValue = [record.errorMessage ?? "下载失败", timeText].joined(separator: " · ")
        case .canceled:
            status.stringValue = ["下载已取消，请回原页面重新下载", timeText].joined(separator: " · ")
        }
        progress.isHidden = record.state != .downloading
        progress.isIndeterminate = record.progress == nil
        progress.doubleValue = record.progress ?? 0
        if record.state == .downloading && record.progress == nil { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        openButton.isHidden = record.path == nil
        reveal.isHidden = record.path == nil
        copy.isHidden = record.path == nil
        retry.isHidden = record.state != .failed || !center.canRetry(id: record.id)
        cancelButton.isHidden = record.state != .downloading || !center.canCancel(id: record.id)

        openButton.setAccessibilityLabel("打开：\(record.filename)")
        reveal.setAccessibilityLabel("在 Finder 中显示：\(record.filename)")
        copy.setAccessibilityLabel("复制路径：\(record.filename)")
        retry.setAccessibilityLabel("重试：\(record.filename)")
        cancelButton.setAccessibilityLabel("取消：\(record.filename)")
    }

    private static func formattedSize(received: Int64, expected: Int64?, state: DownloadRecord.State) -> String? {
        switch state {
        case .downloading:
            if let expected, expected > 0 {
                return "\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: expected, countStyle: .file))"
            }
            return received > 0 ? ByteCountFormatter.string(fromByteCount: received, countStyle: .file) : nil
        case .completed:
            let bytes = expected ?? received
            return bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : nil
        case .failed, .canceled:
            return nil
        }
    }

    @objc private func openFile() {
        guard let path = record.path else { return }
        guard FileManager.default.fileExists(atPath: path) else { status.stringValue = "文件已移动或删除"; return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func revealFile() {
        guard let path = record.path else { return }
        guard FileManager.default.fileExists(atPath: path) else { status.stringValue = "文件已移动或删除"; return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    @objc private func copyPath() {
        guard let path = record.path else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        copyFeedbackWorkItem?.cancel()
        copy.title = "已复制"
        let work = DispatchWorkItem { [weak self] in
            self?.copy.title = "复制路径"
        }
        copyFeedbackWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    @objc private func retryDownload() { _ = center.retry(id: id) }
    @objc private func cancelDownload() { center.cancel(id: id) }
}
