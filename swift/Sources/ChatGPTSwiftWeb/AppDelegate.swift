import AppKit
import ChatGPTSwiftWebCore
import CryptoKit
import Darwin
import Foundation
import OSLog
import Sparkle
import UniformTypeIdentifiers
import UserNotifications
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    var mainController: BrowserWindowController?
    var quickController: BrowserWindowController?
    var notesReadInProgress = false
    private var incognitoControllers: [BrowserWindowController] = []
    private var keyMonitor: Any?
    private var diagnosticsRefreshObserver: NSObjectProtocol?
    private var profilesMenu: NSMenu?
    private var privacyMenu: NSMenu?
    private var webRTCProtectionItem: NSMenuItem?
    private var enhancedPrivacyItem: NSMenuItem?
    private var settingsWindowController: AppSettingsWindowController?
    private var diagnosticsWindowController: DiagnosticsWindowController?
    private var updateCheckStatus = "尚未检查；点击“检查更新”查看 GitHub Releases 最新版本。"
    private var latestReleaseURL: URL?
    private var didFinishLaunchingAt: Date?
    private var previousRunSummary = "未记录"
    private var notificationPermissionStatus = "未检查"
    private var notificationPermissionDenied = false
    private let performanceMonitor = ProcessPerformanceMonitor()
    private let completionNotificationService = CompletionNotificationService(
        scheduler: SystemCompletionNotificationScheduler()
    )
    private var sparkleUpdaterController: SPUStandardUpdaterController?
    private var sparkleStatus = "手动检查模式（本机统一自签名，通过 GitHub Releases 检查更新）"
    private(set) var profileMutationInProgress = false
    private var profileSwitchInProgress = false
    private var cookieConsentMutationGeneration = 0
    /// Tracks asynchronous consent-cookie mutations started from settings. Destructive profile
    /// operations drain this group before removing a WebKit data store so late callbacks cannot
    /// recreate data in a store that was just deleted.
    private let cookieConsentOperationGroup = DispatchGroup()
    private enum PendingDataMutationKind {
        static let deleteProfile = "delete-profile"
        static let resetDefault = "reset-default"
        static let burn = "burn"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        RemoteImageLoader.cleanupStaleTemporaryFiles()
        let smokeTestRun = SmokeTestEnvironment.isEnabled
        didFinishLaunchingAt = Date()
        if smokeTestRun {
            previousRunSummary = "smoke test run"
        } else {
            capturePreviousRunState()
            markRunStarted()
        }
        performanceMonitor.start()
        NetworkStatusMonitor.shared.start()
        UNUserNotificationCenter.current().delegate = self
        refreshNotificationPermissionStatus()
        NSApp.setActivationPolicy(.regular)
        buildMenu()
        configureSparkleUpdaterIfAvailable()
        installKeyboardZoomShortcuts()
        if !smokeTestRun { configureQuickWindowHotKey() }
        let needsIsolationFallbackNotice = smokeTestRun ? false : reconcileProfileIsolationOnLaunch()
        let pendingMutation = !smokeTestRun && ProfileStore.pendingDataMutation != nil
        if !smokeTestRun && !pendingMutation {
            do {
                try ProfileStore.selectStartupProfile(requestDeviceSpace: CommandLine.arguments.contains("--use-device-protected-space"))
            } catch { reportSpaceOpenFailure(error); return }
            ProfileStore.ensurePrivacyBaseline()
            _ = ProfileStore.cleanupOrphanedMetadata()
            for profile in ProfileStore.loadProfiles() {
                PromptDraftStore.migrateLegacyDefaultsIfNeeded(for: profile.id)
            }
        }

        let profile = smokeTestRun || pendingMutation ? nil : ProfileStore.currentProfile()
        let controller: BrowserWindowController
        do {
            controller = try BrowserWindowController(
                opening: smokeTestRun
                    ? chatGPTURL
                    : (pendingMutation ? nil : ProfileStore.homepageURL(for: profile?.id ?? defaultProfileID)),
                title: profile.map(mainWindowTitle(for:)) ?? (pendingMutation ? "正在恢复空间数据…" : "ChatGPT Swift Smoke Test"),
                isPopup: false,
                persistent: !smokeTestRun && !pendingMutation,
                profileID: profile?.id
            )
        } catch {
            reportSpaceOpenFailure(error)
            return
        }
        mainController = controller
        diagnosticsRefreshObserver = NotificationCenter.default.addObserver(
            forName: .chatGPTSwiftDiagnosticsDidRefresh,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.diagnosticsWindowController?.window?.isVisible == true else { return }
            self.diagnosticsWindowController?.update(state: self.makeDiagnosticsState())
        }
        if !pendingMutation {
            controller.show()
            if profile?.deviceWebCrypto != nil {
                browserLogger.notice("Device-protected main window opened with WebCrypto delegate")
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        if pendingMutation {
            reconcilePendingDataMutation()
        }
        if !pendingMutation {
            scheduleSmokeTestIfRequested()
        }

        if !smokeTestRun,
           BrowserPerformancePolicy.shouldRefreshExitTimezoneCache(
               hasExplicitFingerprint: ProfileStore.fingerprint(for: profile?.id) != nil
           ) {
            refreshExitTimezoneCache()
        }

        if needsIsolationFallbackNotice {
            DispatchQueue.main.async { [weak self] in
                self?.presentIsolationFallbackNotice()
            }
        }
    }

    private func reconcileProfileIsolationOnLaunch() -> Bool {
        if #available(macOS 14.0, *) {
            return false
        }
        let currentID = ProfileStore.currentProfileID()
        guard currentID != defaultProfileID else {
            return false
        }
        ProfileStore.setCurrentProfileID(defaultProfileID)
        return true
    }

    /// Completes a destructive data operation that was journaled before WebKit was asked to
    /// mutate a persistent store. The journal is intentionally tiny and contains only an operation
    /// kind plus profile ID; it lets a crash between WebKit and UserDefaults converge safely on the
    /// next launch instead of leaving a ghost profile or stale metadata.
    private func reconcilePendingDataMutation() {
        guard let pending = ProfileStore.pendingDataMutation else {
            return
        }
        guard ProfileStore.deviceProfileInventoryReadable else { reportSpaceOpenFailure(); return }

        switch pending.kind {
        case PendingDataMutationKind.deleteProfile:
            reconcilePendingProfileDeletion(profileID: pending.profileID)
        case PendingDataMutationKind.resetDefault:
            reconcilePendingDefaultReset()
        case PendingDataMutationKind.burn:
            reconcilePendingBurn(profileID: pending.profileID)
        default:
            ProfileStore.clearPendingDataMutation()
            rebuildMainController()
        }
    }

    private func reconcilePendingProfileDeletion(profileID: String) {
        guard #available(macOS 14.0, *) else {
            ProfileStore.clearPendingDataMutation()
            rebuildMainController()
            return
        }
        guard profileID != defaultProfileID,
              let identifier = UUID(uuidString: profileID) else {
            ProfileStore.clearPendingDataMutation()
            rebuildMainController()
            return
        }
        guard profileID != ProfileStore.fallbackProfileID, ProfileStore.loadProfiles().contains(where: { $0.id == profileID }) else {
            ProfileStore.clearPendingDataMutation()
            rebuildMainController()
            return
        }

        profileMutationInProgress = true
        waitForCookieConsentOperations { [weak self] in
            guard let self, self.profileMutationInProgress else { return }
            BrowserWindowController.disposeControllers(for: profileID) { [weak self] in
                guard let self else { return }
                let wasCurrent = ProfileStore.currentProfileID() == profileID
                if wasCurrent {
                    ProfileStore.setCurrentProfileID(ProfileStore.fallbackProfileID)
                    self.rebuildMainController()
                }
                WKWebsiteDataStore.remove(forIdentifier: identifier) { [weak self] error in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if let error {
                            if wasCurrent {
                                ProfileStore.setCurrentProfileID(profileID)
                            }
                            ProfileStore.clearPendingDataMutation()
                            self.profileMutationInProgress = false
                            self.rebuildMainController()
                            self.presentError("上次空间删除未完成，已保留空间配置：\(error.localizedDescription)")
                            return
                        }
                        guard self.finalizeProfileDeletion(profileID: profileID) else {
                            self.profileMutationInProgress = false
                            return
                        }
                        ProfileStore.clearPendingDataMutation()
                        self.profileMutationInProgress = false
                        self.rebuildMainController()
                        self.applyCurrentCookiePreferenceAfterMutation()
                        self.presentInfo("已完成上次中断的空间删除。")
                    }
                }
            }
        }
    }

    private func reconcilePendingDefaultReset() {
        profileMutationInProgress = true
        waitForCookieConsentOperations { [weak self] in
            guard let self, self.profileMutationInProgress else { return }
            BrowserWindowController.disposeControllers(for: defaultProfileID) { [weak self] in
                guard let self else { return }
                WebsiteDataCleaner.removeAllData(from: WKWebsiteDataStore.default()) { [weak self] in
                    guard let self else { return }
                    ProfileStore.resetDefaultProfile()
                    ProfileStore.clearPendingDataMutation()
                    self.profileMutationInProgress = false
                    self.applyCurrentCookiePreferenceAfterMutation()
                    self.profilesMenu.map(self.rebuildProfilesMenu(_:))
                    self.rebuildMainController()
                    self.presentInfo("已完成上次中断的内置空间重建。")
                }
            }
        }
    }

    private func reconcilePendingBurn(profileID: String) {
        guard ProfileStore.loadProfiles().contains(where: { $0.id == profileID }) else {
            ProfileStore.clearPendingDataMutation()
            rebuildMainController()
            return
        }
        profileMutationInProgress = true
        let dataStore: WKWebsiteDataStore
        if profileID == defaultProfileID {
            dataStore = .default()
        } else if #available(macOS 14.0, *), let identifier = UUID(uuidString: profileID) {
            dataStore = WKWebsiteDataStore(forIdentifier: identifier)
        } else {
            ProfileStore.clearPendingDataMutation()
            profileMutationInProgress = false
            rebuildMainController()
            return
        }
        waitForCookieConsentOperations { [weak self] in
            guard let self, self.profileMutationInProgress else { return }
            BrowserWindowController.disposeControllers(for: profileID) { [weak self] in
                guard let self else { return }
                WebsiteDataCleaner.removeAllData(from: dataStore) { [weak self] in
                    guard let self else { return }
                    ProfileSessionStore.clear(profileID: profileID)
                    PromptDraftStore.clearDraft(for: profileID)
                    ProfileStore.disableFingerprint(for: profileID)
                    ProfileStore.clearPendingDataMutation()
                    self.profileMutationInProgress = false
                    self.applyCurrentCookiePreferenceAfterMutation()
                    self.rebuildMainController()
                    self.presentInfo("已完成上次中断的空间清理。")
                }
            }
        }
    }

    private func presentIsolationFallbackNotice() {
        let alert = NSAlert()
        alert.messageText = "已回退到默认账号空间"
        alert.informativeText = "多账号隔离需要 macOS 14 或更新版本。当前系统版本不支持隔离，已自动切回内置空间，避免不同空间共享同一份本地数据。\n\n要使用独立账号空间，请升级到 macOS 14 或更新版本。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "知道了")
        alert.runModal()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, !profileMutationInProgress, ProfileStore.pendingDataMutation == nil {
            mainController?.show()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        QuickWindowHotKey.shared.stop()
        NetworkStatusMonitor.shared.stop()
        if !SmokeTestEnvironment.isEnabled {
            markRunEndedCleanly()
        }
        performanceMonitor.stop()
        mainController?.persistMainWindowFrame()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        if let diagnosticsRefreshObserver {
            NotificationCenter.default.removeObserver(diagnosticsRefreshObserver)
            self.diagnosticsRefreshObserver = nil
        }
    }

    private func capturePreviousRunState() {
        let defaults = UserDefaults.standard
        let started = defaults.object(forKey: lastRunStartedAtDefaultsKey) as? Date
        let ended = defaults.object(forKey: lastRunEndedAtDefaultsKey) as? Date
        let hadCleanFlag = defaults.object(forKey: lastRunCleanExitDefaultsKey) != nil
        let clean = defaults.bool(forKey: lastRunCleanExitDefaultsKey)

        guard let started else {
            previousRunSummary = "首次运行或无历史记录"
            return
        }

        if hadCleanFlag, clean {
            previousRunSummary = "干净退出；开始 \(Self.timestampString(started))，结束 \(ended.map(Self.timestampString) ?? "未知")"
        } else {
            previousRunSummary = "可能非正常退出；上次开始 \(Self.timestampString(started))"
        }
    }

    private func markRunStarted() {
        let defaults = UserDefaults.standard
        defaults.set(processStartedAt, forKey: lastRunStartedAtDefaultsKey)
        defaults.removeObject(forKey: lastRunEndedAtDefaultsKey)
        defaults.set(false, forKey: lastRunCleanExitDefaultsKey)
    }

    private func markRunEndedCleanly() {
        let defaults = UserDefaults.standard
        defaults.set(Date(), forKey: lastRunEndedAtDefaultsKey)
        defaults.set(true, forKey: lastRunCleanExitDefaultsKey)
    }

    private func refreshNotificationPermissionStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                self.notificationPermissionStatus = Self.notificationStatusText(settings.authorizationStatus)
                self.notificationPermissionDenied = settings.authorizationStatus == .denied
                if settings.authorizationStatus == .denied, BackgroundCompletionNotifications.isEnabled() {
                    BackgroundCompletionNotifications.setEnabled(false)
                }
                self.refreshNativeUtilityWindows()
            }
        }
    }

    private static func notificationStatusText(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:
            return "未请求"
        case .denied:
            return "已拒绝"
        case .authorized:
            return "已授权"
        case .provisional:
            return "临时授权"
        case .ephemeral:
            return "临时会话授权"
        @unknown default:
            return "未知"
        }
    }

    private func configureSparkleUpdaterIfAvailable() {
        guard Self.hasSparkleConfiguration() else {
            sparkleUpdaterController = nil
            sparkleStatus = "手动检查模式（本机统一自签名，通过 GitHub Releases 检查更新）"
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        sparkleUpdaterController = controller
        sparkleStatus = "已启用：Sparkle 自动检查按自身调度执行"
    }

    private static func hasSparkleConfiguration() -> Bool {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              URL(string: feed)?.scheme?.lowercased() == "https",
              let publicKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              !publicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return false
        }
        return true
    }

    func postBackgroundCompletionNotification(from controller: BrowserWindowController) {
        completionNotificationService.postIfAuthorized(
            enabled: BackgroundCompletionNotifications.isEnabled(),
            context: controller.notificationContextText()
        ) { [weak self] outcome in
            switch outcome {
            case .notAuthorized(let status):
                DispatchQueue.main.async {
                    guard let self else {
                        return
                    }
                    self.notificationPermissionStatus = Self.notificationStatusText(status)
                    self.notificationPermissionDenied = status == .denied
                    if status == .denied {
                        BackgroundCompletionNotifications.setEnabled(false)
                    }
                    self.refreshNativeUtilityWindows()
                }
            case .failed(let message):
                browserLogger.error("Failed to post background completion notification: \(message, privacy: .public)")
            case .disabled, .scheduled:
                break
            }
        }
    }

    private static func notificationStatusText(_ status: CompletionNotificationAuthorization) -> String {
        switch status {
        case .notDetermined:
            return "未请求"
        case .denied:
            return "已拒绝"
        case .authorized:
            return "已授权"
        case .provisional:
            return "临时授权"
        case .ephemeral:
            return "临时会话授权"
        case .unknown:
            return "未知"
        }
    }

    private func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 ChatGPT Swift", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        let settingsItem = appMenu.addItem(withTitle: "设置…", action: #selector(openAppSettingsAction(_:)), keyEquivalent: ",")
        settingsItem.target = self
        let updateItem = appMenu.addItem(withTitle: "检查更新…", action: #selector(checkForUpdatesAction(_:)), keyEquivalent: "")
        updateItem.target = self
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "隐藏 ChatGPT Swift", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthersItem = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出 ChatGPT Swift", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        let importCookiesItem = fileMenu.addItem(withTitle: "导入 Cookies…", action: #selector(importCookiesMenu(_:)), keyEquivalent: "")
        importCookiesItem.target = self
        let pasteCookiesItem = fileMenu.addItem(withTitle: "粘贴 Cookies…", action: #selector(pasteCookiesMenu(_:)), keyEquivalent: "")
        pasteCookiesItem.target = self
        let exportCookiesItem = fileMenu.addItem(withTitle: "导出 Cookies…", action: #selector(exportCookiesMenu(_:)), keyEquivalent: "")
        exportCookiesItem.target = self
        let clearWebsiteDataItem = fileMenu.addItem(withTitle: "清除当前空间浏览数据…", action: #selector(burnCurrentProfileData(_:)), keyEquivalent: "")
        clearWebsiteDataItem.target = self
        fileMenu.addItem(NSMenuItem.separator())
        let goToURLItem = fileMenu.addItem(withTitle: "前往网址…", action: #selector(goToURLAction(_:)), keyEquivalent: "l")
        goToURLItem.target = self
        fileMenu.addItem(NSMenuItem.separator())
        let profilesItem = fileMenu.addItem(withTitle: "账号空间", action: nil, keyEquivalent: "")
        let profilesSubmenu = NSMenu(title: "账号空间")
        profilesSubmenu.delegate = self
        profilesSubmenu.autoenablesItems = false
        profilesItem.submenu = profilesSubmenu
        profilesMenu = profilesSubmenu
        let incognitoItem = fileMenu.addItem(withTitle: "新建无痕窗口", action: #selector(openIncognitoWindow(_:)), keyEquivalent: "n")
        incognitoItem.keyEquivalentModifierMask = [.command, .shift]
        incognitoItem.target = self
        fileMenu.addItem(NSMenuItem.separator())
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(NSMenuItem.separator())
        let findSubmenuItem = editMenu.addItem(withTitle: "查找", action: nil, keyEquivalent: "")
        let findMenu = NSMenu(title: "查找")
        let findItem = findMenu.addItem(withTitle: "查找…", action: #selector(showFindBarAction(_:)), keyEquivalent: "f")
        findItem.target = self
        let findNextItem = findMenu.addItem(withTitle: "查找下一个", action: #selector(findNextAction(_:)), keyEquivalent: "g")
        findNextItem.target = self
        let findPreviousItem = findMenu.addItem(withTitle: "查找上一个", action: #selector(findPreviousAction(_:)), keyEquivalent: "g")
        findPreviousItem.keyEquivalentModifierMask = [.command, .shift]
        findPreviousItem.target = self
        findSubmenuItem.submenu = findMenu
        editMenu.addItem(NSMenuItem.separator())
        let restoreDraftItem = editMenu.addItem(withTitle: "恢复本页保存的草稿", action: #selector(restoreSavedDraftAction(_:)), keyEquivalent: "")
        restoreDraftItem.target = self
        let clearDraftItem = editMenu.addItem(withTitle: "清除当前空间本机草稿", action: #selector(clearSavedDraftAction(_:)), keyEquivalent: "")
        clearDraftItem.target = self
        editMenu.addItem(.separator())
        let notesContextItem = editMenu.addItem(withTitle: "插入选中备忘录正文", action: #selector(insertNotesContextAction(_:)), keyEquivalent: "n")
        notesContextItem.keyEquivalentModifierMask = [.command, .option]
        notesContextItem.target = self
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let navigationItem = NSMenuItem()
        let navigationMenu = NSMenu(title: "导航")
        let focusPromptItem = navigationMenu.addItem(withTitle: "聚焦输入框", action: #selector(focusPromptAction(_:)), keyEquivalent: "i")
        focusPromptItem.keyEquivalentModifierMask = [.command, .option]
        focusPromptItem.target = self
        navigationMenu.addItem(NSMenuItem.separator())
        let backItem = navigationMenu.addItem(withTitle: "后退", action: #selector(goBackAction(_:)), keyEquivalent: "[")
        backItem.target = self
        let forwardItem = navigationMenu.addItem(withTitle: "前进", action: #selector(goForwardAction(_:)), keyEquivalent: "]")
        forwardItem.target = self
        let homeItem = navigationMenu.addItem(withTitle: "回到主页", action: #selector(goHomeAction(_:)), keyEquivalent: "h")
        homeItem.keyEquivalentModifierMask = [.command, .shift]
        homeItem.target = self
        navigationMenu.addItem(NSMenuItem.separator())
        let reloadItem = navigationMenu.addItem(withTitle: "重新加载", action: #selector(reloadAction(_:)), keyEquivalent: "r")
        reloadItem.target = self
        navigationMenu.addItem(NSMenuItem.separator())
        let openInBrowserItem = navigationMenu.addItem(withTitle: "在系统浏览器打开", action: #selector(openCurrentURLInBrowserAction(_:)), keyEquivalent: "o")
        openInBrowserItem.keyEquivalentModifierMask = [.command, .option]
        openInBrowserItem.target = self
        let copyURLItem = navigationMenu.addItem(withTitle: "复制当前页链接", action: #selector(copyCurrentURLAction(_:)), keyEquivalent: "c")
        copyURLItem.keyEquivalentModifierMask = [.command, .shift]
        copyURLItem.target = self
        navigationItem.submenu = navigationMenu
        mainMenu.addItem(navigationItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "视图")
        let toggleToolbarItem = viewMenu.addItem(withTitle: "显示/隐藏工具栏", action: #selector(NSWindow.toggleToolbarShown(_:)), keyEquivalent: "t")
        toggleToolbarItem.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(withTitle: "自定义工具栏…", action: #selector(NSWindow.runToolbarCustomizationPalette(_:)), keyEquivalent: "")
        viewMenu.addItem(NSMenuItem.separator())
        let zoomInItem = viewMenu.addItem(withTitle: "放大", action: #selector(zoomInAction(_:)), keyEquivalent: "=")
        zoomInItem.target = self
        let zoomOutItem = viewMenu.addItem(withTitle: "缩小", action: #selector(zoomOutAction(_:)), keyEquivalent: "-")
        zoomOutItem.target = self
        let resetZoomItem = viewMenu.addItem(withTitle: "实际大小", action: #selector(resetZoomAction(_:)), keyEquivalent: "0")
        resetZoomItem.target = self
        viewMenu.addItem(NSMenuItem.separator())
        let fullScreenItem = viewMenu.addItem(withTitle: "进入全屏", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreenItem.keyEquivalentModifierMask = [.command, .control]
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        let privacyItem = NSMenuItem()
        let privacyMenu = NSMenu(title: "隐私")
        privacyMenu.delegate = self
        privacyMenu.autoenablesItems = false
        rebuildPrivacyMenu(privacyMenu)
        privacyItem.submenu = privacyMenu
        self.privacyMenu = privacyMenu
        mainMenu.addItem(privacyItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        let quickItem = windowMenu.addItem(withTitle: "快速窗口", action: #selector(showQuickWindow(_:)), keyEquivalent: "")
        quickItem.target = self
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.zoom(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        let helpItem = NSMenuItem()
        let helpMenu = NSMenu(title: "帮助")
        let signInHelpItem = helpMenu.addItem(withTitle: "通行密钥与登录…", action: #selector(showPasskeyHelp(_:)), keyEquivalent: "")
        signInHelpItem.target = self
        let diagnosticsItem = helpMenu.addItem(withTitle: "诊断…", action: #selector(showDiagnosticsWindow(_:)), keyEquivalent: "")
        diagnosticsItem.target = self
        let releaseItem = helpMenu.addItem(withTitle: "打开发行页", action: #selector(openReleasePageAction(_:)), keyEquivalent: "")
        releaseItem.target = self
        helpItem.submenu = helpMenu
        mainMenu.addItem(helpItem)
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = mainMenu
    }

    private func installKeyboardZoomShortcuts() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.profileMutationInProgress,
                  ProfileStore.pendingDataMutation == nil else {
                return event
            }
            guard let controller = BrowserWindowController.keyWindowController() else {
                return event
            }

            if event.keyCode == 53,
               event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
               controller.window.attachedSheet == nil {
                if !controller.findBarView.isHidden {
                    controller.hideFindBar(nil)
                    return nil
                }
                if controller.isQuickWindow {
                    controller.window.orderOut(nil)
                    return nil
                }
            }

            if Self.isCommandShiftShortcut(event),
               event.charactersIgnoringModifiers?.lowercased() == "h" {
                controller.goHome(nil)
                return nil
            }

            let key = event.charactersIgnoringModifiers ?? ""
            guard Self.isCommandOnlyShortcut(event, allowShift: key == "+" || key == "=") else {
                return event
            }

            switch key {
            case ",":
                self.openAppSettingsAction(nil)
                return nil
            case "[":
                controller.goBack(nil)
                return nil
            case "]":
                controller.goForward(nil)
                return nil
            case "=", "+":
                controller.zoomIn(nil)
                return nil
            case "-":
                controller.zoomOut(nil)
                return nil
            case "0":
                controller.resetZoom(nil)
                return nil
            default:
                return event
            }
        }
    }

    private static func isCommandOnlyShortcut(_ event: NSEvent, allowShift: Bool = false) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return flags.contains(.command)
            && !flags.contains(.control)
            && !flags.contains(.option)
            && (allowShift || !flags.contains(.shift))
    }

    private static func isCommandShiftShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return flags.contains(.command)
            && flags.contains(.shift)
            && !flags.contains(.control)
            && !flags.contains(.option)
    }

    @objc func openAppSettingsAction(_ sender: Any?) {
        let controller: AppSettingsWindowController
        if let existing = settingsWindowController {
            controller = existing
        } else {
            controller = AppSettingsWindowController(
                state: makeAppSettingsState(),
                callbacks: AppSettingsCallbacks(
                    setPromptDraftRestore: { [weak self] enabled in
                        self?.setPromptDraftRestoreFromSettings(enabled)
                    },
                    setBackgroundCompletionNotifications: { [weak self] enabled in
                        self?.setBackgroundCompletionNotificationsFromSettings(enabled)
                    },
                    setWebRTCProtection: { [weak self] enabled in
                        self?.setWebRTCProtectionFromSettings(enabled)
                    },
                    setRejectNonEssentialCookies: { [weak self] enabled in
                        self?.setRejectNonEssentialCookiesFromSettings(enabled)
                    },
                    setThirdPartyLinksInApp: { [weak self] enabled in
                        self?.setThirdPartyLinksInAppFromSettings(enabled)
                    },
                    setWindowTitleDisplayMode: { [weak self] mode in
                        self?.setWindowTitleDisplayModeFromSettings(mode)
                    },
                    setEnhancedPrivacy: { [weak self] enabled in
                        self?.setEnhancedPrivacyFromSettings(enabled)
                    },
                    openNotesAutomationPrivacy: { [weak self] in
                        self?.openNotesAutomationPrivacy()
                    },
                    showDiagnostics: { [weak self] in
                        self?.showDiagnosticsWindow(nil)
                    },
                    checkForUpdates: { [weak self] in
                        self?.checkForUpdatesFromUserAction(nil)
                    },
                    openReleasePage: { [weak self] in
                        self?.openReleasePage()
                    },
                    setAutoOpenFinderAfterDownload: { [weak self] enabled in
                        Task { @MainActor in
                            DownloadCenter.shared.autoOpenFinder = enabled
                            self?.refreshNativeUtilityWindows()
                        }
                    },
                    clearCurrentDraft: { [weak self] in
                        BrowserWindowController.clearProfileDrafts(profileID: ProfileStore.currentProfileID())
                        self?.refreshNativeUtilityWindows()
                    },
                    setQuickWindowEnabled: { [weak self] enabled in Task { @MainActor in self?.setQuickWindowEnabled(enabled) } },
                    setQuickWindowShortcut: { [weak self] shortcut in Task { @MainActor in self?.setQuickWindowShortcut(shortcut) } },
                    showDownloads: { [weak self] in Task { @MainActor in self?.mainController?.showDownloads(nil) } },
                    setConversationNavigatorEnabled: { [weak self] enabled in
                        self?.setConversationNavigatorFromSettings(enabled)
                    },
                    openNotificationSettings: { [weak self] in
                        self?.openNotificationSettings()
                    },
                    setCustomHomepage: { [weak self] in
                        self?.setProfileHomepageAction(nil)
                    },
                    resetHomepage: { [weak self] in
                        self?.resetProfileHomepageAction(nil)
                    }

                )
            )
            settingsWindowController = controller
        }

        controller.update(state: makeAppSettingsState())
        if let window = controller.window {
            if !window.isVisible {
                window.center()
            }
            window.makeKeyAndOrderFront(sender)
        } else {
            controller.showWindow(sender)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showPreferencesWindow(_ sender: Any?) {
        openAppSettingsAction(sender)
    }

    @objc private func showPasskeyHelp(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "通行密钥与登录说明"
        alert.informativeText = "登录选项由 OpenAI 和系统 WebKit 提供。由于此 App 未与 OpenAI 的通行密钥关联域名绑定，如果通行密钥不可用，请在登录页选择“尝试其他方式”（如邮箱验证码或 OAuth）。\n\n若账号必须使用通行密钥，请在 Safari、Brave 或官方客户端中使用 ChatGPT；外部浏览器的登录状态不会自动同步到此 App 的独立账号空间。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "知道了")
        alert.runModal()
    }

    @objc private func showDiagnosticsWindow(_ sender: Any?) {
        let controller: DiagnosticsWindowController
        if let existing = diagnosticsWindowController {
            controller = existing
        } else {
            controller = DiagnosticsWindowController(
                state: makeDiagnosticsState(),
                callbacks: AppDiagnosticsCallbacks(
                    refresh: { [weak self] in
                        self?.makeDiagnosticsState() ?? AppDiagnosticsState(generatedAt: "unknown", report: "AppDelegate unavailable")
                    },
                    exportPackage: { [weak self] state in
                        self?.exportDiagnosticsPackage(state)
                    }
                )
            )
            diagnosticsWindowController = controller
        }

        controller.update(state: makeDiagnosticsState())
        controller.showWindow(sender)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func checkForUpdatesAction(_ sender: Any?) {
        checkForUpdatesFromUserAction(sender)
    }

    @objc private func openReleasePageAction(_ sender: Any?) {
        openReleasePage()
    }

    private func setWebRTCProtectionFromSettings(_ enabled: Bool) {
        guard ensureProfileMetadataWritable() else { return }
        guard PrivacySettings.isWebRTCProtectionEnabled() != enabled else {
            refreshNativeUtilityWindows()
            return
        }
        PrivacySettings.setWebRTCProtectionEnabled(enabled)
        updateWebRTCProtectionMenuItem()
        rebuildMainController(initialURL: mainController?.currentURL())
        refreshNativeUtilityWindows()
    }

    private func setPromptDraftRestoreFromSettings(_ enabled: Bool) {
        guard ensureProfileMetadataWritable() else { return }
        PromptDraftStore.setRestoreEnabled(enabled)
        BrowserWindowController.refreshDraftPreferences()
        refreshNativeUtilityWindows()
    }

    private func setConversationNavigatorFromSettings(_ enabled: Bool) {
        ConversationNavigatorSettings.setEnabled(enabled)
        BrowserWindowController.refreshConversationNavigatorPreferences()
        refreshNativeUtilityWindows()
    }

    private func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func setBackgroundCompletionNotificationsFromSettings(_ enabled: Bool) {
        if !enabled {
            BackgroundCompletionNotifications.setEnabled(false)
            refreshNativeUtilityWindows()
            return
        }

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            DispatchQueue.main.async {
                if let error {
                    BackgroundCompletionNotifications.setEnabled(false)
                    self?.notificationPermissionStatus = "请求失败：\(error.localizedDescription)"
                    self?.notificationPermissionDenied = true
                    self?.presentError("通知权限请求失败：\(error.localizedDescription)")
                } else {
                    BackgroundCompletionNotifications.setEnabled(granted)
                    self?.notificationPermissionStatus = granted ? "已授权" : "已拒绝"
                    self?.notificationPermissionDenied = !granted
                    if !granted {
                        self?.presentError("系统没有授予通知权限。可以在“设置 → 通用”中点击“打开系统通知设置”为 ChatGPT Swift 打开通知。")
                    }
                }
                self?.refreshNativeUtilityWindows()
            }
        }
    }

    private func setThirdPartyLinksInAppFromSettings(_ enabled: Bool) {
        PrivacySettings.setKeepThirdPartyLinksInApp(enabled)
        refreshNativeUtilityWindows()
    }

    private func setRejectNonEssentialCookiesFromSettings(_ enabled: Bool) {
        guard ensureProfileMetadataWritable() else { return }
        CookieConsentSettings.setEnabled(enabled)
        cookieConsentMutationGeneration &+= 1
        let generation = cookieConsentMutationGeneration
        applyCookiePreference(enabled: enabled, generation: generation)
    }

    private func applyCookiePreference(enabled: Bool, generation: Int) {
        guard !profileMutationInProgress else {
            return
        }
        let stores = activePersistentDataStores()
        let group = DispatchGroup()
        let operationGroup = cookieConsentOperationGroup
        for store in stores {
            group.enter()
            operationGroup.enter()
            var didFinish = false
            let finish = {
                guard !didFinish else { return }
                didFinish = true
                operationGroup.leave()
                group.leave()
            }
            if enabled {
                CookieConsentSettings.applyIfEnabled(to: store, completion: finish)
            } else {
                CookieConsentSettings.clearManagedRejectionCookies(from: store, completion: finish)
            }
        }
        group.notify(queue: .main) { [weak self, weak controller = mainController] in
            guard let self else { return }
            guard !self.profileMutationInProgress else {
                return
            }
            guard self.cookieConsentMutationGeneration == generation else {
                self.applyCookiePreference(
                    enabled: CookieConsentSettings.isEnabled(),
                    generation: self.cookieConsentMutationGeneration
                )
                return
            }
            if enabled {
                controller?.showToast("已默认拒绝非必要 Cookie；所有账号空间将在下次加载时继续执行")
            } else {
                controller?.showToast("已取消默认拒绝；所有账号空间下次加载可在 Cookie Preferences 中选择")
            }
            // Consent writes complete asynchronously and can finish after a navigation
            // failure. Recompute the toolbar status so this informational message cannot
            // hide an HTTP error or an active Cloudflare challenge.
            controller?.updateNativeChromeStatus()
            self.refreshNativeUtilityWindows()
        }
    }

    /// New preference mutations are blocked while `profileMutationInProgress` is true, so this
    /// drain gives destructive cleanup a stable boundary around all already-issued WebKit calls.
    private func waitForCookieConsentOperations(completion: @escaping () -> Void) {
        cookieConsentOperationGroup.notify(queue: .main, execute: completion)
    }

    private func invalidateCookiePreferenceMutations() {
        cookieConsentMutationGeneration &+= 1
    }

    private func applyCurrentCookiePreferenceAfterMutation() {
        guard !profileMutationInProgress else {
            return
        }
        cookieConsentMutationGeneration &+= 1
        applyCookiePreference(
            enabled: CookieConsentSettings.isEnabled(),
            generation: cookieConsentMutationGeneration
        )
    }

    private func activePersistentDataStores() -> [WKWebsiteDataStore] {
        if #available(macOS 15.0, *) {
            return MainActor.assumeIsolated {
                guard let catalog = try? ProtectedSpaceCatalog.read() else { return [] }
                return catalog.profiles.compactMap { profile in
                    guard let id = UUID(uuidString: profile.id), let credential = profile.deviceWebCrypto else { return nil }
                    let store = WKWebsiteDataStore(forIdentifier: id)
                    do { try DeviceWebCrypto.install(on: store, profileID: id, credential: credential); return store } catch { return nil }
                }
            }
        }
        var stores: [WKWebsiteDataStore] = [.default()]
        guard #available(macOS 14.0, *) else {
            return stores
        }

        var seen = Set<UUID>()
        for profile in ProfileStore.loadProfiles() where profile.id != defaultProfileID {
            guard let identifier = UUID(uuidString: profile.id), seen.insert(identifier).inserted else {
                continue
            }
            stores.append(WKWebsiteDataStore(forIdentifier: identifier))
        }
        return stores
    }

    private func setWindowTitleDisplayModeFromSettings(_ mode: WindowTitleDisplayMode) {
        WindowTitleSettings.setMode(mode)
        BrowserWindowController.refreshWindowTitles()
        refreshNativeUtilityWindows()
    }

    private func setEnhancedPrivacyFromSettings(_ enabled: Bool) {
        guard ensureProfileMetadataWritable() else { return }
        let profileID = ProfileStore.currentProfileID()
        guard ProfileStore.isEnhancedPrivacyEnabled(for: profileID) != enabled else {
            refreshNativeUtilityWindows()
            return
        }
        ProfileStore.setEnhancedPrivacyEnabled(enabled, for: profileID)
        updateEnhancedPrivacyMenuItem()
        rebuildMainController(initialURL: mainController?.currentURL())
        refreshNativeUtilityWindows()
    }

    func refreshNativeUtilityWindows() {
        settingsWindowController?.update(state: makeAppSettingsState())
        diagnosticsWindowController?.update(state: makeDiagnosticsState())
    }

    private func scheduleSmokeTestIfRequested() {
        guard let rawPath = SmokeTestEnvironment.reportPath else {
            return
        }

        let timeout = ProcessInfo.processInfo.environment[smokeTimeoutEnvironmentKey].flatMap(Double.init) ?? 25
        let boundedTimeout = min(max(timeout, 5), 120)
        let reportURL = URL(fileURLWithPath: rawPath)
        let deadline = Date().addingTimeInterval(boundedTimeout)

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.runSmokeTestAttempt(reportURL: reportURL, deadline: deadline)
        }
    }

    private func runSmokeTestAttempt(reportURL: URL, deadline: Date) {
        guard let controller = mainController else {
            finishSmokeTest(reportURL: reportURL, passed: false, report: "mainController=nil")
            return
        }

        controller.runSmokeTestProbe { [weak self] passed, report in
            guard let self else {
                return
            }
            if passed || Date() >= deadline {
                self.finishSmokeTest(reportURL: reportURL, passed: passed, report: report)
                return
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.runSmokeTestAttempt(reportURL: reportURL, deadline: deadline)
            }
        }
    }

    private func finishSmokeTest(reportURL: URL, passed: Bool, report: String) {
        let status = passed ? "pass" : "fail"
        let body = """
        SMOKE_STATUS=\(status)
        generatedAt=\(Self.timestampString(Date()))
        \(report)
        """

        do {
            try FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: reportURL, atomically: true, encoding: .utf8)
        } catch {
            browserLogger.error("Failed to write smoke test report: \(error.localizedDescription, privacy: .public)")
        }

        NSApp.terminate(nil)
    }

    private func openNotesAutomationPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openReleasePage(_ url: URL? = nil) {
        NSWorkspace.shared.open(url ?? latestReleaseURL ?? releasePageURL)
    }

    private func checkForUpdatesFromUserAction(_ sender: Any?) {
        if let sparkleUpdaterController {
            updateCheckStatus = "已交给 Sparkle 检查更新；当前版本：\(Self.appVersionText())。"
            refreshNativeUtilityWindows()
            sparkleUpdaterController.checkForUpdates(sender)
            return
        }

        checkForUpdates(showAlert: true)
    }

    private func checkForUpdates(showAlert: Bool) {
        updateCheckStatus = "正在检查 GitHub Releases…"
        refreshNativeUtilityWindows()

        var request = URLRequest(url: releasesAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ChatGPTSwiftWeb", forHTTPHeaderField: "User-Agent")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: configuration)
        session.dataTask(with: request) { [weak self] data, response, error in
            defer { session.finishTasksAndInvalidate() }
            DispatchQueue.main.async {
                guard let self else {
                    return
                }

                if let error {
                    self.updateCheckStatus = "检查失败：\(error.localizedDescription)"
                    self.refreshNativeUtilityWindows()
                    if showAlert {
                        self.presentUpdateCheckResult(self.updateCheckStatus, releaseURL: nil)
                    }
                    return
                }

                let httpResponse = response as? HTTPURLResponse
                let statusCode = httpResponse?.statusCode ?? 0
                let responseHost = httpResponse?.url?.host?.lowercased()
                guard statusCode == 200,
                      httpResponse?.url?.scheme?.lowercased() == "https",
                      responseHost == "api.github.com",
                      let data,
                      data.count <= 1024 * 1024 else {
                    self.updateCheckStatus = "无法读取 GitHub Releases（HTTP \(statusCode)），请稍后重试或直接打开发行页。"
                    self.refreshNativeUtilityWindows()
                    if showAlert {
                        self.presentUpdateCheckResult(self.updateCheckStatus, releaseURL: releasePageURL)
                    }
                    return
                }

                do {
                    let currentShortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
                    let outcome = try ReleaseUpdateChecker.evaluate(currentVersionString: currentShortVersion, data: data)
                    switch outcome {
                    case let .upToDate(_, latest):
                        self.latestReleaseURL = latest.htmlURL
                        let date = Self.formattedReleaseDate(latest.publishedAt)
                        self.updateCheckStatus = "当前已是最新版本（\(Self.appVersionText())；最新正式版 \(latest.tagName)\(date)）。"
                        self.refreshNativeUtilityWindows()
                        if showAlert {
                            self.presentUpdateCheckResult(self.updateCheckStatus, releaseURL: latest.htmlURL, isUpToDate: true)
                        }
                    case let .updateAvailable(_, latest):
                        self.latestReleaseURL = latest.htmlURL
                        let date = Self.formattedReleaseDate(latest.publishedAt)
                        self.updateCheckStatus = "发现新版本 \(latest.tagName)\(date)（当前版本：\(Self.appVersionText())）。可前往 GitHub Releases 下载更新。"
                        self.refreshNativeUtilityWindows()
                        if showAlert {
                            self.presentUpdateCheckResult(self.updateCheckStatus, releaseURL: latest.htmlURL, isUpToDate: false)
                        }
                    case .noMatchingRelease:
                        self.latestReleaseURL = nil
                        self.updateCheckStatus = "暂未找到对应的 ChatGPT Swift 正式版本记录（当前版本：\(Self.appVersionText())）。"
                        self.refreshNativeUtilityWindows()
                        if showAlert {
                            self.presentUpdateCheckResult(self.updateCheckStatus, releaseURL: releasePageURL, isUpToDate: true)
                        }
                    }
                } catch {
                    self.updateCheckStatus = "更新信息解析失败：\(error.localizedDescription)"
                    self.refreshNativeUtilityWindows()
                    if showAlert {
                        self.presentUpdateCheckResult(self.updateCheckStatus, releaseURL: releasePageURL)
                    }
                }
            }
        }.resume()
    }

    private static func formattedReleaseDate(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: raw) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "yyyy-MM-dd"
            return "，发布于 \(formatter.string(from: date))"
        }
        return ""
    }

    private func presentUpdateCheckResult(_ message: String, releaseURL: URL?, isUpToDate: Bool = false) {
        let alert = NSAlert()
        alert.messageText = isUpToDate ? "已是最新版本" : "检查更新"
        alert.informativeText = message
        alert.alertStyle = .informational
        if let targetURL = releaseURL {
            alert.addButton(withTitle: isUpToDate ? "查看发行页" : "前往下载更新")
            alert.addButton(withTitle: "关闭")
            if alert.runModal() == .alertFirstButtonReturn {
                openReleasePage(targetURL)
            }
        } else {
            alert.addButton(withTitle: "知道了")
            alert.runModal()
        }
    }

    private func makeAppSettingsState() -> AppSettingsState {
        let profile = ProfileStore.currentProfile()
        let startupID = ProfileStore.startupProfileID()
        let startupName = ProfileStore.loadProfiles().first(where: { $0.id == startupID })?.name ?? "默认"
        let fingerprintName = ProfileStore.fingerprint(for: profile.id)?.displayName ?? "默认 Safari（不混淆）"
        let isolation: String
        if #available(macOS 15.0, *), profile.deviceWebCrypto != nil {
            isolation = "本机安全隔区保护 · 独立 WKWebsiteDataStore"
        } else if #available(macOS 14.0, *) {
            isolation = profile.id == defaultProfileID ? "内置 WebView 数据仓库" : "独立 WKWebsiteDataStore"
        } else {
            isolation = "当前系统不支持多账号持久数据仓库隔离"
        }

        return AppSettingsState(
            appVersion: Self.appVersionText(),
            currentProfileName: profile.name,
            startupProfileName: startupName,
            homepage: ProfileStore.homepageURL(for: profile.id).absoluteString,
            promptDraftRestoreEnabled: PromptDraftStore.isRestoreEnabled(),
            promptDraftSummary: PromptDraftStore.draftSummary(for: profile.id),
            backgroundCompletionNotificationsEnabled: BackgroundCompletionNotifications.isEnabled(),
            notificationPermissionStatus: notificationPermissionStatus,
            profileIsolation: isolation,
            fingerprintName: fingerprintName,
            enhancedPrivacyEnabled: ProfileStore.isEnhancedPrivacyEnabled(for: profile.id),
            webRTCProtectionEnabled: PrivacySettings.isWebRTCProtectionEnabled(),
            rejectNonEssentialCookiesEnabled: CookieConsentSettings.isEnabled(),
            keepThirdPartyLinksInApp: PrivacySettings.keepThirdPartyLinksInApp(),
            windowTitleDisplayMode: WindowTitleSettings.mode(),
            notesAutomationStatus: "按需请求；首次使用 ⌘⌥N 插入备忘录正文时由 macOS 弹出授权。",
            updateStatus: updateCheckStatus,
            distributionStatus: "\(sparkleStatus)。打包与安装脚本会严格验收统一自签名、arm64 原生架构和最低系统版本。",
            autoOpenFinderAfterDownload: MainActor.assumeIsolated { DownloadCenter.shared.autoOpenFinder },
            networkStatus: MainActor.assumeIsolated { "\(NetworkStatusMonitor.shared.availability.title) · \(NetworkStatusMonitor.shared.interfaceDescription)" },
            quickWindowEnabled: QuickWindowPreferences.isEnabled,
            quickWindowShortcut: QuickWindowPreferences.shortcut.label,
            conversationNavigatorEnabled: ConversationNavigatorSettings.isEnabled(),
            hasCurrentDrafts: PromptDraftStore.hasDrafts(for: profile.id),
            notificationSettingsActionNeeded: notificationPermissionDenied,
            hasCustomHomepage: ProfileStore.homepageString(for: profile.id) != nil
        )
    }

    private func makeDiagnosticsState() -> AppDiagnosticsState {
        let generatedAt = Self.timestampString(Date())
        let cloudflareSummary = mainController?.cloudflareDiagnosticsSummary() ?? "主窗口不可用，暂无 Cloudflare 事件"
        return AppDiagnosticsState(
            generatedAt: generatedAt,
            report: makeDiagnosticsReport(generatedAt: generatedAt),
            cloudflareSummary: cloudflareSummary
        )
    }

    private func exportDiagnosticsPackage(_ state: AppDiagnosticsState) {
        let panel = NSSavePanel()
        panel.title = "导出诊断包"
        panel.message = "导出默认脱敏后的当前诊断、最近 10 分钟本 App 统一日志和崩溃报告。不会主动读取 cookies、localStorage 或聊天正文；账号名、会话标题、完整 URL、邮箱和用户主目录会按已知模式脱敏。分享前仍请检查包内文本。"
        panel.prompt = "导出"
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "chatgpt-swift-diagnostics-\(Self.filenameTimestamp(Date())).zip"

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else {
                return
            }
            self?.writeDiagnosticsPackage(state, to: url)
        }
    }

    private func writeDiagnosticsPackage(_ state: AppDiagnosticsState, to destinationURL: URL) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                let fileManager = FileManager.default
                let tempRoot = fileManager.temporaryDirectory
                    .appendingPathComponent("ChatGPTSwiftDiagnostics-\(UUID().uuidString)", isDirectory: true)
                let packageDir = tempRoot.appendingPathComponent("ChatGPT Swift Diagnostics", isDirectory: true)
                try fileManager.createDirectory(at: packageDir, withIntermediateDirectories: true)

                try state.report.write(
                    to: packageDir.appendingPathComponent("diagnostics.txt"),
                    atomically: true,
                    encoding: .utf8
                )

                let manifest = """
                generatedAt: \(state.generatedAt)
                bundleID: \(Bundle.main.bundleIdentifier ?? appBundleIdentifier)
                version: \(Self.appVersionText())
                process: \(ProcessInfo.processInfo.processName)
                note: This package does not intentionally read cookies, localStorage, IndexedDB, or chat transcript content. App diagnostics remove profile names, page titles, and full page URLs; logs and crash reports redact known URL, email, and user-home patterns. Review the text before sharing.
                """
                try manifest.write(
                    to: packageDir.appendingPathComponent("manifest.txt"),
                    atomically: true,
                    encoding: .utf8
                )

                let performanceCSV = self?.performanceMonitor.csvText() ?? "timestamp,cpu_percent_one_core,resident_bytes,footprint_bytes\n"
                try performanceCSV.write(
                    to: packageDir.appendingPathComponent("performance-samples.csv"),
                    atomically: true,
                    encoding: .utf8
                )

                let crashReports = Self.recentCrashReportURLs(limit: 5)
                if !crashReports.isEmpty {
                    let crashReportDir = packageDir.appendingPathComponent("crash-reports", isDirectory: true)
                    try fileManager.createDirectory(at: crashReportDir, withIntermediateDirectories: true)
                    for reportURL in crashReports {
                        let destination = crashReportDir.appendingPathComponent(reportURL.lastPathComponent)
                        let reportData = try Data(contentsOf: reportURL)
                        guard let reportText = String(data: reportData, encoding: .utf8) else {
                            continue
                        }
                        try DiagnosticRedactor.text(reportText).write(
                            to: destination,
                            atomically: true,
                            encoding: .utf8
                        )
                    }
                }

                let logResult = Self.runProcess(
                    executable: "/usr/bin/log",
                    arguments: [
                        "show",
                        "--predicate",
                        "process == \"ChatGPTSwiftWeb\" OR subsystem == \"\(appBundleIdentifier)\"",
                        "--last",
                        "10m",
                        "--style",
                        "compact"
                    ],
                    currentDirectory: nil
                )
                let logText = logResult.output.isEmpty ? logResult.errorOutput : logResult.output
                try DiagnosticRedactor.text(logText).write(
                    to: packageDir.appendingPathComponent("recent-log.txt"),
                    atomically: true,
                    encoding: .utf8
                )

                if fileManager.fileExists(atPath: destinationURL.path) {
                    try fileManager.removeItem(at: destinationURL)
                }

                let zipResult = Self.runProcess(
                    executable: "/usr/bin/ditto",
                    arguments: [
                        "-c",
                        "-k",
                        "--sequesterRsrc",
                        "--keepParent",
                        packageDir.lastPathComponent,
                        destinationURL.path
                    ],
                    currentDirectory: tempRoot
                )
                try fileManager.removeItem(at: tempRoot)

                guard zipResult.exitCode == 0 else {
                    throw NSError(
                        domain: "ChatGPTSwiftWeb.DiagnosticsExport",
                        code: Int(zipResult.exitCode),
                        userInfo: [NSLocalizedDescriptionKey: zipResult.errorOutput.isEmpty ? "ditto 打包失败" : zipResult.errorOutput]
                    )
                }

                DispatchQueue.main.async {
                    NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
                }
            } catch {
                DispatchQueue.main.async {
                    self?.presentError("导出诊断包失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func makeDiagnosticsReport(generatedAt: String) -> String {
        let profile = ProfileStore.currentProfile()
        let fingerprintName = ProfileStore.fingerprint(for: profile.id)?.displayName ?? "默认 Safari（不混淆）"
        let profileLabel = DiagnosticRedactor.profileLabel(isDefault: profile.id == defaultProfileID)
        let startupProfileLabel = ProfileStore.startupProfileID() == defaultProfileID
            ? defaultProfileID
            : "<custom-profile>"
        let bundle = Bundle.main
        let process = ProcessInfo.processInfo
        var sections: [String] = []

        sections.append(Self.diagnosticSection("App", [
            ("生成时间", generatedAt),
            ("Bundle ID", bundle.bundleIdentifier ?? appBundleIdentifier),
            ("版本", Self.appVersionText()),
            ("进程", "\(process.processName) / pid \(process.processIdentifier)"),
            ("系统", process.operatingSystemVersionString),
            ("Bundle 路径", bundle.bundlePath),
            ("进程启动时间", Self.timestampString(processStartedAt)),
            ("App 完成启动时间", didFinishLaunchingAt.map(Self.timestampString) ?? "未知"),
            ("启动到 didFinishLaunching", Self.durationString(from: processStartedAt, to: didFinishLaunchingAt)),
            ("当前运行时长", Self.durationString(from: processStartedAt, to: Date())),
            ("上次运行", previousRunSummary),
            ("最近崩溃报告", Self.crashReportSummary(limit: 5)),
        ]))

        sections.append(Self.diagnosticSection("性能趋势", performanceMonitor.diagnosticRows()))

        sections.append(Self.diagnosticSection("账号空间 / 隐私", [
            ("当前空间", profileLabel),
            ("空间配置恢复", ProfileStore.metadataRecoveryRequired ? "需要恢复；原始配置已保留，写操作已暂停" : "正常"),
            ("首页", DiagnosticRedactor.url(ProfileStore.homepageURL(for: profile.id))),
            ("启动默认空间", startupProfileLabel),
            ("本机草稿恢复", PromptDraftStore.isRestoreEnabled() ? "开启" : "关闭"),
            ("当前空间草稿", PromptDraftStore.draftSummary(for: profile.id)),
            ("非必要 Cookie 默认拒绝", CookieConsentSettings.isEnabled() ? "开启" : "关闭"),
            ("后台完成通知", BackgroundCompletionNotifications.isEnabled() ? "开启" : "关闭"),
            ("通知权限", notificationPermissionStatus),
            ("指纹预设", fingerprintName),
            ("增强隐私模式", ProfileStore.isEnhancedPrivacyEnabled(for: profile.id) ? "开启" : "关闭"),
            ("WebRTC 防护", PrivacySettings.isWebRTCProtectionEnabled() ? "开启" : "关闭"),
            ("第三方链接在 App 内打开", PrivacySettings.keepThirdPartyLinksInApp() ? "开启" : "关闭"),
        ]))

        if let controller = mainController {
            sections.append(controller.diagnosticsReport())
        } else {
            sections.append(Self.diagnosticSection("WebView", [("状态", "mainController 不存在")]))
        }

        sections.append(Self.diagnosticSection("分发", [
            ("更新检查", updateCheckStatus),
            ("Sparkle", sparkleStatus),
            ("发行页", releasePageURL.absoluteString),
            ("签名策略", "本地统一自签名；codesign、arm64 架构和最低系统版本由打包与安装脚本验收。"),
            ("可选外部分发", "仅选择 Developer ID 分发时才要求 notarization / stapler；不影响本地安装验收。"),
        ]))

        return DiagnosticRedactor.text(sections.joined(separator: "\n\n"))
    }

    private static func appVersionText() -> String {
        let bundle = Bundle.main
        let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        switch (short, build) {
        case let (short?, build?):
            return "\(short) (\(build))"
        case let (short?, nil):
            return short
        default:
            return "开发构建"
        }
    }

    private static func timestampString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func filenameTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    private static func durationString(from start: Date, to end: Date?) -> String {
        guard let end else {
            return "未知"
        }
        return String(format: "%.3fs", max(0, end.timeIntervalSince(start)))
    }

    static func runProcess(
        executable: String,
        arguments: [String],
        currentDirectory: URL?
    ) -> ProcessRunResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        do {
            try process.run()
        } catch {
            return ProcessRunResult(exitCode: 127, output: "", errorOutput: error.localizedDescription)
        }

        let outputCollector = ProcessOutputCollector()
        let errorCollector = ProcessOutputCollector()
        let drainGroup = DispatchGroup()
        drainGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outputCollector.drain(outputPipe.fileHandleForReading)
            drainGroup.leave()
        }
        drainGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errorCollector.drain(errorPipe.fileHandleForReading)
            drainGroup.leave()
        }

        process.waitUntilExit()
        drainGroup.wait()
        let output = outputCollector.stringValue
        let errorOutput = errorCollector.stringValue
        return ProcessRunResult(exitCode: process.terminationStatus, output: output, errorOutput: errorOutput)
    }

    private static func recentCrashReportURLs(limit: Int) -> [URL] {
        let diagnosticReportsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        guard let reportURLs = try? FileManager.default.contentsOfDirectory(
            at: diagnosticReportsURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return reportURLs
            .filter { url in
                let name = url.lastPathComponent
                return name.contains("ChatGPTSwiftWeb")
                    && (name.hasSuffix(".ips") || name.hasSuffix(".crash"))
            }
            .sorted { lhs, rhs in
                Self.fileModificationDate(lhs) > Self.fileModificationDate(rhs)
            }
            .prefix(limit)
            .map { $0 }
    }

    private static func crashReportSummary(limit: Int) -> String {
        let reports = recentCrashReportURLs(limit: limit)
        guard !reports.isEmpty else {
            return "无"
        }
        return reports.map { url in
            "\(url.lastPathComponent)（\(Self.timestampString(Self.fileModificationDate(url)))）"
        }.joined(separator: "\n")
    }

    private static func fileModificationDate(_ url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate ?? .distantPast
    }

    private static func diagnosticSection(_ title: String, _ rows: [(String, String)]) -> String {
        let body = rows.map { key, value in
            "\(key): \(value)"
        }.joined(separator: "\n")
        return "[\(title)]\n\(body)"
    }

    @objc private func importCookiesMenu(_ sender: Any?) {
        guard !profileMutationInProgress, !ProfileStore.metadataRecoveryRequired else { return }
        mainController?.importCookiesFromPanel()
    }

    @objc private func pasteCookiesMenu(_ sender: Any?) {
        guard !profileMutationInProgress, !ProfileStore.metadataRecoveryRequired else { return }
        mainController?.pasteCookiesFromDialog()
    }

    @objc private func exportCookiesMenu(_ sender: Any?) {
        guard !profileMutationInProgress, !ProfileStore.metadataRecoveryRequired else { return }
        mainController?.exportCookiesViaPanel()
    }

    @objc private func burnCurrentProfileData(_ sender: Any?) {
        guard ensureProfileMetadataWritable() else { return }
        guard let controller = mainController else { return }
        profileMutationInProgress = true
        invalidateCookiePreferenceMutations()
        // Drain any settings-triggered cookie writes before presenting the destructive action.
        // `profileMutationInProgress` blocks new batches while the confirmation sheet is open.
        waitForCookieConsentOperations { [weak self, weak controller] in
            guard let self, let controller, self.profileMutationInProgress else { return }
            controller.confirmBurnCurrentProfileData(onCancel: { [weak self] in
                self?.profileMutationInProgress = false
                self?.applyCurrentCookiePreferenceAfterMutation()
            }) { [weak self] in
                guard let self else {
                    return
                }
                let profileID = ProfileStore.currentProfileID()
                ProfileSessionStore.clear(profileID: profileID)
                PromptDraftStore.clearDraft(for: profileID)
                ProfileStore.disableFingerprint(for: profileID)
                ProfileStore.clearPendingDataMutation()
                self.profileMutationInProgress = false
                self.applyCurrentCookiePreferenceAfterMutation()
                self.rebuildMainController()
                self.presentInfo("已清除当前空间浏览数据，并恢复为默认 Safari 指纹。空间名称、首页和增强隐私设置已保留。")
            }
        }
    }

    @objc private func toggleWebRTCProtection(_ sender: Any?) {
        guard ensureProfileMetadataWritable() else { return }
        let enabled = !PrivacySettings.isWebRTCProtectionRequested()
        PrivacySettings.setWebRTCProtectionEnabled(enabled)
        updateWebRTCProtectionMenuItem()

        let currentURL = mainController?.currentURL()
        rebuildMainController(initialURL: currentURL)
    }

    @objc private func toggleThirdPartyLinksInApp(_ sender: NSMenuItem) {
        let enabled = !PrivacySettings.keepThirdPartyLinksInApp()
        PrivacySettings.setKeepThirdPartyLinksInApp(enabled)
        sender.state = enabled ? .on : .off
    }

    @objc private func showPrivacyStatus(_ sender: Any?) {
        let profile = ProfileStore.currentProfile()
        let fingerprint = ProfileStore.fingerprint(for: profile.id)
        let fingerprintText = fingerprint?.displayName ?? "默认 Safari（不混淆）"
        let enhancedPrivacyText = ProfileStore.isEnhancedPrivacyEnabled(for: profile.id) ? "开启" : "关闭"
        let webRTCText = PrivacySettings.isWebRTCProtectionEnabled() ? "开启" : "关闭"
        let assessment = FingerprintCatalog.privacyAssessment(
            fingerprint: fingerprint,
            enhancedPrivacyEnabled: ProfileStore.isEnhancedPrivacyEnabled(for: profile.id),
            webRTCProtectionEnabled: PrivacySettings.isWebRTCProtectionEnabled()
        )
        let isolation: String
        if #available(macOS 14.0, *) {
            isolation = profile.id == defaultProfileID ? "内置空间使用本 App 默认 WebView 数据仓库" : "当前空间使用独立 WKWebsiteDataStore"
        } else {
            isolation = "当前系统不支持多账号持久数据仓库隔离"
        }

        let alert = NSAlert()
        alert.messageText = "隐私状态"
        alert.informativeText = """
        当前空间：\(profile.name)
        数据隔离：\(isolation)
        指纹预设：\(fingerprintText)
        增强隐私模式：\(enhancedPrivacyText)
        WebRTC 防护：\(webRTCText)
        GPC：JS 信号开启；主导航请求头 Sec-GPC 开启
        URL 追踪参数清理：开启，仅处理顶层导航
        Referrer 控制：开启，跨站顶层导航最多保留来源站点 origin
        Accept-Language：JS 层覆盖；本 App 发起的顶层导航请求会带当前空间语言头，子资源仍由 WKWebView / 系统决定
        Tracker blocking：未启用

        一致性评估：
        \(assessment)
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "知道了")
        alert.runModal()
    }

    @objc private func openFingerprintTestPage(_ sender: Any?) {
        guard !profileMutationInProgress, !ProfileStore.metadataRecoveryRequired else { return }
        mainController?.loadFingerprintTestPage()
    }

    @objc private func goToURLAction(_ sender: Any?) {
        guard !profileMutationInProgress, !ProfileStore.metadataRecoveryRequired else { return }
        guard let controller = BrowserWindowController.keyWindowController() ?? mainController else {
            return
        }
        let initial = controller.currentURL()?.absoluteString ?? ""
        promptForURL(
            title: "前往网址",
            message: "输入 https:// 开头的网址。该网址将在当前窗口加载，cookie 和登录态与其他空间相互隔离。",
            initial: initial,
            confirmTitle: "前往"
        ) { [weak controller] url in
            guard let controller, let url else {
                return
            }
            controller.navigate(to: url)
        }
    }

    @objc private func showFindBarAction(_ sender: Any?) {
        (BrowserWindowController.keyWindowController() ?? mainController)?.showFindBar(sender)
    }

    @objc private func findNextAction(_ sender: Any?) {
        (BrowserWindowController.keyWindowController() ?? mainController)?.findNext(sender)
    }

    @objc private func findPreviousAction(_ sender: Any?) {
        (BrowserWindowController.keyWindowController() ?? mainController)?.findPrevious(sender)
    }

    @objc private func goBackAction(_ sender: Any?) {
        guard !profileMutationInProgress else { return }
        BrowserWindowController.keyWindowController()?.goBack(sender)
    }

    @objc private func goForwardAction(_ sender: Any?) {
        guard !profileMutationInProgress else { return }
        BrowserWindowController.keyWindowController()?.goForward(sender)
    }

    @objc private func goHomeAction(_ sender: Any?) {
        guard !profileMutationInProgress, !ProfileStore.metadataRecoveryRequired else { return }
        (BrowserWindowController.keyWindowController() ?? mainController)?.goHome(sender)
    }

    @objc private func reloadAction(_ sender: Any?) {
        guard !profileMutationInProgress, !ProfileStore.metadataRecoveryRequired else { return }
        guard let controller = BrowserWindowController.keyWindowController() ?? mainController else {
            return
        }
        controller.reload(sender)
    }

    @objc private func zoomInAction(_ sender: Any?) {
        (BrowserWindowController.keyWindowController() ?? mainController)?.zoomIn(sender)
    }

    @objc private func zoomOutAction(_ sender: Any?) {
        (BrowserWindowController.keyWindowController() ?? mainController)?.zoomOut(sender)
    }

    @objc private func resetZoomAction(_ sender: Any?) {
        (BrowserWindowController.keyWindowController() ?? mainController)?.resetZoom(sender)
    }

    @objc private func openCurrentURLInBrowserAction(_ sender: Any?) {
        (BrowserWindowController.keyWindowController() ?? mainController)?.openCurrentURLInSystemBrowser(sender)
    }

    @objc private func copyCurrentURLAction(_ sender: Any?) {
        guard let controller = BrowserWindowController.keyWindowController() ?? mainController,
              let url = controller.currentURL(),
              let safeURL = NavigationRules.sanitizedUserFacingURL(url, sourceURL: url) else {
            presentError("当前页面没有可安全复制的 HTTPS 链接；登录临时参数不会写入剪贴板。")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(safeURL.absoluteString, forType: .string)
        if safeURL != url {
            controller.setStatus("已移除登录临时参数后复制", showsProgress: false)
        }
    }

    @objc private func setProfileHomepageAction(_ sender: Any?) {
        guard ensureProfileMetadataWritable() else { return }
        let profile = ProfileStore.currentProfile()
        let initial = ProfileStore.homepageString(for: profile.id) ?? ""
        promptForURL(
            title: "设置空间 \"\(profile.name)\" 的首页",
            message: "下次启动或切换到本空间时将自动加载该网址。仅支持 https://。留空可以保持当前设置。",
            initial: initial,
            confirmTitle: "设为首页"
        ) { [weak self] url in
            guard let self, let url else {
                return
            }
            ProfileStore.setHomepage(url, for: profile.id)
            self.rebuildMainController(initialURL: url)
        }
    }

    @objc private func resetProfileHomepageAction(_ sender: Any?) {
        guard ensureProfileMetadataWritable() else { return }
        let profile = ProfileStore.currentProfile()
        ProfileStore.removeHomepage(for: profile.id)
        rebuildMainController(initialURL: ProfileStore.homepageURL(for: profile.id))
    }

    @objc func newIncognitoWindowAction(_ sender: Any?) {
        openIncognitoWindow(sender)
    }

    @objc private func openIncognitoWindow(_ sender: Any?) {
        weak var weakController: BrowserWindowController?
        do {
            let controller = try BrowserWindowController(
                opening: chatGPTURL,
                title: ProfileWindowTitle.format(
                    profileName: "无痕",
                    isDefault: false,
                    mode: WindowTitleSettings.mode()
                ),
                isPopup: true,
                persistent: false,
                profileID: nil,
                closeHandler: { [weak self] in
                    guard let closed = weakController else { return }
                    self?.incognitoControllers.removeAll { $0 === closed }
                }
            )
            weakController = controller
            incognitoControllers.append(controller)
            controller.show()
        } catch {
            reportSpaceOpenFailure(error)
        }
    }

    @objc func switchToProfile(_ sender: NSMenuItem) {
        guard ensureProfileMetadataWritable(), !profileSwitchInProgress,
              let id = sender.representedObject as? String,
              ProfileStore.loadProfiles().contains(where: { $0.id == id }), id != ProfileStore.currentProfileID() else { return }
        profileSwitchInProgress = true
        mainController?.showToast("正在切换空间…")
        let finish = { [weak self] in
            guard let self, self.profileSwitchInProgress else { return }
            self.profileSwitchInProgress = false
            guard !self.profileMutationInProgress, ProfileStore.pendingDataMutation == nil else { return }
            self.quickController?.dispose()
            self.quickController = nil
            guard ProfileStore.setCurrentProfileID(id) else { self.reportSpaceOpenFailure(); return }
            self.updateWebRTCProtectionMenuItem()
            self.updateEnhancedPrivacyMenuItem()
            self.rebuildMainController(initialURL: ProfileSessionStore.load(profileID: id)?.url)
        }
        if let mainController { mainController.capturePageState(completion: finish) } else { finish() }
    }

    @objc private func setCurrentProfileAsDefaultAction(_ sender: Any?) {
        setProfileAsDefault(id: ProfileStore.currentProfileID())
    }

    @objc private func setProfileAsDefaultAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else {
            return
        }
        setProfileAsDefault(id: id)
    }

    private func setProfileAsDefault(id: String) {
        guard ensureProfileMetadataWritable() else { return }
        guard ProfileStore.setStartupProfileID(id) else {
            presentError("设置启动默认空间失败：找不到目标空间。")
            return
        }
        profilesMenu.map(rebuildProfilesMenu(_:))
        let profileName = ProfileStore.loadProfiles().first(where: { $0.id == id })?.name ?? "目标空间"
        presentInfo("已将「\(profileName)」设为启动默认空间。")
    }

    @objc private func selectFingerprintPreset(_ sender: NSMenuItem) {
        guard ensureProfileMetadataWritable() else { return }
        guard let presetID = sender.representedObject as? String else {
            return
        }
        let profileID = ProfileStore.currentProfileID()
        if presetID == FingerprintCatalog.offPresetID {
            ProfileStore.disableFingerprint(for: profileID)
        } else if let preset = FingerprintCatalog.preset(for: presetID) {
            ProfileStore.setFingerprint(preset, for: profileID)
        }
        updateWebRTCProtectionMenuItem()
        rebuildMainController(initialURL: mainController?.currentURL())
    }

    @objc private func randomizeCurrentFingerprint(_ sender: Any?) {
        guard ensureProfileMetadataWritable() else { return }
        let profileID = ProfileStore.currentProfileID()
        ProfileStore.setFingerprint(FingerprintCatalog.randomProfile(), for: profileID)
        updateWebRTCProtectionMenuItem()
        rebuildMainController(initialURL: mainController?.currentURL())
    }

    @objc private func toggleEnhancedPrivacy(_ sender: Any?) {
        guard ensureProfileMetadataWritable() else { return }
        let profileID = ProfileStore.currentProfileID()
        let enabled = !ProfileStore.isEnhancedPrivacyEnabled(for: profileID)
        ProfileStore.setEnhancedPrivacyEnabled(enabled, for: profileID)
        updateEnhancedPrivacyMenuItem()
        rebuildMainController(initialURL: mainController?.currentURL())
    }

    @MainActor @objc private func cloneCurrentProfileAction(_ sender: Any?) {
        guard ensureProfileMetadataWritable() else { return }
        guard ensureIsolationAvailable() else {
            return
        }
        let source = ProfileStore.currentProfile()
        let defaultName = "\(source.name) 副本"

        let alert = NSAlert()
        alert.messageText = "克隆当前空间"
        alert.informativeText = "新空间使用独立的设备保护密钥和默认 Safari 指纹，只复制首页和增强隐私设置。默认不复制 cookies，可按需勾选。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "克隆")
        alert.addButton(withTitle: "取消")

        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 320, height: 56))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8

        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        textField.stringValue = uniqueProfileName(defaultName)
        textField.placeholderString = "新空间名称"
        stack.addArrangedSubview(textField)

        let copyCookiesButton = NSButton(checkboxWithTitle: "同时复制 cookies", target: nil, action: nil)
        copyCookiesButton.state = .off
        stack.addArrangedSubview(copyCookiesButton)

        alert.accessoryView = stack
        alert.window.initialFirstResponder = textField

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        let name = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return
        }
        guard !Self.profileNameExists(name, in: ProfileStore.loadProfiles(), excluding: nil) else {
            presentDuplicateNameAlert(name: name)
            return
        }

        createProfileFromCurrent(named: name, copyCookies: copyCookiesButton.state == .on)
    }

    @objc private func exportCurrentProfileAction(_ sender: Any?) {
        let profile = ProfileStore.currentProfile()
        let panel = NSSavePanel()
        panel.title = "导出空间配置"
        panel.message = "导出当前空间配置：名称、首页、指纹预设和增强隐私设置。不会导出 cookies 或网站数据。"
        panel.prompt = "导出"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(profile.name)-profile.json"

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else {
                return
            }
            self?.exportCurrentProfile(to: url)
        }
    }

    @MainActor @objc private func importProfileAction(_ sender: Any?) {
        guard ensureProfileMetadataWritable() else { return }
        guard ensureIsolationAvailable() else {
            return
        }
        let panel = NSOpenPanel()
        panel.title = "导入空间配置"
        panel.message = "导入配置会创建独立的本机保护空间，不导入密钥或登录态，也不会覆盖原空间。"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else {
                return
            }
            self?.importProfile(from: url)
        }
    }

    @objc private func restoreProfileMetadataAction(_ sender: Any?) {
        guard !profileMutationInProgress,
              ProfileStore.pendingDataMutation == nil,
              ProfileStore.metadataRecoveryRequired else {
            return
        }
        guard ProfileStore.restoreProfilesFromBackup() else {
            presentError("没有可自动恢复的有效空间配置备份。可以先导出原始备份，再选择重建默认空间。")
            return
        }
        profilesMenu.map(rebuildProfilesMenu(_:))
        updateWebRTCProtectionMenuItem()
        updateEnhancedPrivacyMenuItem()
        rebuildMainController()
        presentInfo("已从保留的原始备份恢复账号空间配置；网站数据未被删除。")
    }

    @objc private func resetProfileMetadataAfterRecoveryAction(_ sender: Any?) {
        guard !profileMutationInProgress,
              ProfileStore.pendingDataMutation == nil,
              ProfileStore.metadataRecoveryRequired else {
            return
        }
        let alert = NSAlert()
        alert.messageText = "重建默认空间配置？"
        alert.informativeText = "将保留原始损坏配置备份，只重建一个默认空间；不会删除任何 WebKit 网站数据。之后可以从“检查遗留账号空间数据”中单独处理旧空间。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "重建默认空间")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }
        ProfileStore.resetToDefaultAfterRecovery()
        profilesMenu.map(rebuildProfilesMenu(_:))
        updateWebRTCProtectionMenuItem()
        updateEnhancedPrivacyMenuItem()
        rebuildMainController()
        presentInfo("已重建默认空间配置；网站数据仍保留。")
    }

    @objc private func exportCorruptProfileMetadataAction(_ sender: Any?) {
        guard let data = ProfileStore.corruptProfilesBackupData else {
            presentError("没有可导出的原始空间配置备份。")
            return
        }
        let panel = NSSavePanel()
        panel.title = "导出原始空间配置备份"
        panel.message = "该文件可能包含账号空间名称、首页和隐私配置；不会包含 cookies 或网站数据。"
        panel.prompt = "导出"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ChatGPT-Swift-corrupt-profile-backup.json"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try BrowserDataBoundary.writeSensitiveData(data, to: url)
                self?.presentInfo("已导出原始空间配置备份。")
            } catch {
                self?.presentError("导出原始备份失败：\(error.localizedDescription)")
            }
        }
    }

    @objc private func showFingerprintAbout(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "指纹混淆能挡什么，不能挡什么"
        alert.informativeText = """
        能加强：每个空间固定一套 Safari/WebKit 家族指纹，覆盖 UA、navigator、screen、Intl、触控、Canvas、WebGL、AudioContext、GPC、WebRTC 暴露面等常见 JS 层信号。

        推荐做法：日常保持默认 Safari 指纹；只有明确需要隔离特征时，再手动选择或随机化当前空间指纹。不要频繁切换成完全不同设备。

        挡不住：
        - TLS 指纹（JA3 / JA4）：WKWebView 使用系统网络栈，App 无法逐站点修改。
        - HTTP/2 帧顺序和 WebKit 渲染细节：仍会暴露 Safari/WebKit 引擎特征。
        - Worker、字体、GPU、窗口尺寸、行为模式等强风控信号：只能降低暴露，不能保证隐藏。
        - 网络出口：同一出口网络仍可能把不同账号关联到同一环境。

        所以本 App 只做「Safari-only 一致性隐私指纹」，不做 Chrome / Firefox 跨引擎伪装。
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "知道了")
        alert.runModal()
    }

    @MainActor @objc func createProfileAction(_ sender: Any?) {
        addProfileAction(sender)
    }

    @MainActor @objc private func addProfileAction(_ sender: Any?) {
        guard ensureProfileMetadataWritable() else { return }
        guard ensureIsolationAvailable() else {
            return
        }
        promptForName(title: "新建账号空间", initial: "") { [weak self] name in
            guard let self, let name else {
                return
            }
            if Self.profileNameExists(name, in: ProfileStore.loadProfiles(), excluding: nil) {
                self.presentDuplicateNameAlert(name: name)
                return
            }
            self.addProfile(named: name)
        }
    }

    @MainActor private func addProfile(named name: String) {
        guard ensureProfileMetadataWritable() else { return }
        let profile: WebProfile
        do {
            profile = try ProfileStore.createProtectedProfile(named: name)
        } catch {
            reportSpaceOpenFailure(error)
            return
        }
        guard ProfileStore.setCurrentProfileID(profile.id) else { reportSpaceOpenFailure(); return }
        rebuildMainController()
    }

    private func reportSpaceOpenFailure(_ error: Error? = nil) {
        let message: String
        if let cryptoError = error as? DeviceWebCryptoError {
            message = cryptoError.localizedDescription
        } else {
            message = DeviceWebCryptoError.unavailable.localizedDescription
        }
        if let controller = BrowserWindowController.keyWindowController() ?? mainController {
            controller.showToast(message, showsCopyButton: true, duration: 12)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法打开本机保护空间"
            alert.informativeText = message
            alert.addButton(withTitle: "以无痕窗口打开")
            alert.addButton(withTitle: "退出")
            if alert.runModal() == .alertFirstButtonReturn {
                openIncognitoWindow(nil)
            } else {
                NSApp.terminate(nil)
            }
        }
    }

    @objc private func renameCurrentProfileAction(_ sender: Any?) {
        guard ensureProfileMetadataWritable() else { return }
        let currentID = ProfileStore.currentProfileID()
        let profiles = ProfileStore.loadProfiles()
        guard let idx = profiles.firstIndex(where: { $0.id == currentID }) else {
            return
        }
        promptForName(title: "重命名当前空间", initial: profiles[idx].name) { [weak self] name in
            guard let self, let name else {
                return
            }
            if Self.profileNameExists(name, in: profiles, excluding: currentID) {
                self.presentDuplicateNameAlert(name: name)
                return
            }
            guard let updated = try? ProfileStore.rename(id: currentID, to: name) else { self.presentError("未保存空间名称，原配置已保留。"); return }
            self.mainController?.window.title = self.mainWindowTitle(for: updated)
            self.mainController?.updateProfileButton()
        }
    }

    private static func profileNameExists(_ name: String, in profiles: [WebProfile], excluding excludedID: String?) -> Bool {
        let normalized = name.lowercased()
        return profiles.contains { profile in
            profile.id != excludedID && profile.name.lowercased() == normalized
        }
    }

    private func presentDuplicateNameAlert(name: String) {
        let alert = NSAlert()
        alert.messageText = "已存在同名账号空间"
        alert.informativeText = "已经有一个名为「\(name)」的账号空间。请换一个名字。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "知道了")
        alert.runModal()
    }

    @objc private func deleteCurrentProfileAction(_ sender: Any?) {
        deleteProfile(id: ProfileStore.currentProfileID())
    }

    @objc private func deleteProfileAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else {
            return
        }
        deleteProfile(id: id)
    }

    private func deleteProfile(id: String) {
        guard canDeleteProfile(id) else { presentError("保留首个本机保护空间，以便其他空间关闭或删除后仍能正常打开 App。"); return }
        guard !ProfileStore.metadataRecoveryRequired else {
            presentError("账号空间配置无法读取；原始配置已保留，恢复前不会删除任何空间数据。")
            return
        }
        let currentID = ProfileStore.currentProfileID()
        let profiles = ProfileStore.loadProfiles()
        guard let idx = profiles.firstIndex(where: { $0.id == id }) else {
            presentError("删除失败：找不到目标空间。")
            return
        }
        let profile = profiles[idx]
        if profile.id == defaultProfileID {
            deleteDefaultProfile(profile, isCurrent: currentID == profile.id)
            return
        }

        let alert = NSAlert()
        alert.messageText = "删除账号空间 \"\(profile.name)\"？"
        let startupDefaultNote = profile.id == ProfileStore.startupProfileID()
            ? "\n\n此空间当前是启动默认空间；删除后将回到保留的首个空间。"
            : ""
        alert.informativeText = "本空间的所有 cookie、登录态、缓存与本地存储将被永久删除。其他空间不受影响。\(startupDefaultNote)"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }
        guard !profileMutationInProgress else {
            return
        }
        profileMutationInProgress = true
        invalidateCookiePreferenceMutations()
        let wasCurrent = currentID == profile.id
        // Close every WebView using this persistent store before asking WebKit to remove it. The
        // metadata is finalized only after WebKit confirms removal; a failed deletion therefore
        // cannot leave a profile pointing at an unknown half-deleted store.
        ProfileStore.markPendingDataMutation(
            kind: PendingDataMutationKind.deleteProfile,
            profileID: profile.id
        )
        guard #available(macOS 14.0, *), let uuid = UUID(uuidString: profile.id) else {
            profileMutationInProgress = false
            ProfileStore.clearPendingDataMutation()
            applyCurrentCookiePreferenceAfterMutation()
            if wasCurrent, ProfileStore.currentProfileID() == ProfileStore.fallbackProfileID {
                ProfileStore.setCurrentProfileID(profile.id)
                rebuildMainController()
            }
            presentError("当前系统无法安全删除该空间的数据仓库；空间配置已保留。")
            return
        }
        waitForCookieConsentOperations { [weak self] in
            guard let self, self.profileMutationInProgress else { return }
            BrowserWindowController.disposeControllers(for: profile.id) { [weak self] in
                guard let self else { return }
                if wasCurrent {
                    ProfileStore.setCurrentProfileID(ProfileStore.fallbackProfileID)
                    self.rebuildMainController()
                }
                WKWebsiteDataStore.remove(forIdentifier: uuid) { [weak self] error in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if let error {
                            ProfileStore.clearPendingDataMutation()
                            self.profileMutationInProgress = false
                            self.applyCurrentCookiePreferenceAfterMutation()
                            if wasCurrent, ProfileStore.currentProfileID() == ProfileStore.fallbackProfileID {
                                ProfileStore.setCurrentProfileID(profile.id)
                                self.rebuildMainController()
                            }
                            self.presentError("删除空间数据失败，已保留空间配置：\(error.localizedDescription)")
                            return
                        }
                        self.profileMutationInProgress = false
                        guard self.finalizeProfileDeletion(profileID: profile.id) else { return }
                        ProfileStore.clearPendingDataMutation()
                        if wasCurrent { self.rebuildMainController() }
                        self.applyCurrentCookiePreferenceAfterMutation()
                        self.presentInfo("已删除空间「\(profile.name)」及其网站数据。")
                    }
                }
            }
        }
    }

    private func finalizeProfileDeletion(profileID: String) -> Bool {
        var profiles = ProfileStore.loadProfiles()
        profiles.removeAll { $0.id == profileID }
        guard profiles.contains(where: { $0.id == ProfileStore.fallbackProfileID }) else {
            return false
        }
        do { try ProfileStore.forgetDeviceProfileAfterDeletion(id: profileID) }
        catch { presentError("网站数据已移除，但空间配置尚未更新。恢复记录已保留。"); return false }
        ProfileSessionStore.clear(profileID: profileID)
        Task { @MainActor in DownloadCenter.shared.forget(profileID: profileID) }
        ProfileStore.removeAllMetadata(for: profileID)
        if !ProfileStore.hasProtectedCatalog { ProfileStore.save(profiles) }
        ProfileStore.clearStartupProfileIfNeeded(profileID)
        profilesMenu.map(rebuildProfilesMenu(_:))
        updateEnhancedPrivacyMenuItem()
        refreshNativeUtilityWindows()
        return true
    }

    private func deleteDefaultProfile(_ profile: WebProfile, isCurrent: Bool) {
        let alert = NSAlert()
        alert.messageText = "删除内置空间 \"\(profile.name)\"？"
        alert.informativeText = "内置空间使用本 App 的默认 WebView 数据仓库。删除后会清空它的 cookies、登录态、缓存与本地存储，并把名称、首页、指纹和增强隐私设置重建为一个全新的内置空间。其他独立空间不受影响。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除并新建")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }
        guard !profileMutationInProgress else {
            return
        }
        profileMutationInProgress = true
        invalidateCookiePreferenceMutations()

        ProfileStore.markPendingDataMutation(
            kind: PendingDataMutationKind.resetDefault,
            profileID: defaultProfileID
        )

        waitForCookieConsentOperations { [weak self] in
            guard let self, self.profileMutationInProgress else { return }
            BrowserWindowController.disposeControllers(for: defaultProfileID) { [weak self] in
                guard let self else { return }
                WebsiteDataCleaner.removeAllData(from: WKWebsiteDataStore.default()) { [weak self] in
                    guard let self else {
                        return
                    }
                    self.profileMutationInProgress = false
                    ProfileSessionStore.clear(profileID: defaultProfileID)
                    PromptDraftStore.clearDraft(for: defaultProfileID)
                    ProfileStore.resetDefaultProfile()
                    ProfileStore.clearPendingDataMutation()
                    ProfileStore.setCurrentProfileID(isCurrent ? defaultProfileID : ProfileStore.currentProfileID())
                    self.applyCurrentCookiePreferenceAfterMutation()
                    self.profilesMenu.map(self.rebuildProfilesMenu(_:))
                    if isCurrent {
                        self.rebuildMainController()
                    }
                    self.presentInfo("已删除并重新创建内置空间。")
                }
            }
        }
    }

    @MainActor @objc private func cleanRetiredSpaces(_ sender: Any?) {
        guard #available(macOS 15.0, *), ensureProfileMetadataWritable() else { return }
        guard let plan = try? LegacySpaceCleanupPlan.current() else { presentError("无法区分旧空间与保护空间，未清理。"); return }
        guard !plan.targets.isEmpty else { presentInfo("没有登记的旧账号空间需要清理。"); return }
        profileMutationInProgress = true
        invalidateCookiePreferenceMutations()
        waitForCookieConsentOperations { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                defer { self.profileMutationInProgress = false; self.profilesMenu.map(self.rebuildProfilesMenu(_:)) }
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "永久清理 \(plan.targets.count) 个已停用旧空间？"
                alert.informativeText = "只删除这些旧空间在本机的网站登录、缓存、草稿和空间配置，不能撤销。保留全部 \(plan.protectedIDs.count) 个保护空间、未登记的目录、已下载文件、钥匙串和云端聊天。"
                alert.addButton(withTitle: "保留")
                alert.addButton(withTitle: "永久清理旧空间")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
                do {
                    try await plan.execute(inspect: LegacySpaceCleanupPlan.current, remove: LegacySpaceCleanupPlan.removeWebsiteData(id:), forget: ProfileStore.forgetRetiredProfile(id:))
                    self.presentInfo("已清理 \(plan.targets.count) 个旧空间。所有保护空间均已保留。")
                } catch {
                    self.presentError("旧空间清理已停止。已完成的项目不会重复删除；请重新预览剩余范围。")
                }
            }
        }
    }

    @objc private func inspectOrphanedProfileDataStores(_ sender: Any?) {
        guard !profileMutationInProgress else { return }
        guard !ProfileStore.metadataRecoveryRequired, ProfileStore.deviceProfileInventoryReadable else {
            presentError("账号空间配置无法读取；原始配置已保留，恢复前不会检查或清理遗留数据。")
            return
        }
        guard #available(macOS 14.0, *) else {
            presentInfo("遗留账号空间数据检测需要 macOS 14 或更新版本。")
            return
        }

        profileMutationInProgress = true
        invalidateCookiePreferenceMutations()
        waitForCookieConsentOperations { [weak self] in
            guard let self, self.profileMutationInProgress else { return }
            guard let legacy = try? ProfileStore.legacyProfilesForCleanup() else {
                self.profileMutationInProgress = false
                self.presentError("无法核对旧空间，未开始遗留数据清理。")
                return
            }
            let activeProfileIDs = ProfileStore.loadProfiles().map(\.id) + legacy.map(\.id)
            WKWebsiteDataStore.fetchAllDataStoreIdentifiers { [weak self] allIdentifiers in
                guard let self else {
                    return
                }
                let orphanedIdentifiers = ProfileDataStoreInventory.orphanedIdentifiers(
                    allIdentifiers: allIdentifiers,
                    activeProfileIDs: activeProfileIDs
                )
                guard !orphanedIdentifiers.isEmpty else {
                    self.profileMutationInProgress = false
                    self.applyCurrentCookiePreferenceAfterMutation()
                    self.presentInfo("没有发现已删除账号空间遗留的网站数据。")
                    return
                }

                let alert = NSAlert()
                alert.messageText = "发现 \(orphanedIdentifiers.count) 份遗留账号空间数据"
                alert.informativeText = "这些独立 WebKit 数据仓库已不属于当前账号空间，可能仍含 cookie、登录态、缓存与本地存储。清理后无法恢复；当前 \(activeProfileIDs.count) 个账号空间不会被删除。"
                alert.alertStyle = .warning
                alert.addButton(withTitle: "清理遗留数据")
                alert.addButton(withTitle: "保留")
                guard alert.runModal() == .alertFirstButtonReturn else {
                    self.profileMutationInProgress = false
                    self.applyCurrentCookiePreferenceAfterMutation()
                    return
                }

                self.removeOrphanedProfileDataStores(orphanedIdentifiers[...], removedCount: 0, failedCount: 0)
            }
        }
    }

    @available(macOS 14.0, *)
    private func removeOrphanedProfileDataStores(
        _ remaining: ArraySlice<UUID>,
        removedCount: Int,
        failedCount: Int
    ) {
        guard !ProfileStore.metadataRecoveryRequired, ProfileStore.deviceProfileInventoryReadable else {
            profileMutationInProgress = false
            applyCurrentCookiePreferenceAfterMutation()
            presentError("账号空间配置进入恢复模式，已停止遗留数据清理。")
            return
        }
        guard let identifier = remaining.first else {
            profileMutationInProgress = false
            applyCurrentCookiePreferenceAfterMutation()
            if failedCount == 0 {
                presentInfo("已清理 \(removedCount) 份遗留账号空间数据。当前账号空间不受影响。")
            } else {
                presentError("已清理 \(removedCount) 份遗留数据，另有 \(failedCount) 份清理失败。请退出 App 后重试。")
            }
            return
        }

        guard let legacy = try? ProfileStore.legacyProfilesForCleanup() else {
            profileMutationInProgress = false
            presentError("旧空间配置发生变化，已停止清理。")
            return
        }
        let stillActive = (ProfileStore.loadProfiles() + legacy).contains { profile in
            UUID(uuidString: profile.id) == identifier
        }
        if stillActive {
            removeOrphanedProfileDataStores(
                remaining.dropFirst(),
                removedCount: removedCount,
                failedCount: failedCount
            )
            return
        }

        WKWebsiteDataStore.remove(forIdentifier: identifier) { [weak self] error in
            DispatchQueue.main.async {
                self?.removeOrphanedProfileDataStores(
                    remaining.dropFirst(),
                    removedCount: removedCount + (error == nil ? 1 : 0),
                    failedCount: failedCount + (error == nil ? 0 : 1)
                )
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === profilesMenu {
            rebuildProfilesMenu(menu)
        } else if menu === privacyMenu {
            rebuildPrivacyMenu(menu)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(goBackAction(_:)):
            return !profileMutationInProgress && (BrowserWindowController.keyWindowController()?.canGoBack ?? false)
        case #selector(goForwardAction(_:)):
            return !profileMutationInProgress && (BrowserWindowController.keyWindowController()?.canGoForward ?? false)
        case #selector(goToURLAction(_:)), #selector(goHomeAction(_:)), #selector(reloadAction(_:)),
             #selector(importCookiesMenu(_:)), #selector(pasteCookiesMenu(_:)), #selector(exportCookiesMenu(_:)),
             #selector(openFingerprintTestPage(_:)), #selector(toggleWebRTCProtection(_:)):
            return !profileMutationInProgress && !ProfileStore.metadataRecoveryRequired && mainController != nil
        case #selector(zoomInAction(_:)), #selector(zoomOutAction(_:)), #selector(resetZoomAction(_:)),
             #selector(showFindBarAction(_:)), #selector(findNextAction(_:)), #selector(findPreviousAction(_:)):
            return (BrowserWindowController.keyWindowController() ?? mainController) != nil
        case #selector(resetProfileHomepageAction(_:)):
            return !profileMutationInProgress
                && !ProfileStore.metadataRecoveryRequired
                && ProfileStore.homepageString(for: ProfileStore.currentProfileID()) != nil
        case #selector(burnCurrentProfileData(_:)):
            return !profileMutationInProgress && !ProfileStore.metadataRecoveryRequired && mainController != nil
        case #selector(switchToProfile(_:)):
            guard let id = menuItem.representedObject as? String else {
                return false
            }
            return !profileMutationInProgress
                && !ProfileStore.metadataRecoveryRequired
                && canUseProfile(id)
                && id != ProfileStore.currentProfileID()
        case #selector(setProfileAsDefaultAction(_:)):
            guard let id = menuItem.representedObject as? String else {
                return false
            }
            return !profileMutationInProgress
                && !ProfileStore.metadataRecoveryRequired
                && canUseProfile(id)
                && id != ProfileStore.startupProfileID()
        case #selector(setCurrentProfileAsDefaultAction(_:)):
            let currentID = ProfileStore.currentProfileID()
            return !profileMutationInProgress
                && !ProfileStore.metadataRecoveryRequired
                && canUseProfile(currentID)
                && currentID != ProfileStore.startupProfileID()
        case #selector(addProfileAction(_:)), #selector(importProfileAction(_:)), #selector(cloneCurrentProfileAction(_:)):
            return isProtectedSpaceCreationAvailable
                && !profileMutationInProgress
                && !profileSwitchInProgress
                && !ProfileStore.metadataRecoveryRequired
                && ProfileStore.deviceProfileInventoryReadable
        case #selector(renameCurrentProfileAction(_:)):
            return !profileMutationInProgress
                && !ProfileStore.metadataRecoveryRequired
                && (isProfileIsolationAvailable || ProfileStore.currentProfileID() == defaultProfileID)
        case #selector(deleteProfileAction(_:)):
            guard let id = menuItem.representedObject as? String else {
                return false
            }
            return !profileMutationInProgress && !ProfileStore.metadataRecoveryRequired && canDeleteProfile(id)
        case #selector(deleteCurrentProfileAction(_:)):
            return !profileMutationInProgress
                && !ProfileStore.metadataRecoveryRequired
                && canDeleteProfile(ProfileStore.currentProfileID())
        default:
            return menuItem.isEnabled
        }
    }

    private func rebuildProfilesMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let isolationAvailable = isProfileIsolationAvailable

        if ProfileStore.metadataRecoveryRequired {
            let warning = menu.addItem(withTitle: "空间配置需要恢复（写操作已暂停）", action: nil, keyEquivalent: "")
            warning.isEnabled = false
            let restoreItem = menu.addItem(withTitle: "从保留备份恢复…", action: #selector(restoreProfileMetadataAction(_:)), keyEquivalent: "")
            restoreItem.target = self
            restoreItem.isEnabled = !profileMutationInProgress && ProfileStore.pendingDataMutation == nil
            let resetItem = menu.addItem(withTitle: "重建默认空间配置…", action: #selector(resetProfileMetadataAfterRecoveryAction(_:)), keyEquivalent: "")
            resetItem.target = self
            resetItem.isEnabled = !profileMutationInProgress && ProfileStore.pendingDataMutation == nil
            let exportItem = menu.addItem(withTitle: "导出原始配置备份…", action: #selector(exportCorruptProfileMetadataAction(_:)), keyEquivalent: "")
            exportItem.target = self
            menu.addItem(NSMenuItem.separator())
        }

        let currentID = ProfileStore.currentProfileID()
        let defaultID = ProfileStore.startupProfileID()
        let profiles = ProfileStore.loadProfiles()
        for profile in profiles {
            let title = profileMenuTitle(for: profile, currentID: currentID, startupID: defaultID)
            let profileItem = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let profileMenu = NSMenu(title: profile.name)

            let switchItem = profileMenu.addItem(withTitle: "切换到本空间", action: #selector(switchToProfile(_:)), keyEquivalent: "")
            switchItem.target = self
            switchItem.representedObject = profile.id
            switchItem.isEnabled = canUseProfile(profile.id) && profile.id != currentID

            let setDefaultTitle = profile.id == defaultID ? "已是启动默认空间" : "设为启动默认空间"
            let setDefaultItem = profileMenu.addItem(withTitle: setDefaultTitle, action: #selector(setProfileAsDefaultAction(_:)), keyEquivalent: "")
            setDefaultItem.target = self
            setDefaultItem.representedObject = profile.id
            setDefaultItem.isEnabled = canUseProfile(profile.id) && profile.id != defaultID

            profileMenu.addItem(NSMenuItem.separator())
            let deleteItem = profileMenu.addItem(withTitle: "删除本空间…", action: #selector(deleteProfileAction(_:)), keyEquivalent: "")
            deleteItem.target = self
            deleteItem.representedObject = profile.id
            deleteItem.isEnabled = canDeleteProfile(profile.id)
            if profile.id == defaultProfileID {
                deleteItem.toolTip = "删除内置空间会清空默认 WebView 数据仓库，并立即创建一个全新的内置空间。"
            }

            profileItem.submenu = profileMenu
        }
        menu.addItem(NSMenuItem.separator())
        let setHomeItem = menu.addItem(withTitle: "设置当前空间首页…", action: #selector(setProfileHomepageAction(_:)), keyEquivalent: "")
        setHomeItem.target = self
        let resetHomeItem = menu.addItem(withTitle: "恢复默认首页", action: #selector(resetProfileHomepageAction(_:)), keyEquivalent: "")
        resetHomeItem.target = self
        resetHomeItem.isEnabled = ProfileStore.homepageString(for: currentID) != nil
        let setDefaultTitle = currentID == defaultID ? "已是启动默认空间" : "设为启动默认空间"
        let setDefaultItem = menu.addItem(withTitle: setDefaultTitle, action: #selector(setCurrentProfileAsDefaultAction(_:)), keyEquivalent: "")
        setDefaultItem.target = self
        setDefaultItem.isEnabled = canUseProfile(currentID) && currentID != defaultID
        menu.addItem(NSMenuItem.separator())
        let canCreateProtected = isProtectedSpaceCreationAvailable
            && !profileMutationInProgress
            && !profileSwitchInProgress
            && !ProfileStore.metadataRecoveryRequired
            && ProfileStore.deviceProfileInventoryReadable
        let addItem = menu.addItem(withTitle: "新建账号空间…", action: #selector(addProfileAction(_:)), keyEquivalent: "")
        addItem.target = self
        addItem.isEnabled = canCreateProtected
        addItem.toolTip = "创建独立的本机保护空间，新账号首次使用需登录。"
        let cloneItem = menu.addItem(withTitle: "克隆当前空间…", action: #selector(cloneCurrentProfileAction(_:)), keyEquivalent: "")
        cloneItem.target = self
        cloneItem.isEnabled = canCreateProtected
        cloneItem.toolTip = "复制当前空间的首页和增强隐私设置到独立新空间，可选复制 cookies。"
        let exportItem = menu.addItem(withTitle: "导出当前空间配置…", action: #selector(exportCurrentProfileAction(_:)), keyEquivalent: "")
        exportItem.target = self
        let importItem = menu.addItem(withTitle: "导入空间配置…", action: #selector(importProfileAction(_:)), keyEquivalent: "")
        importItem.target = self
        importItem.isEnabled = canCreateProtected
        let renameItem = menu.addItem(withTitle: "重命名当前空间…", action: #selector(renameCurrentProfileAction(_:)), keyEquivalent: "")
        renameItem.target = self
        renameItem.isEnabled = isolationAvailable || currentID == defaultProfileID
        let deleteItem = menu.addItem(withTitle: "删除当前空间…", action: #selector(deleteCurrentProfileAction(_:)), keyEquivalent: "")
        deleteItem.target = self
        deleteItem.isEnabled = canDeleteProfile(currentID)
        if currentID == defaultProfileID {
            deleteItem.toolTip = "删除内置空间会清空默认 WebView 数据仓库，并立即创建一个全新的内置空间。"
        }

        menu.addItem(NSMenuItem.separator())
        if #available(macOS 15.0, *), ProfileStore.hasProtectedCatalog {
            let retired = menu.addItem(withTitle: "清理已停用的旧空间…", action: #selector(cleanRetiredSpaces(_:)), keyEquivalent: "")
            retired.target = self
            retired.isEnabled = !profileMutationInProgress && !profileSwitchInProgress && ((try? ProfileStore.legacyProfilesForCleanup().isEmpty) == false)
        }
        let inspectOrphansItem = menu.addItem(
            withTitle: "检查遗留账号空间数据…",
            action: #selector(inspectOrphanedProfileDataStores(_:)),
            keyEquivalent: ""
        )
        inspectOrphansItem.target = self
        inspectOrphansItem.isEnabled = isolationAvailable

        if !isProtectedSpaceCreationAvailable {
            menu.addItem(NSMenuItem.separator())
            let hintTitle = !isolationAvailable
                ? "多账号空间隔离需要 macOS 14 或更新版本"
                : "新建本机保护空间需要 macOS 15 或更新版本与安全隔区"
            let hint = menu.addItem(withTitle: hintTitle, action: nil, keyEquivalent: "")
            hint.isEnabled = false
        }
    }

    private var isProfileIsolationAvailable: Bool {
        if #available(macOS 14.0, *) {
            return true
        }
        return false
    }

    private var isProtectedSpaceCreationAvailable: Bool {
        if #available(macOS 15.0, *) {
            return SecureEnclave.isAvailable
        }
        return false
    }

    private func canUseProfile(_ id: String) -> Bool {
        if ProfileStore.hasProtectedCatalog { return ProfileStore.loadProfiles().contains(where: { $0.id == id }) }
        return isProfileIsolationAvailable || id == defaultProfileID
    }

    private func canDeleteProfile(_ id: String) -> Bool {
        if ProfileStore.hasProtectedCatalog { return id != ProfileStore.fallbackProfileID && ProfileStore.loadProfiles().contains { $0.id == id } }
        return id == defaultProfileID || isProfileIsolationAvailable
    }

    private func profileMenuTitle(for profile: WebProfile, currentID: String, startupID: String) -> String {
        var badges: [String] = []
        if profile.deviceWebCrypto != nil { badges.append("本机保护") }
        if profile.id == startupID {
            badges.append("启动默认")
        }
        if profile.id == defaultProfileID {
            badges.append("内置")
        }
        let suffix = badges.isEmpty ? "" : "（\(badges.joined(separator: "，"))）"
        return "\(profile.id == currentID ? "●" : " ") \(profile.name)\(suffix)"
    }

    private func rebuildPrivacyMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let currentID = ProfileStore.currentProfileID()

        let webRTCItem = menu.addItem(withTitle: "启用 WebRTC 防护", action: #selector(toggleWebRTCProtection(_:)), keyEquivalent: "")
        webRTCItem.target = self
        webRTCProtectionItem = webRTCItem
        updateWebRTCProtectionMenuItem()

        let thirdPartyItem = menu.addItem(withTitle: "第三方链接在 App 内打开", action: #selector(toggleThirdPartyLinksInApp(_:)), keyEquivalent: "")
        thirdPartyItem.target = self
        thirdPartyItem.state = PrivacySettings.keepThirdPartyLinksInApp() ? .on : .off

        menu.addItem(NSMenuItem.separator())
        let fingerprintItem = menu.addItem(withTitle: "指纹预设", action: nil, keyEquivalent: "")
        let fingerprintMenu = NSMenu(title: "指纹预设")
        rebuildFingerprintMenu(fingerprintMenu, profileID: currentID)
        fingerprintItem.submenu = fingerprintMenu

        let enhancedItem = menu.addItem(withTitle: "增强隐私模式（当前空间）", action: #selector(toggleEnhancedPrivacy(_:)), keyEquivalent: "")
        enhancedItem.target = self
        enhancedPrivacyItem = enhancedItem
        updateEnhancedPrivacyMenuItem()

        menu.addItem(NSMenuItem.separator())
        let privacyStatusItem = menu.addItem(withTitle: "隐私状态…", action: #selector(showPrivacyStatus(_:)), keyEquivalent: "")
        privacyStatusItem.target = self
        let fingerprintTestItem = menu.addItem(withTitle: "打开指纹检测页", action: #selector(openFingerprintTestPage(_:)), keyEquivalent: "")
        fingerprintTestItem.target = self
    }

    private func rebuildFingerprintMenu(_ menu: NSMenu, profileID: String) {
        menu.removeAllItems()
        let currentFingerprint = ProfileStore.fingerprint(for: profileID)
        let currentPresetID = currentFingerprint?.presetID ?? FingerprintCatalog.offPresetID

        let offTitle = currentPresetID == FingerprintCatalog.offPresetID
            ? "● 默认 Safari（不混淆）"
            : "  默认 Safari（不混淆）"
        let offItem = menu.addItem(withTitle: offTitle, action: #selector(selectFingerprintPreset(_:)), keyEquivalent: "")
        offItem.target = self
        offItem.representedObject = FingerprintCatalog.offPresetID

        for preset in FingerprintCatalog.presets {
            let isSelected = preset.presetID == currentPresetID
            let item = menu.addItem(withTitle: "\(isSelected ? "●" : " ") \(preset.displayName)", action: #selector(selectFingerprintPreset(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.presetID
        }

        if let currentFingerprint, currentFingerprint.presetID.hasPrefix("random-") {
            menu.addItem(NSMenuItem.separator())
            let randomItem = menu.addItem(withTitle: "● \(currentFingerprint.displayName)", action: nil, keyEquivalent: "")
            randomItem.isEnabled = false
        }

        menu.addItem(NSMenuItem.separator())
        let randomizeItem = menu.addItem(withTitle: "重新随机化（当前空间）", action: #selector(randomizeCurrentFingerprint(_:)), keyEquivalent: "")
        randomizeItem.target = self
        menu.addItem(NSMenuItem.separator())
        let aboutItem = menu.addItem(withTitle: "关于指纹混淆…", action: #selector(showFingerprintAbout(_:)), keyEquivalent: "")
        aboutItem.target = self
    }

    /// Refresh the optional fingerprint's exit timezone for the next WebView. Never rebuild a live
    /// session after launch: changing browser characteristics mid-session invalidates challenge state
    /// and turns an otherwise background lookup into a visible second page load.
    private func refreshExitTimezoneCache() {
        GeoIPResolver.refresh()
    }

    private func rebuildMainController(initialURL: URL? = nil) {
        // Profile switch keeps full WebView rebuild: each profile owns an isolated
        // WKWebsiteDataStore, so reusing one WebView across profiles would leak cookies
        // across spaces. Callers (switchToProfile) flush draft/page state via
        // capturePageState before reaching here.
        if #available(macOS 15.0, *), !ProfileStore.hasProtectedCatalog, ProfileStore.pendingDataMutation == nil {
            do { try MainActor.assumeIsolated { try ProfileStore.selectStartupProfile(requestDeviceSpace: false) } } catch { reportSpaceOpenFailure(); return }
        }
        let profile = ProfileStore.currentProfile()
        guard let controller = try? BrowserWindowController(
            opening: initialURL ?? ProfileStore.homepageURL(for: profile.id), title: mainWindowTitle(for: profile),
            isPopup: false, persistent: true, profileID: profile.id
        ) else {
            if let oldID = mainController?.profileID, mainController?.isDisposing == false { ProfileStore.setCurrentProfileID(oldID) }
            reportSpaceOpenFailure()
            return
        }
        let oldController = mainController
        if let quickController, quickController.profileID != profile.id { quickController.dispose(); self.quickController = nil }
        oldController?.persistMainWindowFrame()
        mainController = nil
        if let oldController, !oldController.isDisposing {
            oldController.dispose()
        }

        mainController = controller
        controller.show()
        updateWebRTCProtectionMenuItem()
        updateEnhancedPrivacyMenuItem()
        refreshNativeUtilityWindows()
    }

    func recoverBlankContent(in controller: BrowserWindowController) {
        guard !profileMutationInProgress, ProfileStore.pendingDataMutation == nil else {
            return
        }
        if controller === mainController {
            rebuildMainController(initialURL: controller.currentURL())
        } else {
            controller.hardReload(ignoringCache: true)
        }
    }

    private func mainWindowTitle(for profile: WebProfile) -> String {
        ProfileWindowTitle.format(
            profileName: profile.name,
            isDefault: profile.id == defaultProfileID,
            mode: WindowTitleSettings.mode()
        )
    }

    private func ensureIsolationAvailable() -> Bool {
        if isProtectedSpaceCreationAvailable {
            return true
        }
        let alert = NSAlert()
        alert.messageText = "无法新建账号空间"
        alert.informativeText = "新建受保护的账号空间需要 macOS 15 或更新版本以及本机安全隔区（Secure Enclave）；不会降级创建普通空间。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "知道了")
        alert.runModal()
        return false
    }

    private func ensureProfileMetadataWritable() -> Bool {
        guard !profileSwitchInProgress else { return false }
        guard !profileMutationInProgress else {
            return false
        }
        guard !ProfileStore.metadataRecoveryRequired, ProfileStore.deviceProfileInventoryReadable else {
            presentError("账号空间配置无法读取；原始配置已保留。请先恢复有效的空间配置后再修改账号空间。")
            return false
        }
        guard ProfileStore.pendingDataMutation == nil else {
            presentError("上一次空间数据操作仍在恢复；当前写操作已暂停，请等待恢复完成。")
            return false
        }
        return true
    }

    private func updateWebRTCProtectionMenuItem() {
        webRTCProtectionItem?.title = PrivacySettings.isWebRTCProtectionEnabled()
            ? "关闭 WebRTC 防护"
            : "启用 WebRTC 防护"
        webRTCProtectionItem?.state = .off
    }

    private func updateEnhancedPrivacyMenuItem() {
        let currentID = ProfileStore.currentProfileID()
        enhancedPrivacyItem?.title = "增强隐私模式（当前空间）"
        enhancedPrivacyItem?.state = ProfileStore.isEnhancedPrivacyEnabled(for: currentID) ? .on : .off
    }

    @MainActor private func createProfileFromCurrent(named name: String, copyCookies: Bool) {
        guard ensureProfileMetadataWritable() else { return }
        profileMutationInProgress = true
        let sourceID = ProfileStore.currentProfileID()
        guard let newProfile = try? ProfileStore.createProtectedProfile(named: name, settings: .clone(sourceID)) else {
            profileMutationInProgress = false
            reportSpaceOpenFailure()
            return
        }

        let switchToNewProfile = { [weak self] () -> Bool in
            guard let self else { return false }
            guard !ProfileStore.metadataRecoveryRequired,
                  ProfileStore.loadProfiles().contains(where: { $0.id == newProfile.id }) else {
                self.profileMutationInProgress = false
                self.applyCurrentCookiePreferenceAfterMutation()
                self.presentError("克隆空间未完成；目标空间已不存在或配置需要恢复。")
                return false
            }
            guard ProfileStore.setCurrentProfileID(newProfile.id) else {
                self.profileMutationInProgress = false
                self.reportSpaceOpenFailure()
                return false
            }
            self.profileMutationInProgress = false
            self.applyCurrentCookiePreferenceAfterMutation()
            self.updateWebRTCProtectionMenuItem()
            self.rebuildMainController()
            return true
        }

        guard copyCookies, let controller = mainController else {
            _ = switchToNewProfile()
            return
        }

        controller.copyCookies(toProfileID: newProfile.id) { [weak self] count, skippedCount, essentialSkipped in
            if switchToNewProfile() {
                let skippedText = skippedCount > 0 ? "，为避免请求头过大跳过 \(skippedCount) 个 cookie" : ""
                if essentialSkipped {
                    self?.presentAlert(
                        "已创建空间「\(name)」，复制了 \(count) 个 cookie\(skippedText)，但关键登录 cookie 过大或超出请求头上限，登录态未完整复制。",
                        style: .warning
                    )
                } else {
                    self?.presentInfo("已克隆空间「\(name)」，并复制 \(count) 个 cookie\(skippedText)。")
                }
            }
        }
    }

    private func exportCurrentProfile(to url: URL) {
        let profile = ProfileStore.currentProfile()
        let document = ProfileExportDocument(
            schemaVersion: 1,
            exportedAt: Date(),
            sourceProfileID: profile.id,
            name: profile.name,
            homepage: ProfileStore.homepageString(for: profile.id),
            fingerprint: ProfileStore.fingerprint(for: profile.id),
            fingerprintDisabled: ProfileStore.isFingerprintDisabled(for: profile.id),
            enhancedPrivacyEnabled: ProfileStore.isEnhancedPrivacyEnabled(for: profile.id)
        )

        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(document)
            try BrowserDataBoundary.writeSensitiveData(data, to: url)
            presentInfo("已导出当前空间配置到 \(url.lastPathComponent)。")
        } catch {
            presentError("Profile 导出失败：\(error.localizedDescription)")
        }
    }

    @MainActor private func importProfile(from url: URL) {
        guard ensureProfileMetadataWritable() else { return }
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            if let fileSize = values.fileSize, fileSize > maximumProfileImportBytes {
                throw NSError(
                    domain: "ChatGPTSwiftWeb.ProfileImport",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Profile 文件过大"]
                )
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let document = try decoder.decode(ProfileExportDocument.self, from: data)
            guard document.schemaVersion == 1 else {
                presentError("Profile JSON 版本不支持。")
                return
            }
            guard Self.isValidImportedProfileDocument(document) else {
                presentError("Profile JSON 包含无效或超出范围的配置。")
                return
            }

            let name = uniqueProfileName(document.name.isEmpty ? "导入空间" : document.name)
            let profile = try ProfileStore.createProtectedProfile(named: name, settings: .imported(document))
            guard ProfileStore.setCurrentProfileID(profile.id) else { throw DeviceWebCryptoError.unavailable }
            updateWebRTCProtectionMenuItem()
            rebuildMainController()
            presentInfo("已导入空间配置「\(name)」。")
        } catch {
            presentError("Profile 导入失败：\(error.localizedDescription)")
        }
    }

    private static func isValidImportedProfileDocument(_ document: ProfileExportDocument) -> Bool {
        func validText(_ value: String, maximumLength: Int) -> Bool {
            !value.isEmpty
                && value.count <= maximumLength
                && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }

        guard validText(document.name, maximumLength: 256),
              document.sourceProfileID == defaultProfileID || UUID(uuidString: document.sourceProfileID) != nil else {
            return false
        }
        if let homepage = document.homepage {
            guard NavigationRules.validatedExternalURL(homepage) != nil else {
                return false
            }
        }
        if let fingerprint = document.fingerprint, !fingerprint.isValidForImport() {
            return false
        }
        return true
    }

    private func uniqueProfileName(_ baseName: String) -> String {
        let trimmed = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeTrimmed = String(trimmed.prefix(256))
        let base = safeTrimmed.isEmpty
            || safeTrimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            ? "新空间"
            : safeTrimmed
        let profiles = ProfileStore.loadProfiles()
        if !Self.profileNameExists(base, in: profiles, excluding: nil) {
            return base
        }

        var index = 2
        while true {
            let suffix = " \(index)"
            let candidate = String(base.prefix(256 - suffix.count)) + suffix
            if !Self.profileNameExists(candidate, in: profiles, excluding: nil) {
                return candidate
            }
            index += 1
        }
    }

    private func presentError(_ text: String) {
        presentAlert(text, style: .warning)
    }

    private func presentInfo(_ text: String) {
        presentAlert(text, style: .informational)
    }

    private func presentAlert(_ text: String, style: NSAlert.Style) {
        let safeText = DiagnosticRedactor.text(text)
        if let controller = BrowserWindowController.keyWindowController() ?? mainController {
            controller.showToast(
                safeText,
                actionTitle: style == .warning ? "复制诊断信息" : nil,
                action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(safeText, forType: .string)
                },
                showsCopyButton: style == .warning,
                duration: style == .warning ? 12 : 6
            )
            return
        }
        let alert = NSAlert()
        alert.messageText = style == .warning ? "操作未完成" : "ChatGPT Swift"
        alert.informativeText = safeText
        alert.alertStyle = style
        alert.addButton(withTitle: "知道了")
        alert.runModal()
    }

    private func promptForURL(
        title: String,
        message: String,
        initial: String,
        confirmTitle: String = "前往",
        completion: @escaping (URL?) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "取消")
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        textField.stringValue = initial
        textField.placeholderString = "https://example.com"
        alert.accessoryView = textField
        alert.window.initialFirstResponder = textField

        let response = alert.runModal()
        let trimmed = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard response == .alertFirstButtonReturn, !trimmed.isEmpty else {
            completion(nil)
            return
        }
        guard let url = Self.validatedExternalURL(trimmed) else {
            let warn = NSAlert()
            warn.messageText = "网址无效"
            warn.informativeText = "请输入完整的 https:// 网址，例如 https://example.com。仅支持 https，明文 http 已拒绝。"
            warn.alertStyle = .warning
            warn.addButton(withTitle: "知道了")
            warn.runModal()
            completion(nil)
            return
        }
        completion(url)
    }

    private static func validatedExternalURL(_ raw: String) -> URL? {
        NavigationRules.validatedExternalURL(raw)
    }

    private func promptForName(title: String, initial: String, completion: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.alertStyle = .informational
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        textField.stringValue = initial
        textField.placeholderString = "例如：工作号 / 私人号"
        alert.accessoryView = textField
        alert.window.initialFirstResponder = textField

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else {
            completion(nil)
            return
        }
        let trimmed = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           trimmed.count <= 256,
           !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            completion(trimmed)
        } else {
            let warn = NSAlert()
            warn.messageText = "空间名称无效"
            warn.informativeText = "请输入 1 至 256 个有效字符，且不要包含控制字符。"
            warn.alertStyle = .warning
            warn.addButton(withTitle: "知道了")
            warn.runModal()
            completion(nil)
        }
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                completionHandler()
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            if let controller = self.mainController {
                if controller.window.isMiniaturized {
                    controller.window.deminiaturize(nil)
                }
                controller.show()
            } else if let quick = self.quickController {
                quick.show()
            }
            completionHandler()
        }
    }
}
